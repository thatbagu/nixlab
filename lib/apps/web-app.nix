# One web app: a Deployment, a Service, optional persistent volumes and an
# HTTPS route at https://<host> through the gateway (who reaches it:
# `exposure`, your LAN and the VPN by default). Returns a nixidy module defining
# `applications.<name>` (and registering the host with the gateway).
{
  lib,
  vars,
  common,
}:

let
  inherit (common)
    workerAffinity
    exposeRoute
    dnsLabel
    envValues
    ;

  # "/app/data" -> "app-data" (its claim's name: dnsLabel makes one of any
  # other, e.g. "/app/.config")
  pathName =
    path: lib.concatStringsSep "-" (lib.filter (s: s != "") (lib.splitString "/" (lib.toLower path)));
in
{
  name,
  image, # pin a version or digest, not :latest
  port, # port the container listens on
  namespace ? name,
  host ? "${name}.${vars.domain}", # null: no Ingress (cluster-internal)
  storage ? { }, # { "/data" = "1Gi"; }: persistent volumes (backed up by Longhorn's and per-app backups)
  storageNoBackup ? [ ], # [ "/var/lib/postgresql" ]: those of storage left out of per-app backups
  env ? { }, # { TZ = "UTC"; }
  secretEnv ? { }, # { DB_PASSWORD = { secret = "myapp"; key = "db-password"; }; } (see docs: secrets)
  secrets ? { }, # Secrets this app needs, in its namespace: { myapp = { db-password = { generate = 32; }; api-key = "myapp_api_key"; }; }
  command ? null,
  args ? null,
  replicas ? 1,
  resources ? {
    requests = {
      cpu = "50m";
      memory = "64Mi";
    };
    limits.memory = "512Mi";
  },
  runAsUser ? null, # set if the image supports running as non-root
  responseHeaders ? { }, # set on every response: { "Cache-Control" = "no-store"; }
  routeRules ? null, # full HTTPRoute rules (each gets the app as backend unless it has one)
  ingressAnnotations ? null, # removed in v1.7 (nginx-specific); see responseHeaders / routeRules
  syncWave ? 4,
  extraResources ? [ ], # more Kubernetes objects (attrsets) for this app
  preferWorkers ? true, # schedule on worker nodes when there are any
  sidecars ? [ ],
  # more containers in the app's pod (Kubernetes container
  # attrsets); they may mount the app's volumes by its
  # claim names, "<name>-<path>"
  claims ? { },
  # { db = "5Gi"; }: more volumes ("<name>-db"), backed up but
  # not mounted in the app's container (for sidecars)
  devices ? [ ],
  # [ "/dev/ttyUSB0" ]: host devices for the app's container
  # (it runs privileged: full access to the node), on `node`
  node ? null, # pin the pod to this node (hostname): needed with devices
  mounts ? { }, # { "/var/lib/db" = "db"; }: claims to mount in the app's container
  hostAliases ? [ ], # the pod's /etc/hosts entries ({ ip; hostnames; })
  extraVolumes ? [ ], # more pod volumes (Kubernetes volume attrsets), e.g. a ConfigMap
  extraMounts ? [ ], # more mounts in the app's container (volumeMount attrsets)
  initContainers ? [ ], # containers run to completion before the app's (Kubernetes container attrsets)
  container ? { }, # more fields for the app's container (e.g. workingDir, securityContext), over nixlab's
  pod ? { }, # more fields for its pod (e.g. runtimeClassName), over nixlab's
  labels ? { }, # more labels on the Deployment and its pods (not their selector)
  healthcheck ? null, # the path the status page checks ("/" by default)
  auth ? false, # only people in auth.allowedEmails get in, after logging in (vars.nix auth)
  exposure ? null,
  # who can reach it: "public", "lan" (your LAN and the VPN), "vpn" (only
  # VPN users, through the VPN) or "none" (no route); default "lan", or
  # "public" for a host under edge.domains
  vpnGroups ? null, # exposure = "vpn": only these VPN groups' users ([ "family" ]; default all)
  serviceAccountToken ? false, # mount the pod's Kubernetes API token (only for apps that talk to the API)
  vpnEgress ? null,
  # { provider; env ? { }; secretEnv ? { }; }: the app's outgoing
  # traffic through a commercial VPN (gluetun), with a kill switch
}:
assert lib.assertMsg (
  devices == [ ] || node != null
) "nixlab app ${name}: devices need node = \"<hostname>\" (the node the device is plugged into)";
let
  selected = {
    "app.kubernetes.io/name" = name;
  };
  deviceVolumes = lib.imap0 (i: d: {
    name = "dev-${toString i}";
    path = d;
  }) devices;
  # gluetun as a native sidecar (an init container that keeps running):
  # it starts before the app, so its firewall (the kill switch) is up
  # before the app sends anything. The gateway still reaches the app's
  # port, and the app still uses cluster DNS and Services.
  vpnSidecar = lib.optional (vpnEgress != null) {
    name = "vpn";
    image = "docker.io/qmcgaw/gluetun:v3.41.3@sha256:fa19cc76b2af13d57a8d3dc3066f2ada061b1c761b8aecf989b3877c0486e027";
    restartPolicy = "Always";
    securityContext.capabilities.add = [ "NET_ADMIN" ];
    env =
      lib.mapAttrsToList
        (n: v: {
          name = n;
          value = v;
        })
        (
          envValues (
            {
              VPN_SERVICE_PROVIDER = vpnEgress.provider;
              FIREWALL_INPUT_PORTS = toString port;
              FIREWALL_OUTBOUND_SUBNETS = "10.42.0.0/16,10.43.0.0/16";
              DNS_KEEP_NAMESERVER = "on";
            }
            // (vpnEgress.env or { })
          )
        )
      ++ lib.mapAttrsToList (n: v: {
        name = n;
        valueFrom.secretKeyRef = {
          name = v.secret;
          inherit (v) key;
        };
      }) (vpnEgress.secretEnv or { });
    # Ready once the tunnel is up (gluetun's own health check).
    startupProbe = {
      exec.command = [
        "/gluetun-entrypoint"
        "healthcheck"
      ];
      periodSeconds = 5;
      failureThreshold = 60;
    };
  };
  # A volume's claim, also its name in the pod: "<name>-<n>", as a DNS
  # label (one that is already one stays as it is).
  claimOf = n: dnsLabel "${name}-${n}";
  mounted = lib.mapAttrsToList (path: size: {
    inherit path size;
    claim = claimOf (pathName path);
  }) storage;
  volumes =
    mounted
    ++ lib.mapAttrsToList (n: size: {
      inherit size;
      claim = claimOf n;
    }) claims;

  deployment = {
    apiVersion = "apps/v1";
    kind = "Deployment";
    metadata = {
      inherit name namespace;
      labels = selected // labels;
    };
    spec = {
      inherit replicas;
      selector.matchLabels = selected;
      # A ReadWriteOnce volume can't be attached to the old and new pod at
      # once, so replace instead of rolling.
      strategy.type = if volumes == [ ] then "RollingUpdate" else "Recreate";
      template = {
        metadata.labels = selected // labels;
        spec = lib.recursiveUpdate (
          lib.optionalAttrs (preferWorkers && node == null) {
            affinity = workerAffinity;
          }
          // lib.optionalAttrs (node != null) {
            nodeSelector."kubernetes.io/hostname" = node;
          }
          // {
            automountServiceAccountToken = serviceAccountToken;
            securityContext = {
              seccompProfile.type = "RuntimeDefault";
            }
            // lib.optionalAttrs (runAsUser != null) {
              inherit runAsUser;
              runAsGroup = runAsUser;
              fsGroup = runAsUser;
              runAsNonRoot = true;
            };
            containers = [
              (lib.recursiveUpdate (
                {
                  inherit name image resources;
                  ports = [
                    {
                      name = "http";
                      containerPort = port;
                    }
                  ];
                  env =
                    lib.mapAttrsToList (n: v: {
                      name = n;
                      value = v;
                    }) (envValues env)
                    ++ lib.mapAttrsToList (n: v: {
                      name = n;
                      valueFrom.secretKeyRef = {
                        name = v.secret;
                        inherit (v) key;
                      };
                    }) secretEnv;
                  securityContext =
                    if devices == [ ] then { allowPrivilegeEscalation = false; } else { privileged = true; };
                  readinessProbe = {
                    tcpSocket.port = port;
                    periodSeconds = 10;
                  };
                  volumeMounts =
                    map (v: {
                      name = v.claim;
                      mountPath = v.path;
                    }) mounted
                    ++ lib.mapAttrsToList (path: c: {
                      name = claimOf c;
                      mountPath = path;
                    }) mounts
                    ++ map (d: {
                      inherit (d) name;
                      mountPath = d.path;
                    }) deviceVolumes
                    ++ extraMounts;
                }
                // lib.optionalAttrs (command != null) { inherit command; }
                // lib.optionalAttrs (args != null) { inherit args; }
              ) container)
            ]
            ++ map (c: { securityContext.allowPrivilegeEscalation = false; } // c) sidecars;
            volumes =
              map (v: {
                name = v.claim;
                persistentVolumeClaim.claimName = v.claim;
              }) volumes
              ++ map (d: {
                inherit (d) name;
                hostPath.path = d.path;
              }) deviceVolumes
              ++ extraVolumes;
          }
          // lib.optionalAttrs (vpnSidecar ++ initContainers != [ ]) {
            initContainers = vpnSidecar ++ initContainers;
          }
          // lib.optionalAttrs (hostAliases != [ ]) {
            inherit hostAliases;
          }
        ) pod;
      };
    };
  };

  service = {
    apiVersion = "v1";
    kind = "Service";
    metadata = {
      inherit name namespace;
      labels = selected;
    };
    spec = {
      selector = selected;
      ports = [
        {
          name = "http";
          port = 80;
          targetPort = "http";
        }
      ];
    };
  };

  pvcs = map (v: {
    apiVersion = "v1";
    kind = "PersistentVolumeClaim";
    metadata = {
      name = v.claim;
      inherit namespace;
      labels = selected;
    };
    spec = {
      accessModes = [ "ReadWriteOnce" ];
      storageClassName = vars.storageClass;
      resources.requests.storage = v.size;
    };
  }) volumes;

  backend = {
    inherit name;
    port = 80;
  };
  headerFilter = lib.optional (responseHeaders != { }) {
    type = "ResponseHeaderModifier";
    responseHeaderModifier.set = lib.mapAttrsToList (n: v: {
      name = n;
      value = v;
    }) responseHeaders;
  };
  level = vars.exposure.of host exposure;
  routed = host != null && vars.layers.ingress;
  # A vpn app needs no gateway: the VPN serves it.
  registered = host != null && (vars.layers.ingress || level == "vpn");
  exposed = exposeRoute {
    inherit
      name
      namespace
      route
      vpnGroups
      ;
    exposure = level;
  };
  route = {
    apiVersion = "gateway.networking.k8s.io/v1";
    kind = "HTTPRoute";
    metadata = {
      inherit name namespace;
      labels = selected;
    };
    spec = {
      # Its host's HTTPS listener (HTTP without cert-manager).
      parentRefs = [
        {
          inherit (vars.gateway) name namespace;
          sectionName = if vars.layers.certManager then vars.gateway.listener host else "http";
        }
      ];
      hostnames = [ host ];
      rules = map withAuth (
        if routeRules != null then
          map (r: { backendRefs = [ backend ]; } // r) routeRules
        else
          [
            {
              filters = headerFilter;
              backendRefs = [ backend ];
            }
          ]
      );
    };
  };
  # auth = true: every rule goes through the login (apps/auth.nix).
  withAuth =
    r:
    if !auth then
      r
    else
      r
      // {
        filters = (r.filters or [ ]) ++ [
          {
            type = "ExtensionRef";
            extensionRef = {
              group = "traefik.io";
              kind = "Middleware";
              name = "nixlab-auth";
            };
          }
        ];
      };
