# Technitium DNS Server in the cluster (dns.provider = "technitium",
# dns.enable): the lab's DNS server at dns.address, the address Pi-hole
# would have (contract.nix has its config, as a desired state
# rather than a config file: Technitium has none, see that file's header).
# One replica (its config dir - zones, block lists, query log, stats - on a
# volume: a handover would need an admin to copy it over, like Pi-hole's
# and AdGuard's; several replicas can't share one Technitium config dir
# without a shared filesystem nixlab doesn't assume), with every name the
# lab serves as its own Primary zone (no ExternalDNS: like Blocky and
# AdGuard, Technitium has no provider for it), the lab's ad lists by URL,
# and the upstream.
#
# Unlike AdGuard's and Pi-hole's, Technitium's own config can't be
# pre-written before it starts (its HTTP API is the only way in): the pod
# runs it next to a sidecar container that logs in and converges it
# through that API, the same applyScript the native deployment runs after
# every start (native.nix). Re-running it converges to
# the same state (it's idempotent), so it loops itself (applyLoop below)
# rather than running once and relying on Kubernetes to restart it for the
# next attempt (round 9: a failing run used to exit 1, and a crash-looping
# container's own backoff left it down for minutes at a time - no DNS
# answers at all - with its logs behind `--previous` the moment it crashed
# again): every attempt, successful or not, stays in the one container, in
# one continuous log, with its own short backoff between failures. This
# is also the simplest way to keep Technitium declarative without a
# readiness gate that can prove its settings are already applied
# (AdGuard's and Pi-hole's own readinessProbe can, because their config
# exists before their first request; Technitium's can only be reached once
# Technitium is already answering, which is also the point where the
# sidecar can start reconfiguring it - so there's a brief window, a few
# seconds, after every pod start, where Technitium answers with its own
# defaults before the sidecar's first run catches up): readyMarker below is
# touched only once a run actually succeeds, and the sidecar's own
# readinessProbe reads it, so the pod's readiness reflects whether
# Technitium has actually been configured, not just whether the sidecar
# started. The checksum annotation below forces a fresh pod (and so a
# fresh apply) whenever the rendered settings change.
#
# Its admin UI is routed like Pi-hole's and AdGuard's (its own names,
# "lan"), but behind nixlab's login too (modules/k8s/platform/core/
# web-uis.nix's forward-auth middleware, reused here as ../adguard/
# kubernetes.nix does):
# it's an admin tool. That login only exists once another of nixlab's own
# web UIs turns it on (vars.adminLogin.enable, web-uis.nix): without it,
# Technitium's own admin password is still required, as Pi-hole's and
# AdGuard's routes need none of this and still ask for theirs.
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
      inherit (nixlab.core.dns.providers) technitium;
      on = vars.layers.dns && vars.dnsProvider == "technitium";
      namespace = vars.namespaces.technitium;
      labels."app.kubernetes.io/name" = "technitium";
      # Its fixed LAN address, the network stack's way (k8s/backends/network/),
      # shared by its UDP and TCP Services (as Pi-hole's, Blocky's and
      # AdGuard's are).
      lb = nixlab.network.lbService {
        ip = dns.server;
        sharingKey = "${dns.provider}-svc";
      };

      # Its desired state (contract.nix settings): its console on
      # every interface (behind its own Service, as AdGuard's httpAddress is
      # in the cluster), its DNS protocol on the pod's unprivileged podDns
      # (below: added back only the capability that needs), the upstream and
      # the lists by URL (dns.blocklists, the same source AdGuard's filters
      # and Blocky's denylists take).
      settings = technitium.settings {
        inherit dns;
        lists = map (l: l.url) dns.blocklists;
        webAddress = "0.0.0.0";
        httpPort = technitium.ports.http;
        dnsEndpoint = "0.0.0.0:${toString technitium.ports.podDns},[::]:${toString technitium.ports.podDns}";
      };
      applyScriptText = technitium.applyScript settings;

      # Its config dir (zones, block lists, query log, stats): a volume,
      # backed up per app (core/dns backupClaim, app-backups.nix).
      workClaim = {
        apiVersion = "v1";
        kind = "PersistentVolumeClaim";
        metadata = {
          name = "technitium-work";
          inherit namespace labels;
        };
        spec = {
          accessModes = [ "ReadWriteOnce" ];
          storageClassName = vars.storageClass;
          resources.requests.storage = "1Gi";
        };
      };

      workDir = "/etc/dns";
      passwordMount = "/secrets/password";

      httpGet = {
        path = "/";
        port = "http";
      };
      container = {
        name = "technitium";
        image = nixlab.images."technitium-dns-server";
        env = [
          {
            name = "DNS_SERVER_ADMIN_PASSWORD_FILE";
            value = passwordMount;
          }
        ];
        ports = [
          {
            name = "dns-udp";
            containerPort = technitium.ports.podDns;
            protocol = "UDP";
          }
          {
            name = "dns-tcp";
            containerPort = technitium.ports.podDns;
            protocol = "TCP";
          }
          {
            name = "http";
            containerPort = technitium.ports.http;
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
          memory = "192Mi";
        };
        # Technitium's own image runs as root and binds DNS at its own default
        # (0.0.0.0:53) the instant it starts, before the apply sidecar can
        # reconfigure it onto podDns a moment later (this file's header):
        # NET_BIND_SERVICE is the one capability that's proven necessary, for
        # that brief window alone, and is added back - every other capability
        # stays dropped.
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
          {
            name = "secrets";
            mountPath = "/secrets";
            readOnly = true;
          }
        ];
      };

      # Touched (this file's header) only once a run of applyScriptText actually
      # succeeds: the sidecar's own readinessProbe below reads it, so the pod's
      # readiness means Technitium has been configured, not merely that the
      # sidecar is running. Never removed on a later failure (it keeps
      # retrying in the background; what already converged stays converged).
      readyMarker = "/tmp/nixlab-technitium-applied";
      # Loops applyScriptText (contract.nix) forever instead of
      # running it once (this file's header): it already carries its own
      # `set -eu` and its own `exit 1`s, which only end the `( )` subshell
      # here, not this loop - a failing run is retried after a short backoff
      # (capped at 60s) rather than left to Kubernetes' own container restart.
      applyLoop = ''
        attempt=0
        while true; do
          if (
        ${applyScriptText}
          ); then
            : > ${readyMarker}
            attempt=0
            sleep 300
          else
            attempt=$((attempt + 1))
            delay=$((attempt * 5))
            [ "$delay" -gt 60 ] && delay=60
            echo "nixlab: Technitium's apply failed (attempt $attempt); retrying in ''${delay}s" >&2
            sleep "$delay"
          fi
        done
      '';

      # Converges Technitium to `settings` (this file's header): the exact
      # same script contract.nix hands the native deployment, run
      # here (applyLoop) in nixlab's own curl+jq image (nixlab.images.curl-jq,
      # the one ddns.nix's own script runs in) instead of a container built for
      # this - no privilege of any kind needed, it only talks to the pod's own
      # loopback API.
      applyContainer = {
        name = "apply";
        image = nixlab.images.curl-jq;
        command = [
          "/bin/sh"
          "-c"
        ];
        args = [ applyLoop ];
        env = [
          {
            name = "NIXLAB_TECHNITIUM_PASSWORD_FILE";
            value = passwordMount;
          }
        ];
        resources.requests = {
          cpu = "5m";
          memory = "32Mi";
        };
        # readyMarker is this container's own /tmp, its writable layer (no
        # volume needed): lost on a restart, same as applyLoop's own progress
        # (attempt, the backoff) - correct either way, since a fresh container
        # means a fresh convergence from scratch.
        # sh -c, not a bare "test" exec: kubelet execs this straight off the
        # container's PATH, and there's no guarantee busybox symlinks a
        # standalone "test" binary where it'd find it - sh is certain to be
        # there (applyLoop above already runs under it).
        readinessProbe = {
          exec.command = [
            "sh"
            "-c"
            "test -f ${readyMarker}"
          ];
          periodSeconds = 5;
        };
        securityContext = {
          allowPrivilegeEscalation = false;
          capabilities.drop = [ "ALL" ];
        };
        volumeMounts = [
          {
            name = "secrets";
            mountPath = "/secrets";
            readOnly = true;
          }
        ];
      };

      deployment = {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = {
          name = "technitium";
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
              # The apply sidecar's own script: a new pod (and so a fresh
              # apply) whenever the rendered settings change.
              annotations."checksum/config" = builtins.hashString "sha256" applyScriptText;
            };
            spec = {
              securityContext.fsGroup = 1000;
              containers = [
                container
                applyContainer
              ];
              volumes = [
                {
                  name = "work";
                  persistentVolumeClaim.claimName = "technitium-work";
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
      # Pi-hole, Blocky's and AdGuard's have them).
      dnsService = protocol: {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          name = "technitium-dns-${lib.toLower protocol}";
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
              port = technitium.ports.dns;
              targetPort = technitium.ports.podDns;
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
          name = "technitium-http";
          inherit namespace labels;
        };
        spec = {
          selector = labels;
          ports = [
            {
              name = "http";
              port = technitium.ports.http;
              targetPort = "http";
              protocol = "TCP";
            }
          ];
        };
      };

      # The login in front of nixlab's own web UIs without one
      # (modules/k8s/platform/core/web-uis.nix): reused here, as adguard.nix
      # does, for Technitium's admin UI. Only there once another UI turns it
      # on (vars.adminLogin.enable): web-uis.nix only deploys the login app
      # then, so without it Technitium's route is plain "lan" (its own admin
      # password still required), like Pi-hole's and AdGuard's.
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

      # Its web UI at http://technitium.home and http://technitium.test (LAN
      # names, plain HTTP: no public certificate exists for them), as Pi-hole's
      # and AdGuard's.
      technitiumRoute = nixlab.exposeRoute {
        name = "technitium";
        inherit namespace;
        exposure = "lan";
        setting = null;
        route = {
          apiVersion = "gateway.networking.k8s.io/v1";
          kind = "HTTPRoute";
          metadata = {
            name = "technitium";
            inherit namespace;
          };
          spec = {
            parentRefs = [
              {
                inherit (vars.gateway) name namespace;
                sectionName = "http";
              }
            ];
            # Its LAN names: the first two of core/dns selfNames
            # (technitium.home, technitium.test; the third, technitium.<domain>,
            # is only in its hosts file).
            hostnames = lib.take 2 dns.selfNames;
            rules = [
              (
                {
                  backendRefs = [
                    {
                      name = "technitium-http";
                      port = technitium.ports.http;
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
      docs.services.technitium.summary = "The lab's DNS: Technitium DNS Server, network-wide ad blocking, your routes as records, configured through its own API.";

      # Technitium DNS Server - network-wide ad blocking, through its API
      # (Plain HTTP: no HTTPS listener for its LAN names.)
      nixlab.gateway.exposures = lib.mkIf (on && vars.layers.ingress) (
        lib.mapAttrs (_: e: e // { https = false; }) technitiumRoute.gateway
      );
      applications.technitium = lib.mkIf on {
        inherit namespace;
        syncWave = 2;
        yamls = map builtins.toJSON (
          [
            workClaim
            deployment
            (dnsService "UDP")
            (dnsService "TCP")
          ]
          ++ lib.optionals vars.layers.ingress (
            [ httpService ] ++ lib.optional login.enable loginMiddleware ++ technitiumRoute.objects
          )
        );
      };
    };
}
