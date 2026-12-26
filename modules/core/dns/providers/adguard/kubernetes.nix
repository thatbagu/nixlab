# AdGuard Home in the cluster (dns.provider = "adguard", dns.enable):
# the lab's DNS server at dns.address, the address Pi-hole would have
# (contract.nix has its config). One replica (its work dir, query
# log and stats, on a volume: a handover would need an admin to copy it
# over, like Pi-hole's; several replicas can't share one AdGuard work dir
# without a shared filesystem nixlab doesn't assume), with every name the
# lab serves as a record of its own (no ExternalDNS: like Blocky, AdGuard
# has no provider for it), the lab's ad lists by URL, and the upstream.
#
# AdGuard rewrites its config file at runtime (query log and stats
# settings, filter list timestamps), so its ConfigMap (rendered declarative,
# like Pi-hole's chart values) is only the start: an init container copies
# it into the work dir's volume at every pod start (so a changed ConfigMap
# always wins, the same "config-only, nothing moves" switch Pi-hole and
# Blocky have) and hashes the admin password into it (bcrypt, as AdGuard's
# config needs it; htpasswd, over a pipe, never a command-line argument;
# `nixlab.images.htpasswd`, the only image here besides AdGuard's own).
#
# Its admin UI is routed like Pi-hole's (its own names, "lan"), but behind
# nixlab's login too (modules/k8s/platform/core/web-uis.nix's forward-auth
# middleware, reused here): it's an admin tool. That login only exists
# once another of nixlab's own web UIs turns it on (vars.adminLogin.enable,
# web-uis.nix): without it, AdGuard's own admin password is still required,
# as Pi-hole's route needs none of this and still asks for its password.
#
# A module of nixlab's top-level evaluation (modules/top-level.nix): its
# nixidy module, merged into nixlab.modules.nixidy.dns with the other
# providers'.
{
  nixlab.modules.nixidy.dns =
    {
      lib,
      config,
      ...
    }:

    let
      # The lab, read from the top-level evaluation (this evaluation's own
      # nixlab.top option: modules/top-level.nix), not from module arguments
      # threaded in through extraSpecialArgs.
      inherit (config.nixlab.top) lab;
      vars = lab.settings._nixlab.derived;
      nixlab = lab.library;
      # What the lab's DNS serves (core/dns/): every routed name at the
      # gateway, the VPN-only ones at the VPN's proxy, the upstream, the lists.
      dns = nixlab.core.dns.for {
        derived = vars;
        nixidy = config;
      };
      inherit (nixlab.core.dns.providers) adguard;
      on = vars.layers.dns && vars.dnsProvider == "adguard";
      namespace = vars.namespaces.adguard;
      labels."app.kubernetes.io/name" = "adguard";
      # Its fixed LAN address, the network stack's way (k8s/backends/network/),
      # shared by its UDP and TCP Services (as Pi-hole's and Blocky's are).
      lb = nixlab.network.lbService {
        ip = dns.server;
        sharingKey = "${dns.provider}-svc";
      };

      # Its config: schema_version is set here, next to the image it's pinned
      # for (nixlab.images.adguardhome), not in contract.nix (shared
      # with the native deployment, which gets its own from nixpkgs' package).
      # safeFsPatterns: the same local-file allowance as the native deployment
      # (its own store path there, its work dir here), the same settings
      # builder, so a local filter's plain path is accepted identically on
      # both runtimes.
      settings =
        adguard.settings {
          inherit dns;
          lists = map (l: l.url) dns.blocklists;
          dnsPort = adguard.ports.podDns;
          httpAddress = "0.0.0.0:${toString adguard.ports.http}";
          safeFsPatterns = [ "${workDir}/*" ];
        }
        // {
          schema_version = 35;
        };
      # (YAML takes JSON as it is.)
      configText = builtins.toJSON settings;

      configMap = {
        apiVersion = "v1";
        kind = "ConfigMap";
        metadata = {
          name = "adguard";
          inherit namespace labels;
        };
        data."config.yml" = configText;
      };

      # Its work dir (query log, stats): a volume, backed up per app
      # (core/dns backupClaim, app-backups.nix).
      workClaim = {
        apiVersion = "v1";
        kind = "PersistentVolumeClaim";
        metadata = {
          name = "adguard-work";
          inherit namespace labels;
        };
        spec = {
          accessModes = [ "ReadWriteOnce" ];
          storageClassName = vars.storageClass;
          resources.requests.storage = "1Gi";
        };
      };

      workDir = "/opt/adguardhome/work";
      configPath = "${workDir}/AdGuardHome.yaml";

      # Copies the ConfigMap into the work dir (AdGuard rewrites it at
      # runtime: the pod's own volume, never the ConfigMap itself) and hashes
      # the admin password into it (adguard.adminPasswordPlaceholder).
      initContainer = {
        name = "setup-config";
        image = nixlab.images.htpasswd;
        command = [
          "/bin/sh"
          "-c"
        ];
        args = [
          ''
            set -eo pipefail
            cp /config-template/config.yml ${configPath}
            hash=$(htpasswd -n -i -B -C 10 admin < /secrets/password | cut -d: -f2-)
            sed -i "s|${adguard.adminPasswordPlaceholder}|$hash|" ${configPath}
          ''
        ];
        volumeMounts = [
          {
            name = "config-template";
            mountPath = "/config-template";
            readOnly = true;
          }
          {
            name = "work";
            mountPath = workDir;
          }
          {
            name = "secrets";
            mountPath = "/secrets";
            readOnly = true;
          }
        ];
        securityContext = {
          allowPrivilegeEscalation = false;
          capabilities.drop = [ "ALL" ];
        };
      };

      httpGet = {
        path = "/";
        port = "http";
      };
      container = {
        name = "adguard";
        image = nixlab.images.adguardhome;
        args = [
          "--no-check-update"
          "--work-dir"
          workDir
          "--config"
          configPath
        ];
        ports = [
          {
            name = "dns-udp";
            containerPort = adguard.ports.podDns;
            protocol = "UDP";
          }
          {
            name = "dns-tcp";
            containerPort = adguard.ports.podDns;
            protocol = "TCP";
          }
          {
            name = "http";
            containerPort = adguard.ports.http;
            protocol = "TCP";
          }
        ];
        readinessProbe = {
          inherit httpGet;
          periodSeconds = 10;
        };
        livenessProbe = {
          inherit httpGet;
          initialDelaySeconds = 30;
          periodSeconds = 30;
        };
        resources.requests = {
          cpu = "10m";
          memory = "128Mi";
        };
        # AdGuard's own image sets cap_net_bind_service on its binary (its
        # Dockerfile: setcap, for a port below 1024, which podDns isn't here);
        # allowPrivilegeEscalation = false (every container here) sets
        # no_new_privs, which the kernel then enforces against that file
        # capability too: without it already in the container's permitted set,
        # exec itself is refused ("operation not permitted", not AdGuard's
        # own). Added back, never used (podDns is unprivileged), only so exec
        # isn't denied.
        securityContext = {
          allowPrivilegeEscalation = false;
          capabilities = {
            drop = [ "ALL" ];
            add = [ "NET_BIND_SERVICE" ];
          };
        };
        volumeMounts = [
          {
            name = "work";
            mountPath = workDir;
          }
        ];
      };

      deployment = {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = {
          name = "adguard";
          inherit namespace labels;
        };
        spec = {
          replicas = vars.defaultReplicas;
          # One replica, a ReadWriteOnce volume: a new pod waits for the old
          # one to let go of it (RollingUpdate would schedule both at once and
          # neither would start).
          strategy.type = "Recreate";
          selector.matchLabels = labels;
          template = {
            metadata = {
              inherit labels;
              # It's copied into the work dir at start: a new one rolls the pod.
              annotations."checksum/config" = builtins.hashString "sha256" configText;
            };
            spec = {
              securityContext.fsGroup = 1000;
              initContainers = [ initContainer ];
              containers = [ container ];
              volumes = [
                {
                  name = "config-template";
                  configMap.name = "adguard";
                }
                {
                  name = "work";
                  persistentVolumeClaim.claimName = "adguard-work";
                }
                {
                  name = "secrets";
                  secret = {
                    secretName = dns.adminSecret.name;
                    items = [
                      {
                        inherit (dns.adminSecret) key;
                        path = "password";
                      }
                    ];
                  };
                }
              ];
            };
          };
        };
      };

      # DNS at dns.address, port 53 (UDP and TCP, a Service each, as the chart's
      # Pi-hole and Blocky's DaemonSet have them).
      dnsService = protocol: {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          name = "adguard-dns-${lib.toLower protocol}";
          inherit namespace labels;
          inherit (lb) annotations;
        };
        spec = {
          type = "LoadBalancer";
          inherit (lb) loadBalancerIP;
          selector = labels;
          ports = [
            {
              name = "dns-${lib.toLower protocol}";
              port = adguard.ports.dns;
              targetPort = adguard.ports.podDns;
              inherit protocol;
            }
          ];
        };
      };
      # Its web UI, in the cluster only (the admin route below).
      httpService = {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          name = "adguard-http";
          inherit namespace labels;
        };
        spec = {
          selector = labels;
          ports = [
            {
              name = "http";
              port = adguard.ports.http;
              targetPort = "http";
              protocol = "TCP";
            }
          ];
        };
      };

      # The login in front of nixlab's own web UIs without one
      # (modules/k8s/platform/core/web-uis.nix): reused here, as that file
      # does, for AdGuard's admin UI. Only there once another UI turns it on
      # (vars.adminLogin.enable): web-uis.nix only deploys the login app then,
      # so without it AdGuard's route is plain "lan" (its own admin password
      # still required), like Pi-hole's.
      login = vars.adminLogin;
      loginMiddlewareName = "nixlab-admin-login";
      loginFilter = {
        type = "ExtensionRef";
        extensionRef = {
          group = "traefik.io";
          kind = "Middleware";
          name = loginMiddlewareName;
        };
      };
      loginMiddleware = {
        apiVersion = "traefik.io/v1alpha1";
        kind = "Middleware";
        metadata = {
          name = loginMiddlewareName;
          inherit namespace;
          annotations."argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
        };
        spec.forwardAuth = {
          address = nixlab.net.serviceUrl {
            inherit (login) name;
            # nixlab.webApp's own default (namespace ? name): admin-login
            # has no namespace of its own to read.
            namespace = login.name;
            path = "/";
          };
          trustForwardHeader = false;
          authResponseHeaders = [
            "X-Auth-Request-User"
            "X-Auth-Request-Email"
          ];
        };
      };

      # Its web UI at http://adguard.home and http://adguard.test (LAN names,
      # plain HTTP: no public certificate exists for them), as Pi-hole's.
      adguardRoute = nixlab.exposeRoute {
        name = "adguard";
        inherit namespace;
        exposure = "lan";
        setting = null;
        route = {
          apiVersion = "gateway.networking.k8s.io/v1";
          kind = "HTTPRoute";
          metadata = {
            name = "adguard";
            inherit namespace;
          };
          spec = {
            parentRefs = [
              {
                inherit (vars.gateway) name namespace;
                sectionName = "http";
              }
            ];
            # Its LAN names: the first two of core/dns selfNames (adguard.home,
            # adguard.test; the third, adguard.<domain>, is only in its hosts file).
            hostnames = lib.take 2 dns.selfNames;
            rules = [
              (
                {
                  backendRefs = [
                    {
                      name = "adguard-http";
                      port = adguard.ports.http;
                    }
                  ];
                }
                // lib.optionalAttrs login.enable { filters = [ loginFilter ]; }
              )
            ];
          };
        };
      };
    in
    {
      docs.services.adguard.summary = "The lab's DNS: AdGuard Home, network-wide ad blocking, your routes as records, declarative.";

      # AdGuard Home - network-wide ad blocking, declarative
      # (Plain HTTP: no HTTPS listener for its LAN names.)
      nixlab.gateway.exposures = lib.mkIf (on && vars.layers.ingress) (
        lib.mapAttrs (_: e: e // { https = false; }) adguardRoute.gateway
      );
      applications.adguard = lib.mkIf on {
        inherit namespace;
        syncWave = 2;
        yamls = map builtins.toJSON (
          [
            configMap
            workClaim
            deployment
            (dnsService "UDP")
            (dnsService "TCP")
          ]
          ++ lib.optionals vars.layers.ingress (
            [ httpService ] ++ lib.optional login.enable loginMiddleware ++ adguardRoute.objects
          )
        );
      };
    };
}