in
assert lib.assertMsg (ingressAnnotations == null)
  "nixlab.webApp ${name}: ingressAnnotations was removed in v1.7 (nginx is replaced by the Gateway API); use responseHeaders or routeRules";
# The login is the gateway's, which a vpn app doesn't go through.
assert lib.assertMsg (!(auth && level == "vpn"))
  "nixlab.webApp ${name}: auth = true doesn't work with exposure = \"vpn\" (the login is in the gateway, which VPN-only apps don't go through): it's reached only by your VPN users already; remove auth, or use \"lan\"/\"public\"";
{
  applications.${name} = {
    inherit namespace syncWave;
    yamls = map builtins.toJSON (
      [
        deployment
        service
      ]
      ++ pvcs
      # Without the gateway there's nothing to serve it.
      ++ lib.optionals routed exposed.objects
      ++ extraResources
    );
  };
  nixlab.gateway.hosts = lib.optional (routed && vars.exposure.routed level) host;
  nixlab.gateway.exposures = lib.optionalAttrs registered exposed.gateway;
  # Its volumes, for per-app backups (core/app-backups.nix).
  nixlab.backupVolumes = map (v: {
    inherit namespace;
    inherit (v) claim;
  }) (lib.filter (v: !(lib.elem (v.path or null) storageNoBackup)) volumes);
  nixlab.healthchecks = lib.optionalAttrs (healthcheck != null) { ${name} = healthcheck; };
  nixlab.auth.apps = lib.optionalAttrs (auth && routed) {
    ${name} = {
      inherit namespace;
      exposure = level;
    };
  };
  nixlab.routes = lib.optionalAttrs registered {
    ${name} = {
      inherit host namespace;
      service = name;
      port = 80;
    };
  };
  # Made and delivered with the platform's (platform/core/secrets.nix).
  nixlab.appSecrets = lib.mapAttrs (_: keys: { inherit namespace keys; }) secrets;
}
