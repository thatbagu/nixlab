{ lib, userVars }:

# Helpers for app modules in apps/, available to them as the `nixlab`
# argument:
#
#   { nixlab, ... }:
#   nixlab.webApp { name = "uptime-kuma"; image = "..."; port = 3001; }
#
# (`nixlab` is a special argument, not a module argument, so a whole module can
# be built from it.)
let
  vars = import ../modules/vars/derive.nix userVars;

  # "/app/data" -> "app-data"
  workerAffinity = {
    nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution = [
      {
        weight = 100;
        preference.matchExpressions = [
          {
            key = "node-role";
            operator = "In";
            values = [ "worker" ];
          }
        ];
      }
    ];
  };

  pathName =
    path: lib.concatStringsSep "-" (lib.filter (s: s != "") (lib.splitString "/" (lib.toLower path)));

  # A Kubernetes quantity as bytes ("512Mi", "1G", "1048576"), or null.
  bytesOf =
    q:
    let
      m = builtins.match "([0-9]+)(Ki|Mi|Gi|Ti|k|M|G|T)?" (toString q);
      unit = {
        "" = 1;
        Ki = 1024;
        Mi = 1024 * 1024;
        Gi = 1024 * 1024 * 1024;
        Ti = 1024 * 1024 * 1024 * 1024;
        k = 1000;
        M = 1000 * 1000;
        G = 1000 * 1000 * 1000;
        T = 1000 * 1000 * 1000 * 1000;
      };
    in
    if m == null then
      null
    else
      lib.toInt (lib.head m) * unit.${if lib.elemAt m 1 == null then "" else lib.elemAt m 1};
  # A CPU quantity ("500m", "2", "0.5") as Podman's --cpus ("0.500"), or null.
  cpusOf =
    q:
    let
      milli = builtins.match "([0-9]+)m" (toString q);
      whole = builtins.match "([0-9]+)(\\.([0-9]{1,3}))?" (toString q);
      m =
        if milli != null then
          lib.toInt (lib.head milli)
        else if whole != null then
          lib.toInt (lib.head whole) * 1000
          + (
            if lib.elemAt whole 2 == null then 0 else lib.toInt (lib.substring 0 3 (lib.elemAt whole 2 + "00"))
          )
        else
          null;
      frac = toString (lib.mod m 1000);
    in
    if m == null then null else "${toString (m / 1000)}.${lib.fixedWidthString 3 "0" frac}";

  # Natively (runtime = "native"), nixlab.webApp's settings that carry over:
  # as Podman options for the container, or its route's headers (on the
  # gateway either way). Every other setting is an error naming it, rather
  # than dropped without a word (`errors`: the caller stops on them).
  # `own`: the settings the caller handles itself; `container`: false for a
  # NixOS-module app (no container).
  nativeSettings =
    {
      who,
      args,
      own,
      container ? true,
    }:
    let
      given = lib.attrNames (removeAttrs args own);
      res = args.resources or { };
      resErrors = lib.concatLists (
        lib.mapAttrsToList (
          kind: v:
          if
            !(lib.elem kind [
              "limits"
              "requests"
            ])
          then
            [ "resources.${kind}: only limits and requests" ]
          else
            lib.concatLists (
              lib.mapAttrsToList (
                r: q:
                if r == "memory" then
                  lib.optional (bytesOf q == null)
                    "resources.${kind}.memory = \"${toString q}\": write it as a whole number with Ki, Mi, Gi (or k, M, G)"
                else if r == "cpu" then
                  lib.optional (cpusOf q == null)
                    "resources.${kind}.cpu = \"${toString q}\": write it as cores (\"0.5\", \"2\") or millicores (\"500m\")"
                else
                  [ "resources.${kind}.${r}: only cpu and memory work natively" ]
              ) v
            )
        ) res
      );
      # Container settings (the caller or podmanOptions below take them).
      containerOnly = [
        "command"
        "args"
        "devices"
        "resources"
        "runAsUser"
        "hostAliases"
      ];
      refused = {
        vpnEgress = "the VPN egress (gluetun, its kill switch) runs only in a Kubernetes pod: natively the app's traffic would go out directly. Keep the app on Kubernetes";
        routeRules = "full HTTPRoute rules need the Kubernetes gateway: use responseHeaders, or keep the app on Kubernetes";
        sidecars = "more containers are Kubernetes containers: use nixlab.composeApp (its other services run next to the app natively), or another nixlab.app";
        extraResources = "these are Kubernetes objects";
        extraVolumes = "Kubernetes volumes: natively, data goes in state";
        extraMounts = "Kubernetes volume mounts: natively, data goes in state";
        claims = "volumes are state natively";
        mounts = "volumes are state natively";
        storage = "nixlab.app's volumes are state";
        ingressAnnotations = "it was removed in v1.7: use responseHeaders";
        container = "it's a Kubernetes container's fields";
        auth = "the login runs in the Kubernetes gateway: keep the app on Kubernetes, or reach it over the VPN only";
      };
      # Values that mean nothing natively are fine: anything else isn't.
      noop = {
        replicas = 1;
        serviceAccountToken = false;
        preferWorkers = null; # any: the node is set
      };
      errorOf =
        k:
        if lib.elem k containerOnly then
          (
            if container then
              null
            else
              "${k} is for a container (image): with a NixOS module, set its equivalent in the module (e.g. systemd.services.<name>.serviceConfig: MemoryMax, CPUQuota, User, DeviceAllow)"
          )
        else if k == "responseHeaders" then
          null
        else if noop ? ${k} then
          (
            if noop.${k} == null || args.${k} == noop.${k} then
              null
            else
              "${k} = ${builtins.toJSON args.${k}} isn't available natively (one copy on one node, no Kubernetes API)"
          )
        else if refused ? ${k} then
          "${k} isn't available natively: ${refused.${k}}"
        else
          "${k}: unknown setting";
      errors =
        lib.filter (e: e != null) (map errorOf given)
        ++ lib.optionals (container && args ? resources) resErrors;
      limits = res.limits or { };
      requests = res.requests or { };
      hostAliases = args.hostAliases or [ ];
    in
    {
      errors = map (e: "${who} (runtime = \"native\"): ${e}") errors;
      podmanOptions =
        lib.optional (limits ? memory) "--memory=${toString (bytesOf limits.memory)}"
        ++ lib.optional (requests ? memory) "--memory-reservation=${toString (bytesOf requests.memory)}"
        ++ lib.optional (limits ? cpu) "--cpus=${cpusOf limits.cpu}"
        ++ lib.optional (
          (args.runAsUser or null) != null
        ) "--user=${toString args.runAsUser}:${toString args.runAsUser}"
        ++ lib.concatMap (h: map (n: "--add-host=${n}:${h.ip}") h.hostnames) hostAliases;
      owner = args.runAsUser or null;
      responseHeaders = args.responseHeaders or { };
    };
in
rec {
  inherit vars;
  # (For the tests.)
  inherit nativeSettings;

  # A route as its exposure says (vars.nix exposure): annotated with its
  # level; "none" drops it; "lan" lets only exposure.sourceRanges in: with
  # Traefik, through an ipAllowList middleware in the route's namespace
  # (first, before a login); with Cilium's gateway (which has no per-route
  # filter), by attaching it to the lan Gateway, whose address only those
  # ranges reach (services/core/gateway.nix). Returns the objects to deploy
  # (the route, its middleware) and the route's entry for the gateway.
  # `setting` says where its level is changed, for error messages.
  exposeRoute =
    {
      name,
      namespace,
      exposure,
      route,
      setting ? "${name}: exposure",
    }:
    let
      errors = vars.exposure.errors name exposure;
      lan = exposure == "lan";
      cilium = vars.ingressImplementation == "cilium";
      middlewareName = "nixlab-lan-${name}";
      middleware = {
        apiVersion = "traefik.io/v1alpha1";
        kind = "Middleware";
        metadata = {
          name = middlewareName;
          inherit namespace;
          annotations."argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
        };
        # Traefik sees the client's own address: through the edge proxy by
        # the PROXY protocol, otherwise because the gateway's Service keeps
        # it (externalTrafficPolicy Local, or host ports with k3s'
        # servicelb). The address only: not X-Forwarded-For, which anyone
        # can write.
        spec.ipAllowList.sourceRange = vars.exposure.sourceRanges;
      };
      allowList = {
        type = "ExtensionRef";
        extensionRef = {
          group = "traefik.io";
          kind = "Middleware";
          name = middlewareName;
        };
      };
      spec =
        route.spec
        // lib.optionalAttrs (lan && cilium) {
          parentRefs = map (p: p // { name = vars.gateway.lanName; }) route.spec.parentRefs;
        }
        // lib.optionalAttrs (lan && !cilium) {
          rules = map (r: r // { filters = [ allowList ] ++ (r.filters or [ ]); }) route.spec.rules;
        };
      exposed =
        lib.recursiveUpdate route {
          metadata.annotations.${vars.exposure.annotation} = exposure;
        }
        // {
          inherit spec;
        };
    in
    assert lib.assertMsg (errors == [ ]) (lib.concatStringsSep "\n" errors);
    {
      objects = lib.optionals (exposure != "none") (
        [ exposed ] ++ lib.optional (lan && !cilium) middleware
      );
      gateway.${namespace + "/" + name} = {
        hosts = route.spec.hostnames or [ ];
        inherit exposure setting;
      };
    };

  # One web app: a Deployment, a Service, optional persistent volumes and an
  # HTTPS route at https://<host> through the gateway (who reaches it:
  # `exposure`, your LAN and the VPN by default). Returns a nixidy module defining
  # `applications.<name>` (and registering the host with the gateway).
  # Pod affinity that prefers worker nodes (labelled node-role=worker by
  # nixlab), keeping the master free for the control plane. Preferred, not
  # required: pods still run on the master when no worker can take them.
  preferWorkers = workerAffinity;

  webApp =
    {
      name,
      image, # pin a version or digest, not :latest
      port, # port the container listens on
      namespace ? name,
      host ? "${name}.${vars.domain}", # null: no Ingress (cluster-internal)
      storage ? { }, # { "/data" = "1Gi"; }: persistent volumes (backed up by Longhorn's and per-app backups)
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
      container ? { }, # more fields for the app's container (e.g. workingDir, securityContext), over nixlab's
      healthcheck ? null, # the path the status page checks ("/" by default)
      auth ? false, # only people in auth.allowedEmails get in, after logging in (vars.nix auth)
      exposure ? null,
      # who can reach it: "public", "lan" (your LAN and the VPN) or "none"
      # (no route); default "lan", or "public" for a host under edge.domains
      serviceAccountToken ? false, # mount the pod's Kubernetes API token (only for apps that talk to the API)
      vpnEgress ? null,
      # { provider; env ? { }; secretEnv ? { }; }: the app's outgoing
      # traffic through a commercial VPN (gluetun), with a kill switch
    }:
    assert lib.assertMsg (
      devices == [ ] || node != null
    ) "nixlab app ${name}: devices need node = \"<hostname>\" (the node the device is plugged into)";
    let
      labels = {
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
              value = toString v;
            })
            (
              {
                VPN_SERVICE_PROVIDER = vpnEgress.provider;
                FIREWALL_INPUT_PORTS = toString port;
                FIREWALL_OUTBOUND_SUBNETS = "10.42.0.0/16,10.43.0.0/16";
                DNS_KEEP_NAMESERVER = "on";
              }
              // (vpnEgress.env or { })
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
      mounted = lib.mapAttrsToList (path: size: {
        inherit path size;
        claim = "${name}-${pathName path}";
      }) storage;
      volumes =
        mounted
        ++ lib.mapAttrsToList (n: size: {
          inherit size;
          claim = "${name}-${n}";
        }) claims;

      deployment = {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = { inherit name namespace labels; };
        spec = {
          inherit replicas;
          selector.matchLabels = labels;
          # A ReadWriteOnce volume can't be attached to the old and new pod at
          # once, so replace instead of rolling.
          strategy.type = if volumes == [ ] then "RollingUpdate" else "Recreate";
          template = {
            metadata.labels = labels;
            spec =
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
                          value = toString v;
                        }) env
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
                          name = "${name}-${c}";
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
              // lib.optionalAttrs (vpnSidecar != [ ]) {
                initContainers = vpnSidecar;
              }
              // lib.optionalAttrs (hostAliases != [ ]) {
                inherit hostAliases;
              };
          };
        };
      };

      service = {
        apiVersion = "v1";
        kind = "Service";
        metadata = { inherit name namespace labels; };
        spec = {
          selector = labels;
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
          inherit namespace labels;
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
      exposed = exposeRoute {
        inherit name namespace route;
        exposure = level;
      };
      route = {
        apiVersion = "gateway.networking.k8s.io/v1";
        kind = "HTTPRoute";
        metadata = { inherit name namespace labels; };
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
      nixlab.gateway.hosts = lib.optional (routed && level != "none") host;
      nixlab.gateway.exposures = lib.optionalAttrs routed exposed.gateway;
      # Its volumes, for per-app backups (core/app-backups.nix).
      nixlab.backupVolumes = map (v: {
        inherit namespace;
        inherit (v) claim;
      }) volumes;
      nixlab.healthchecks = lib.optionalAttrs (healthcheck != null) { ${name} = healthcheck; };
      nixlab.auth.apps = lib.optionalAttrs (auth && routed) {
        ${name} = {
          inherit namespace;
          exposure = level;
        };
      };
      nixlab.routes = lib.optionalAttrs (host != null && vars.layers.ingress) {
        ${name} = {
          inherit host namespace;
          service = name;
          port = 80;
        };
      };
      # Made and delivered with the platform's (platform/core/secrets.nix).
      nixlab.appSecrets = lib.mapAttrs (_: keys: { inherit namespace keys; }) secrets;
    };

  # Any Helm chart as an app, wired up like nixlab.webApp: a route at `host`
  # to the chart's Service (the gateway serves it, with a certificate), and
  # per-app backups of the volumes you name. The chart: pin it in charts/
  # (docs/adding-charts.md) and pass charts.<repo>.<chart>.
  #   { charts, nixlab, ... }: nixlab.chartApp {
  #     name = "gitea"; chart = charts.gitea.gitea;
  #     values = { ... }; host = "git.${nixlab.vars.domain}";
  #     service = "gitea-http"; port = 3000; backupClaims = [ "data-gitea-0" ];
  #   }
  chartApp =
    {
      name,
      chart,
      values ? { },
      namespace ? name,
      host ? null, # null: no route (cluster-internal)
      service ? name, # the chart's Service the route sends traffic to
      port ? 80, # its port
      backupClaims ? [ ], # PersistentVolumeClaims to back up (per-app backups)
      syncWave ? 4,
      extraResources ? [ ], # more Kubernetes objects (attrsets) for this app
      exposure ? null, # as nixlab.webApp's
    }:
    let
      routed = host != null && vars.layers.ingress;
      level = vars.exposure.of host exposure;
      exposed = exposeRoute {
        inherit name namespace route;
        exposure = level;
      };
      route = {
        apiVersion = "gateway.networking.k8s.io/v1";
        kind = "HTTPRoute";
        metadata = { inherit name namespace; };
        spec = {
          parentRefs = [
            {
              inherit (vars.gateway) name namespace;
              sectionName = if vars.layers.certManager then vars.gateway.listener host else "http";
            }
          ];
          hostnames = [ host ];
          rules = [
            {
              backendRefs = [
                {
                  name = service;
                  inherit port;
                }
              ];
            }
          ];
        };
      };
    in
    {
      applications.${name} = {
        inherit namespace syncWave;
        helm.releases.${name} = { inherit chart values; };
        yamls = map builtins.toJSON (lib.optionals routed exposed.objects ++ extraResources);
      };
      nixlab.gateway.hosts = lib.optional (routed && level != "none") host;
      nixlab.gateway.exposures = lib.optionalAttrs routed exposed.gateway;
      nixlab.routes = lib.optionalAttrs routed {
        ${name} = {
          inherit
            host
            service
            namespace
            port
            ;
        };
      };
      nixlab.backupVolumes = map (claim: { inherit namespace claim; }) backupClaims;
    };

  # A PostgreSQL database for an app: one pod with its volume, a Service at
  # <name>.<namespace>.svc:5432, and a generated
  # password in the Secret <name>, key password (`nix run .#secrets -- sync`
  # makes it); the user and database are `username` and `database`. Use it
  # from your app with
  #   secretEnv.DB_PASSWORD = { secret = "<name>"; key = "password"; };
  # e.g. { nixlab, ... }: nixlab.database { name = "myapp-db"; namespace = "myapp"; }
  # With backups on, a nightly pg_dump (backups.dumpSchedule) lands on the
  # volume <name>-dumps, which is what's backed up, not the live database's
  # files (lib/pg-dump.nix); nixlab restore-db restores from it.
  database =
    {
      name,
      namespace ? name,
      database ? "app",
      username ? "app",
      storage ? "5Gi",
      image ? "docker.io/library/postgres:17.12-alpine@sha256:f9cf3e1f0066f0eb0c48707d864f0ac5941e9ff454a072077d97a4d278d07d73",
      syncWave ? 3, # before the apps using it (4)
    }:
    let
      labels = {
        "app.kubernetes.io/name" = name;
      };
      claim = "${name}-data";
      dumps = vars.backups.enable || vars.backups.apps.enable;
      dump = import ./pg-dump.nix {
        name = "${name}-dump";
        inherit namespace image database;
        claim = "${name}-dumps";
        inherit (vars) storageClass;
        size = storage;
        schedule = vars.backups.dumpSchedule;
        host = name;
        user = username;
        passwordSecret = name;
        prefix = database;
        # nixlab restore-db and restore-all find the databases by it.
        labels."nixlab/database" = name;
      };
    in
    {
      # Its nightly dump, with backups on (next to it, as Nextcloud's).
      applications."${name}-dump" = lib.mkIf dumps {
        inherit namespace;
        syncWave = syncWave + 1;
        yamls = map builtins.toJSON [
          dump.pvc
          dump.cronJob
        ];
      };
      applications.${name} = {
        inherit namespace syncWave;
        yamls = map builtins.toJSON [
          {
            apiVersion = "v1";
            kind = "PersistentVolumeClaim";
            metadata = {
              name = claim;
              inherit namespace labels;
            };
            spec = {
              accessModes = [ "ReadWriteOnce" ];
              storageClassName = vars.storageClass;
              resources.requests.storage = storage;
            };
          }
          {
            apiVersion = "apps/v1";
            kind = "StatefulSet";
            metadata = { inherit name namespace labels; };
            spec = {
              serviceName = name;
              replicas = 1;
              selector.matchLabels = labels;
              template = {
                metadata = { inherit labels; };
                spec = {
                  automountServiceAccountToken = false;
                  securityContext = {
                    runAsUser = 70;
                    runAsGroup = 70;
                    fsGroup = 70;
                    runAsNonRoot = true;
                  };
                  containers = [
                    {
                      name = "postgres";
                      inherit image;
                      securityContext.allowPrivilegeEscalation = false;
                      env = [
                        {
                          name = "POSTGRES_DB";
                          value = database;
                        }
                        {
                          name = "POSTGRES_USER";
                          value = username;
                        }
                        {
                          name = "POSTGRES_PASSWORD";
                          valueFrom.secretKeyRef = {
                            inherit name;
                            key = "password";
                          };
                        }
                        {
                          name = "PGDATA";
                          value = "/var/lib/postgresql/data/pgdata";
                        }
                      ];
                      ports = [
                        {
                          name = "postgres";
                          containerPort = 5432;
                        }
                      ];
                      readinessProbe.exec.command = [
                        "pg_isready"
                        "-U"
                        username
                        "-d"
                        database
                      ];
                      volumeMounts = [
                        {
                          name = "data";
                          mountPath = "/var/lib/postgresql/data";
                        }
                      ];
                      resources = {
                        requests = {
                          cpu = "50m";
                          memory = "128Mi";
                        };
                        limits.memory = "512Mi";
                      };
                    }
                  ];
                  volumes = [
                    {
                      name = "data";
                      persistentVolumeClaim.claimName = claim;
                    }
                  ];
                };
              };
            };
          }
          {
            apiVersion = "v1";
            kind = "Service";
            metadata = { inherit name namespace labels; };
            spec = {
              selector = labels;
              ports = [
                {
                  name = "postgres";
                  port = 5432;
                  targetPort = "postgres";
                }
              ];
            };
          }
        ];
      };
      # Its password, generated; username and database, literal. (Postgres
      # reads it only when it creates the database.)
      nixlab.appSecrets.${name} = {
        inherit namespace;
        keys.password = {
          generate = 32;
          database = "kubectl -n ${namespace} exec statefulset/${name} -- psql -U ${username} -d ${database} -c \"ALTER USER ${username} PASSWORD '<new password>'\"";
        };
      };
      # Its dumps, not its live files.
      nixlab.backupVolumes = lib.optional dumps {
        inherit namespace;
        claim = "${name}-dumps";
      };
    };

  # One app, two ways to run it: on Kubernetes (like nixlab.webApp), or
  # natively on a node, as a NixOS service (`nixos`) or a Podman container
  # (`image`). Either way it gets a route at `host` with a certificate, a
  # DNS name, its Secrets, and its `state` kept and backed up. Switching is
  # `runtime`; `nix run .#move-app` moves the data along.
  #   { nixlab, ... }: nixlab.app {
  #     name = "jellyfin"; host = "jellyfin.${nixlab.vars.domain}"; port = 8096;
  #     image = "docker.io/jellyfin/jellyfin:10.11.0";
  #     state = { "/config" = "5Gi"; };
  #     runtime = "native"; node = "mymaster";
  #   }
  app =
    {
      name,
      port,
      host ? "${name}.${vars.domain}", # null: no route
      namespace ? name,
      image ? null, # the container: Kubernetes, or Podman natively
      nixos ? null, # native only: a NixOS module running it instead of `image`
      state ? { }, # { "/config" = "5Gi"; }: its data (Kubernetes: volume sizes)
      env ? { },
      secretEnv ? { }, # { VAR = { secret; key; }; }
      secrets ? { }, # as nixlab.webApp's (made by nix run .#secrets -- sync)
      runtime ? "kubernetes", # or "native"
      node ? null, # native: the node (hostname) it runs on
      stateOn ? "node", # native: "nas" keeps `state` on the NAS (NFS)
      devices ? [ ], # [ "/dev/ttyUSB0" ]: host devices (on `node`)
      syncWave ? 4,
      ...
    }@args:
    assert lib.assertMsg (lib.elem runtime [
      "kubernetes"
      "native"
    ]) "nixlab.app ${name}: runtime is \"kubernetes\" or \"native\", not \"${runtime}\"";
    assert lib.assertMsg (
      runtime == "native" || image != null
    ) "nixlab.app ${name}: on Kubernetes it needs an image";
    assert lib.assertMsg (
      runtime == "kubernetes" || node != null
    ) "nixlab.app ${name}: native apps need a node";
    assert lib.assertMsg (
      runtime == "kubernetes" || image != null || nixos != null
    ) "nixlab.app ${name}: native apps need an image or a nixos module";
    # The login sits in the Kubernetes gateway (Traefik): a native app would
    # be published without it.
    assert lib.assertMsg (runtime == "kubernetes" || !(args.auth or false))
      "nixlab.app ${name}: auth = true isn't available for native apps yet (the login runs in the Kubernetes gateway): keep the app on Kubernetes, or reach it over the VPN only";
    if runtime == "kubernetes" then
      assert lib.assertMsg (
        stateOn == "node"
      ) "nixlab.app ${name}: stateOn = \"nas\" is for native apps (runtime = \"native\")";
      assert lib.assertMsg (
        !(args ? storage)
      ) "nixlab.app ${name}: its volumes are state (state = { \"/data\" = \"1Gi\"; }), not storage";
      webApp (
        removeAttrs args [
          "runtime"
          "nixos"
          "state"
          "stateOn"
        ]
        // {
          inherit image node devices;
          storage = state;
        }
      )
    else
      let
        extra = nativeSettings {
          who = "nixlab.app ${name}";
          inherit args;
          container = nixos == null;
          own = [
            "name"
            "port"
            "host"
            "namespace"
            "image"
            "nixos"
            "state"
            "env"
            "secretEnv"
            "secrets"
            "runtime"
            "node"
            "stateOn"
            "syncWave"
            "exposure"
            "healthcheck"
          ];
        };
      in
      assert lib.assertMsg (extra.errors == [ ]) (lib.concatStringsSep "\n" extra.errors);
      {
        nixlab.nativeApps.${name} = {
          inherit
            name
            namespace
            node
            port
            host
            image
            nixos
            syncWave
            secretEnv
            ;
          inherit (extra) podmanOptions owner responseHeaders;
          command = args.command or null;
          args = args.args or null;
          exposure = vars.exposure.of host (args.exposure or null);
          stateSizes = state;
          inherit stateOn devices;
          env = lib.mapAttrs (_: toString) env;
          state = lib.attrNames state;
        };
        nixlab.appSecrets = lib.mapAttrs (_: keys: { inherit namespace keys; }) secrets;
        nixlab.healthchecks = lib.optionalAttrs (args ? healthcheck) { ${name} = args.healthcheck; };
      };

  # An app from a Compose file (docker-compose.yml), as one nixlab.webApp:
  # `service` is the app (its route, its port), the other services run next
  # to it in the same pod and reach each other by their names, as in Compose
  # (their names point at 127.0.0.1, so two services can't use one port).
  # Named volumes become backed-up volumes; bind mounts, `build` and
  # `env_file` aren't supported (each says what to do instead), nor are
  # Compose keys nixlab can't carry over (privileged, network_mode, ...:
  # `check` below lists what it reads and what it ignores).
  #   { nixlab, ... }: nixlab.composeApp {
  #     name = "paperless"; file = ./paperless/docker-compose.yml;
  #     service = "webserver"; volumeSizes.data = "10Gi";
  #   }
  composeApp =
    {
      name,
      file, # the Compose file
      service ? null, # the service the route goes to (default: the only one with ports)
      port ? null, # its port (default: the container side of its first ports entry)
      host ? "${name}.${vars.domain}",
      namespace ? name,
      volumeSizes ? { }, # { db = "5Gi"; }: per named volume (default 1Gi)
      runtime ? "kubernetes", # or "native": under Podman on `node`
      ...
    }@args:
    assert lib.assertMsg (lib.elem runtime [
      "kubernetes"
      "native"
    ]) "nixlab.composeApp ${name}: runtime is \"kubernetes\" or \"native\", not \"${runtime}\"";
    assert lib.assertMsg (
      runtime == "kubernetes" || (args.node or null) != null
    ) "nixlab.composeApp ${name}: native apps need a node";
    assert lib.assertMsg (
      runtime == "native" || (args.stateOn or "node") == "node"
    ) "nixlab.composeApp ${name}: stateOn = \"nas\" is for native apps (runtime = \"native\")";
    assert lib.assertMsg (runtime == "kubernetes" || !(args.auth or false))
      "nixlab.composeApp ${name}: auth = true isn't available for native apps yet (the login runs in the Kubernetes gateway): keep the app on Kubernetes, or reach it over the VPN only";
    assert lib.assertMsg
      (lib.all (k: !(args ? ${k})) [
        "image"
        "command"
        "args"
        "storage"
      ])
      "nixlab.composeApp ${name}: image, command and args come from the Compose file, and its volumes are its named volumes (volumeSizes): remove ${
        lib.concatStringsSep ", " (
          lib.filter (k: args ? ${k}) [
            "image"
            "command"
            "args"
            "storage"
          ]
        )
      }";
    # A module (it needs pkgs to read the file), returned inside imports:
    # app modules return attrsets.
    {
      # (move-app refuses these: lib/apps-data.nix)
      nixlab.composeApps = [ name ];
      imports = [
        (
          { pkgs, ... }:
          let
            compose = lib.importJSON (
              pkgs.runCommand "compose-${name}.json" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
                yq -o json . ${file} > $out
              ''
            );
            services =
              compose.services or (throw "nixlab.composeApp ${name}: ${toString file} has no services");
            fail = msg: throw "nixlab.composeApp ${name}: ${msg}";

            withPorts = lib.attrNames (lib.filterAttrs (_: s: (s.ports or [ ]) != [ ]) services);
            main =
              if service != null then
                service
              else if lib.length withPorts == 1 then
                lib.head withPorts
              else
                fail "say which service is the app (service = \"...\"; services with ports: ${lib.concatStringsSep ", " withPorts})";
            mainService = services.${main} or (fail "no service ${main} in ${toString file}");

            # "8080:80", "80", "127.0.0.1:8080:80/tcp", { target = 80; }: the container's port.
            containerPort =
              p:
              if lib.isAttrs p then
                p.target
              else if lib.isInt p then
                p
              else
                lib.toInt (lib.head (lib.splitString "/" (lib.last (lib.splitString ":" p))));
            appPort =
              if port != null then
                port
              else if (mainService.ports or [ ]) != [ ] then
                containerPort (lib.head mainService.ports)
              else
                fail "service ${main} has no ports: set port";

            # Volumes: "name:/path[:ro]" or { type = "volume"; source; target; }.
            parseVolume =
              svc: v:
              let
                long = lib.isAttrs v;
                parts = lib.splitString ":" v;
                source =
                  if long then
                    v.source or null
                  else if lib.length parts >= 2 then
                    lib.elemAt parts 0
                  else
                    null;
                target =
                  if long then
                    v.target
                  else if lib.length parts >= 2 then
                    lib.elemAt parts 1
                  else
                    v;
                isBind =
                  source != null
                  && (
                    lib.hasPrefix "." source
                    || lib.hasPrefix "/" source
                    || lib.hasPrefix "~" source
                    || (long && (v.type or "volume") == "bind")
                  );
              in
              if source == null then
                fail "service ${svc}: anonymous volume ${target}: give it a name (name:${target})"
              else if isBind then
                fail "service ${svc}: bind mount ${source}:${target} isn't supported (data must live in a volume nixlab backs up): use a named volume"
              else
                { inherit source target; };
            volumesOf = svc: map (parseVolume svc) (services.${svc}.volumes or [ ]);
            named = lib.unique (
              lib.concatMap (svc: map (v: v.source) (volumesOf svc)) (lib.attrNames services)
            );
            claimOf = vol: "${name}-${vol}";

            envOf =
              svc:
              let
                e = services.${svc}.environment or { };
              in
              if lib.isList e then
                lib.listToAttrs (
                  map (
                    kv:
                    let
                      p = lib.splitString "=" kv;
                    in
                    lib.nameValuePair (lib.head p) (lib.concatStringsSep "=" (lib.tail p))
                  ) e
                )
              else
                lib.mapAttrs (_: v: if v == null then "" else toString v) e;
            # A string command splits into words like a shell does: on spaces,
            # except inside '...' or "..." (as Compose does).
            words =
              c:
              if c == null then
                null
              else if lib.isList c then
                map toString c
              else
                let
                  step =
                    st: ch:
                    if st.quote != null then
                      (if ch == st.quote then st // { quote = null; } else st // { cur = st.cur + ch; })
                    else if ch == "\"" || ch == "'" then
                      st
                      // {
                        quote = ch;
                        started = true;
                      }
                    else if ch == " " || ch == "\t" then
                      (
                        if st.started then
                          st
                          // {
                            words = st.words ++ [ st.cur ];
                            cur = "";
                            started = false;
                          }
                        else
                          st
                      )
                    else
                      st
                      // {
                        cur = st.cur + ch;
                        started = true;
                      };
                  end = lib.foldl' step {
                    words = [ ];
                    cur = "";
                    quote = null;
                    started = false;
                  } (lib.stringToCharacters c);
                in
                if end.quote != null then
                  fail "unterminated quote in command: ${c}"
                else
                  end.words ++ lib.optional end.started end.cur;

            # The Compose keys nixlab carries over, and those it ignores (what
            # they do happens anyway, or doesn't matter here): any other key
            # is refused, not dropped.
            reads = [
              "image"
              "ports"
              "volumes"
              "environment"
              "entrypoint"
              "command"
              "user"
              "working_dir"
              "cap_add"
              "cap_drop"
              "extra_hosts"
              "tmpfs"
              "devices"
            ];
            ignored = [
              "build" # with an image: the image
              "depends_on" # every service starts with the pod (natively: after the app)
              "healthcheck"
              "restart" # Kubernetes and systemd restart them anyway
              "container_name"
              "labels"
              "logging"
              "expose"
              "links" # the services reach each other by name anyway
              "networks" # the services share one network
            ];
            hints = {
              privileged = "nixlab doesn't run Compose services privileged: for a device, use devices";
              network_mode = "the services share the app's network";
              pid = "each service has its own process namespace";
              ipc = "each service has its own IPC namespace";
              secrets = "use secretEnv (nixlab's Secrets)";
              configs = "put the file in a named volume, or the setting in environment";
              security_opt = "the container runs with the runtime's default profile";
              sysctls = "set them on the node (overrides.nixos)";
              ulimits = "set them on the node (overrides.nixos)";
              volumes_from = "mount the same named volume";
              shm_size = "mount a tmpfs at /dev/shm";
            };
            check =
              svc:
              let
                s = services.${svc};
                unsupported = lib.filter (k: !(lib.elem k (reads ++ ignored)) && !(lib.hasPrefix "x-" k)) (
                  lib.attrNames s
                );
              in
              if s ? build && !(s ? image) then
                fail "service ${svc} is built from source (build): nixlab needs an image, push it to a registry first"
              else if s ? env_file then
                fail "service ${svc}: env_file isn't supported: put the values in environment, and secrets in secretEnv"
              else if !(s ? image) then
                fail "service ${svc} has no image"
              else if unsupported != [ ] then
                fail "service ${svc}: ${
                  lib.concatMapStringsSep "; " (
                    k: "${k} isn't supported" + lib.optionalString (hints ? ${k}) " (${hints.${k}})"
                  ) unsupported
                }. nixlab reads ${lib.concatStringsSep ", " reads}, and ignores ${lib.concatStringsSep ", " ignored}"
              else if svc != main && s ? devices then
                fail "service ${svc}: devices go to the app's own service (${main}) only"
              else
                builtins.deepSeq [
                  (userOf svc)
                  (devicesOf svc)
                  (extraHostsOf svc)
                  (tmpfsOf svc)
                ] true;

            # user: "1000" or "1000:1000" (numbers: Kubernetes takes no names).
            userOf =
              svc:
              let
                u = toString services.${svc}.user;
                m = builtins.match "([0-9]+)(:([0-9]+))?" u;
              in
              if !(services.${svc} ? user) then
                null
              else if m == null then
                fail "service ${svc}: user \"${u}\": give it as numbers (uid, or uid:gid), as Kubernetes needs"
              else
                {
                  raw = u;
                  uid = lib.toInt (lib.head m);
                  gid = if lib.elemAt m 2 == null then null else lib.toInt (lib.elemAt m 2);
                };
            # devices: "/dev/ttyUSB0" or "/dev/ttyUSB0:/dev/ttyUSB0" (the same path).
            devicesOf =
              svc:
              map (
                d:
                let
                  p = lib.splitString ":" d;
                in
                if !(lib.isString d) then
                  fail "service ${svc}: devices: write each as \"/dev/x\" (or \"/dev/x:/dev/x\")"
                else if lib.length p > 1 && lib.elemAt p 0 != lib.elemAt p 1 then
                  fail "service ${svc}: device ${d}: it's mounted at its own path (${lib.head p}), not another"
                else
                  lib.head p
              ) (services.${svc}.devices or [ ]);
            # extra_hosts: [ "host:ip" "host=ip" ] or { host = ip; }.
            extraHostsOf =
              svc:
              let
                h = services.${svc}.extra_hosts or [ ];
              in
              if lib.isAttrs h then
                lib.mapAttrsToList (host: ip: {
                  inherit host;
                  ip = toString ip;
                }) h
              else
                map (
                  e:
                  let
                    m = builtins.match "([^:=]+)[:=]\\[?([^]]*)]?" e;
                  in
                  if m == null then
                    fail "service ${svc}: extra_hosts entry ${e}: write it as host:ip"
                  else
                    {
                      host = lib.head m;
                      ip = lib.elemAt m 1;
                    }
                ) h;
            # tmpfs: "/run" or "/run:size=64m,mode=1777", one or a list.
            tmpfsOf =
              svc:
              lib.imap0 (
                i: t:
                let
                  p = lib.splitString ":" t;
                  opts = lib.listToAttrs (
                    map (
                      o:
                      let
                        kv = lib.splitString "=" o;
                      in
                      lib.nameValuePair (lib.head kv) (lib.concatStringsSep "=" (lib.tail kv))
                    ) (lib.filter (o: o != "") (lib.splitString "," (lib.concatStringsSep ":" (lib.tail p))))
                  );
                  size = builtins.match "([0-9]+)([bkmg]?)" (opts.size or "");
                in
                if !(lib.isString t) then
                  fail "service ${svc}: tmpfs: write each as \"/path\" or \"/path:size=64m\""
                else if opts ? size && size == null then
                  fail "service ${svc}: tmpfs ${t}: size is a number with b, k, m or g"
                else
                  {
                    raw = t;
                    path = lib.head p;
                    volume = "tmp-${svc}-${toString i}";
                    # As a Kubernetes quantity.
                    sizeLimit =
                      if size == null then
                        null
                      else
                        lib.head size
                        + {
                          "" = "";
                          b = "";
                          k = "Ki";
                          m = "Mi";
                          g = "Gi";
                        }
                        .${lib.elemAt size 1};
                  }
              ) (lib.toList (services.${svc}.tmpfs or [ ]));
            capName = c: lib.removePrefix "CAP_" (lib.toUpper c);

            # On Kubernetes: the container fields a service's keys become
            # (its tmpfs mounts aside).
            k8sFields =
              svc:
              let
                s = services.${svc};
                u = userOf svc;
                securityContext =
                  lib.optionalAttrs (u != null) (
                    {
                      runAsUser = u.uid;
                    }
                    // lib.optionalAttrs (u.gid != null) { runAsGroup = u.gid; }
                  )
                  // lib.optionalAttrs (s ? cap_add || s ? cap_drop) {
                    capabilities =
                      lib.optionalAttrs (s ? cap_add) { add = map capName s.cap_add; }
                      // lib.optionalAttrs (s ? cap_drop) { drop = map capName s.cap_drop; };
                  };
              in
              lib.optionalAttrs (s ? working_dir) { workingDir = s.working_dir; }
              // lib.optionalAttrs (securityContext != { }) { inherit securityContext; };
            tmpfsMounts =
              svc:
              map (t: {
                name = t.volume;
                mountPath = t.path;
              }) (tmpfsOf svc);
            tmpfsVolumes = lib.concatMap (
              svc:
              map (t: {
                name = t.volume;
                emptyDir = {
                  medium = "Memory";
                }
                // lib.optionalAttrs (t.sizeLimit != null) { inherit (t) sizeLimit; };
              }) (tmpfsOf svc)
            ) (lib.attrNames services);
            # Natively: the same keys as Podman options.
            podmanOptionsOf =
              svc:
              let
                s = services.${svc};
                u = userOf svc;
              in
              lib.optional (u != null) "--user=${u.raw}"
              ++ lib.optional (s ? working_dir) "--workdir=${s.working_dir}"
              ++ map (c: "--cap-add=${capName c}") (s.cap_add or [ ])
              ++ map (c: "--cap-drop=${capName c}") (s.cap_drop or [ ])
              ++ map (t: "--tmpfs=${t.raw}") (tmpfsOf svc);
            # Every service's extra_hosts (one network: the pod's, or the app
            # container's, which the others join).
            extraHosts = lib.concatMap extraHostsOf (lib.attrNames services);

            sidecar =
              svc:
              let
                s = services.${svc};
              in
              assert check svc;
              {
                name = svc;
                inherit (s) image;
                env = lib.mapAttrsToList (n: v: {
                  name = n;
                  value = v;
                }) (envOf svc);
                volumeMounts =
                  map (v: {
                    name = claimOf v.source;
                    mountPath = v.target;
                  }) (volumesOf svc)
                  ++ tmpfsMounts svc;
              }
              // lib.optionalAttrs (s ? entrypoint) { command = words s.entrypoint; }
              // lib.optionalAttrs (s ? command) { args = words s.command; }
              # (webApp's allowPrivilegeEscalation = false is replaced by a
              # sidecar's own securityContext: kept here.)
              // lib.recursiveUpdate { securityContext.allowPrivilegeEscalation = false; } (k8sFields svc);

            others = lib.filter (svc: svc != main) (lib.attrNames services);
            mainVolumes = volumesOf main;

            # Natively: the entrypoint and arguments as one command, or the
            # arguments alone (the image's entrypoint stays).
            nativeCommand =
              svc:
              let
                s = services.${svc};
              in
              if s ? entrypoint then
                words s.entrypoint ++ (if s ? command then words s.command else [ ])
              else
                null;
            nativeArgs =
              svc:
              let
                s = services.${svc};
              in
              if !(s ? entrypoint) && s ? command then words s.command else null;
            # Natively, the node's side of the first ports entry ("8080:80" ->
            # 8080; "80" -> the container's port): where the gateway reaches it.
            hostPort =
              let
                p = lib.head (mainService.ports or [ appPort ]);
              in
              if lib.isString p && lib.length (lib.splitString ":" p) >= 2 then
                lib.toInt (lib.elemAt (lib.reverseList (lib.splitString ":" p)) 1)
              else if lib.isAttrs p && p ? published then
                lib.toInt (toString p.published)
              else
                appPort;
            extra = nativeSettings {
              who = "nixlab.composeApp ${name}";
              inherit args;
              own = [
                "name"
                "file"
                "service"
                "port"
                "host"
                "namespace"
                "volumeSizes"
                "runtime"
                "node"
                "stateOn"
                "env"
                "secretEnv"
                "secrets"
                "syncWave"
                "exposure"
                "healthcheck"
                "devices"
              ];
            };
            native = {
              nixlab.nativeApps.${name} = {
                inherit name namespace host;
                inherit (args) node;
                inherit (extra) responseHeaders;
                podmanOptions =
                  extra.podmanOptions ++ podmanOptionsOf main ++ map (h: "--add-host=${h.host}:${h.ip}") extraHosts;
                devices = devicesOf main ++ args.devices or [ ];
                port = if port != null then port else hostPort;
                containerPort = appPort;
                inherit (mainService) image;
                command = nativeCommand main;
                args = nativeArgs main;
                env = envOf main // lib.mapAttrs (_: toString) (args.env or { });
                secretEnv = args.secretEnv or { };
                volumes = mainVolumes;
                sidecars = lib.genAttrs others (
                  svc:
                  assert check svc;
                  {
                    inherit (services.${svc}) image;
                    env = envOf svc;
                    command = nativeCommand svc;
                    args = nativeArgs svc;
                    volumes = volumesOf svc;
                    podmanOptions = podmanOptionsOf svc;
                  }
                );
                hostAliases = lib.attrNames services;
                exposure = vars.exposure.of host (args.exposure or null);
                # Its data (the named volumes) on the node, or on the NAS.
                stateOn = args.stateOn or "node";
              }
              // lib.optionalAttrs (args ? syncWave) { inherit (args) syncWave; };
              nixlab.appSecrets = lib.mapAttrs (_: keys: { inherit namespace keys; }) (args.secrets or { });
              nixlab.healthchecks = lib.optionalAttrs (args ? healthcheck) { ${name} = args.healthcheck; };
            };
          in
          assert check main;
          # Natively, check every service's volumes now (the render itself only
          # needs the route), so a bind mount is refused as on Kubernetes.
          if runtime == "native" then
            builtins.deepSeq (map volumesOf (lib.attrNames services)) (
              assert lib.assertMsg (extra.errors == [ ]) (lib.concatStringsSep "\n" extra.errors);
              native
            )
          else
            webApp (
              removeAttrs args [
                "file"
                "service"
                "volumeSizes"
                "runtime"
                "stateOn"
              ]
              // {
                inherit name namespace host;
                inherit (mainService) image;
                port = appPort;
                env = envOf main // (args.env or { });
                # Each named volume is a claim ("<name>-<volume>"), mounted where each
                # service has it (services may share one).
                claims = lib.genAttrs named (vol: volumeSizes.${vol} or "1Gi") // args.claims or { };
                mounts =
                  lib.listToAttrs (map (v: lib.nameValuePair v.target v.source) mainVolumes) // args.mounts or { };
                sidecars = map sidecar others ++ args.sidecars or [ ];
                hostAliases = [
                  {
                    ip = "127.0.0.1";
                    hostnames = lib.attrNames services;
                  }
                ]
                ++ map (h: {
                  inherit (h) ip;
                  hostnames = [ h.host ];
                }) extraHosts
                ++ args.hostAliases or [ ];
                devices = devicesOf main ++ args.devices or [ ];
                extraVolumes = tmpfsVolumes ++ args.extraVolumes or [ ];
                extraMounts = tmpfsMounts main ++ args.extraMounts or [ ];
                container = lib.recursiveUpdate (k8sFields main) (args.container or { });
              }
              // lib.optionalAttrs (mainService ? entrypoint) { command = words mainService.entrypoint; }
              // lib.optionalAttrs (mainService ? command) { args = words mainService.command; }
            )
        )
      ];
    };
}
