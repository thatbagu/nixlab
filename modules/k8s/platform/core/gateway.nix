# The gateway (vars.nix ingress.enable): Traefik (or Cilium's gateway,
# ingress.implementation), configured through the Kubernetes Gateway API.
#
# One Gateway serves everything. Every lan or public route's hostname (its
# entry in nixlab.gateway.exposures, below) gets an HTTPS listener
# (nixlab.gateway.hosts), with a certificate cert-manager issues for that
# listener.
# Routes (HTTPRoute) attach to their host's listener. Port 80 redirects to
# HTTPS. Hosts in nixlab.gateway.passthroughHosts get a TLS listener instead,
# which hands the encrypted stream to a TLSRoute's backend (the Signal proxy).
#
# Traefik keeps serving plain Ingress objects too (ingress class "traefik"),
# for apps not moved to routes yet.
#
# Who can reach each route (exposure, lib/apps/common.nix exposeRoute): routes
# register their level in nixlab.gateway.exposures, which the gateway's
# shared logic reads (modules/core/gateway: the routes, who each lets in,
# TLS, the redirect, the public names). vpn ones don't reach the
# gateway at all (the VPN's Caddy serves them: platform/vpn/caddy.nix). With Traefik, a lan
# route goes through an ipAllowList middleware. Cilium's gateway has no
# per-route filter, so lan routes attach to a second Gateway (nixlab-lan) at
# its own address (lanGatewayIp), whose Service lets only the LAN, the pod
# network and the VPN in (loadBalancerSourceRanges, which Cilium enforces in
# its load balancer, on the client's own address, before Envoy).
{
  lib,
  config,
  charts,
  vars,
  userVars,
  nixlab,
  ...
}:

let
  traefikImage =
    let
      i = import ../../../../lib/images.nix { inherit lib; };
    in
    i.imageParts i.images.traefik;
  # The network stack (fixed LB address, k8s/backends/network/).
  lb = ((import ../../backends/network { inherit lib; }).selected vars).lbService {
    ip = vars.ipPools.nginxExternal;
    sharingKey = "gateway-svc";
  };
  gw = vars.gateway;
  inherit (gw) namespace;
  # The gateway's shared values (core/gateway/), its Kubernetes side.
  shared = (import ../../../core/gateway { inherit lib; }).for {
    derived = vars;
    nixidy = config;
  };
  tls = shared.tls.enable;
  lanRoutes = lib.filter (r: r.exposure == "lan") shared.routes;
  # What serves the Gateway API (ingress.implementation): Traefik, or
  # Cilium's own gateway (Envoy in the Cilium agent, behind a LoadBalancer
  # Service Cilium makes for the Gateway).
  cilium = vars.ingressImplementation == "cilium";
  # Cilium's gateway: the lan hosts' listeners (and certificates) are the
  # lan Gateway's, the rest the main one's.
  # (HTTPS hosts only: Pi-hole's LAN names stay on plain HTTP.)
  allHosts = lib.unique (
    lib.sort lib.lessThan (
      lib.concatMap (e: e.hosts) (
        lib.filter (e: e.https && vars.exposure.routed e.exposure) (
          lib.attrValues config.nixlab.gateway.exposures
        )
      )
    )
  );
  lanHosts = lib.optionals cilium (lib.intersectLists (map (r: r.host) lanRoutes) allHosts);
  lanGateway = cilium && lanRoutes != [ ];
  hosts = lib.subtractLists lanHosts allHosts;
  # k3s' servicelb masquerades clients to its own pod's address: on one
  # machine Traefik takes ports 80 and 443 on the node itself (host ports,
  # which keep the client's address) instead of a LoadBalancer Service.
  hostPorts = vars.gateway.serviceLb && vars.single && !vars.edge.enable;
  # Where lan routes' levels are set, for messages (the platform's own
  # pages, fixed at lan, have none).
  adjustable = lib.filter (r: r.setting != null) lanRoutes;
  lanSettings = lib.unique (map (r: r.setting) adjustable);
  listed = if lanSettings == [ ] then "nixlab's own pages" else lib.concatStringsSep ", " lanSettings;
  passthroughHosts = lib.unique (lib.sort lib.lessThan config.nixlab.gateway.passthroughHosts);

  # The listeners' ports: Traefik's entry points (container ports; its
  # Service maps 80/443 to them), or 80/443 for Cilium's gateway.
  ports =
    if cilium then
      {
        web = 80;
        websecure = 443;
      }
    else
      {
        web = 8000;
        websecure = 8443;
      };

  allRoutes.namespaces.from = "All";

  # A Gateway: `name`, its class, its address (Cilium), the HTTPS hosts it
  # serves, and the passthrough ones.
  mkGateway =
    {
      name,
      className,
      ip,
      hosts,
      passthroughHosts,
    }:
    let
      lb' = ((import ../../backends/network { inherit lib; }).selected vars).lbService {
        inherit ip;
        sharingKey = null;
      };
    in
    {
      apiVersion = "gateway.networking.k8s.io/v1";
      kind = "Gateway";
      metadata = {
        inherit name;
        inherit namespace;
        annotations = {
          # The Gateway API CRDs come with Traefik's chart, in this same app.
          "argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
        }
        // lib.optionalAttrs tls {
          # cert-manager issues each HTTPS listener's certificate.
          "cert-manager.io/cluster-issuer" = vars.tls.defaultIssuer;
        };
      };
      spec =
        lib.optionalAttrs cilium {
          # Cilium makes the Gateway's LoadBalancer Service itself: its LAN
          # address, the network stack's way.
          addresses = [
            {
              type = "IPAddress";
              value = ip;
            }
          ];
          infrastructure.annotations = lb'.annotations;
        }
        // {
          gatewayClassName = className;
          listeners = [
            {
              name = "http";
              port = ports.web;
              protocol = "HTTP";
              allowedRoutes = allRoutes;
            }
          ]
          ++ lib.optionals tls (
            map (host: {
              name = gw.listener host;
              hostname = host;
              port = ports.websecure;
              protocol = "HTTPS";
              tls = {
                mode = "Terminate";
                certificateRefs = [
                  {
                    group = "";
                    kind = "Secret";
                    name = gw.listener host;
                  }
                ];
              };
              allowedRoutes = allRoutes;
            }) hosts
          )
          ++ map (host: {
            name = gw.passthroughListener host;
            hostname = host;
            port = ports.websecure;
            protocol = "TLS";
            tls.mode = "Passthrough";
            allowedRoutes = allRoutes // {
              kinds = [
                {
                  group = "gateway.networking.k8s.io";
                  kind = "TLSRoute";
                }
              ];
            };
          }) passthroughHosts;
        };
    };

  gateway = mkGateway {
    inherit (gw) name;
    className = vars.ingressImplementation;
    ip = vars.ipPools.nginxExternal;
    inherit hosts passthroughHosts;
  };

  # Cilium's gateway: the lan apps' Gateway, of its own class, whose
  # configuration gives its Service the source ranges (Cilium 1.18+:
  # CiliumGatewayClassConfig; the class's parametersRef).
  lanGatewayObjects = [
    {
      apiVersion = "cilium.io/v2alpha1";
      kind = "CiliumGatewayClassConfig";
      metadata = {
        name = gw.lanName;
        inherit namespace;
        annotations."argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
      };
      spec = {
        description = "nixlab: lan apps, only from the LAN, the pod network and the VPN";
        service = {
          type = "LoadBalancer";
          loadBalancerSourceRanges = shared.lanSources;
          loadBalancerSourceRangesPolicy = "Allow";
        };
      };
    }
    {
      apiVersion = "gateway.networking.k8s.io/v1";
      kind = "GatewayClass";
      metadata.name = "cilium-lan";
      spec = {
        controllerName = "io.cilium/gateway-controller";
        parametersRef = {
          group = "cilium.io";
          kind = "CiliumGatewayClassConfig";
          name = gw.lanName;
          inherit namespace;
        };
      };
    }
    (mkGateway {
      name = gw.lanName;
      className = "cilium-lan";
      ip = vars.ipPools.lanGateway;
      hosts = lanHosts;
      passthroughHosts = [ ];
    })
  ];

  # Plain HTTP: redirect to HTTPS (routes for http-only hostnames, e.g.
  # Pi-hole's LAN names, are more specific and win).
  httpsRedirect = {
    apiVersion = "gateway.networking.k8s.io/v1";
    kind = "HTTPRoute";
    metadata = {
      name = "https-redirect";
      inherit namespace;
      annotations."argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
    };
    spec = {
      parentRefs = map (name: {
        group = "gateway.networking.k8s.io";
        kind = "Gateway";
        inherit name namespace;
        sectionName = "http";
      }) ([ gw.name ] ++ lib.optional lanGateway gw.lanName);
      rules = [
        {
          matches = [
            {
              path = {
                type = "PathPrefix";
                value = "/";
              };
            }
          ];
          # The port explicitly: the listener's is Traefik's internal 8000.
          filters = [
            {
              type = "RequestRedirect";
              requestRedirect = {
                scheme = "https";
                port = 443;
                statusCode = 301;
              };
            }
          ];
        }
      ];
    };
  };

  # Behind the edge proxy, Traefik's listeners trust the PROXY protocol (the
  # client's address) from the pod network: only HAProxy may connect to them,
  # or any pod could claim any address. Its own entry point (8080: probes,
  # ping) and metrics stay open. (Enforced by k3s' network policy controller
  # with flannel, by Cilium with Cilium.)
  edgeOnly = {
    apiVersion = "networking.k8s.io/v1";
    kind = "NetworkPolicy";
    metadata = {
      name = "traefik-from-edge-only";
      inherit namespace;
    };
    spec = {
      podSelector.matchLabels."app.kubernetes.io/name" = "traefik";
      policyTypes = [ "Ingress" ];
      ingress = [
        {
          from = [ { podSelector.matchLabels.app = "haproxy"; } ];
          ports = map (port: {
            protocol = "TCP";
            inherit port;
          }) (lib.attrValues ports);
        }
        {
          ports =
            map
              (port: {
                protocol = "TCP";
                inherit port;
              })
              [
                8080
                9100
              ];
        }
      ];
    };
  };

  # The Gateway API's standard-channel install, for whichever gateway runs
  # (Traefik's chart stopped bundling its CRDs in 40.1): upstream's
  # standard-install.yaml for the release pinned in pins/default.nix
  # (releases.gateway-api), committed verbatim as pins/gateway-api.yaml and
  # checked against pins/lock.json's hash (the `pins` check; `nix run .#fix`
  # writes both). Its CRDs, plus its ValidatingAdmissionPolicy and binding,
  # which refuse Gateway API CRDs older than the release, or of the
  # experimental channel over the standard one. Parsed, not attached as a
  # raw file: the CRDs need the render's transforms (an earlier wave, never
  # pruned) and a file each, which the bootstraps read. The policy needs no
  # wave of its own: it reads only writes to CRDs, so it applies with the
  # rest after them; it's kept like the CRDs it guards (nixidy.nix
  # protect-stateful).
  gatewayApiInstall = nixlab.pins.gatewayApiCrds;

  # Cilium's GatewayClass: its chart creates one only when it sees the
  # Gateway API's CRDs at install ("auto"), which a render can't, so without
  # this no class "cilium" existed and nothing served the Gateway.
  ciliumGatewayClass = {
    apiVersion = "gateway.networking.k8s.io/v1";
    kind = "GatewayClass";
    metadata.name = "cilium";
    spec.controllerName = "io.cilium/gateway-controller";
  };

  traefikValues = {
    # Pinned to a digest so the image can't change without a commit
    # (pins/default.nix).
    image = {
      inherit (traefikImage) registry repository tag;
    };
    deployment.replicas = 1;
    # No version checks or usage reports.
    global = {
      checkNewVersion = false;
      sendAnonymousUsage = false;
    };
    # Gateway API is the way in; nixlab defines the Gateway itself.
    providers.kubernetesGateway = {
      enabled = true;
      # Report nginxIp in the Gateway's status, so external-dns publishes an
      # address LAN clients reach (also behind the edge proxy).
      statusAddress = {
        ip = vars.ipPools.nginxExternal;
        service.enabled = false;
      };
    };
    gateway.enabled = false;
    gatewayClass = {
      enabled = true;
      name = "traefik";
    };
    # Plain Ingress objects keep working (class "traefik", the default).
    providers.kubernetesIngress = {
      enabled = true;
      ingressEndpoint.ip = vars.ipPools.nginxExternal;
      publishedService.enabled = false;
    };
    ingressClass = {
      enabled = true;
      isDefaultClass = true;
      name = "traefik";
    };
    # Only for nixlab's middlewares: the login's (apps with auth = true) and
    # the lan apps' allow-lists.
    providers.kubernetesCRD = {
      enabled = config.nixlab.auth.apps != { } || lanRoutes != [ ];
      allowCrossNamespace = false;
    };

    ports =
      lib.mapAttrs (
        name: port:
        {
          inherit port;
          exposedPort = if name == "web" then 80 else 443;
        }
        // lib.optionalAttrs hostPorts {
          hostPort = if name == "web" then 80 else 443;
        }
        // lib.optionalAttrs vars.edge.enable {
          # The edge proxy passes each client's real address; only it may.
          proxyProtocol.trustedIPs = [ gw.podCidr ];
        }
      ) ports
      // {
        # Not exposed: the dashboard/metrics entry point.
        traefik.expose.default = false;
      };

    service =
      if vars.edge.enable then
        {
          # Behind the edge proxy (edge.nix), which owns nginxIp.
          spec.type = "ClusterIP";
        }
      else if hostPorts then
        {
          # On the node's ports themselves (hostPorts above).
          spec.type = "ClusterIP";
        }
      else
        {
          spec = {
            type = "LoadBalancer";
            inherit (lb) loadBalancerIP;
            # Local keeps the client's source IP (no SNAT to a node IP).
            externalTrafficPolicy = "Local";
          };
          inherit (lb) annotations;
        };

    resources = {
      requests = {
        cpu = "100m";
        memory = "128Mi";
      };
      limits.memory = "512Mi";
    };
  }
  // lib.optionalAttrs hostPorts {
    # A new pod can't take the node's ports while the old one holds them:
    # replace it instead of starting the new one first.
    updateStrategy = {
      type = "RollingUpdate";
      rollingUpdate = {
        maxUnavailable = 1;
        maxSurge = 0;
      };
    };
  };

  # Where "lan" can't be told from the internet by address, refuse it.
  lanAssertions = [
    {
      assertion = lanRoutes == [ ] || !(vars.gateway.serviceLb && !vars.single);
      message = "nixlab: exposure = \"lan\" (${listed}) can't be enforced with k3s' own load balancer on several nodes (metallb.enable = false with flannel): it hides the clients' addresses from the gateway. Turn MetalLB on, or use network.stack = \"cilium\".";
    }
    {
      # (The platform's own lan pages, Pi-hole's and Grafana's, have their
      # own passwords; with the tunnel they're reached like public ones.)
      assertion = adjustable == [ ] || !userVars.tunnel.enable;
      message = "nixlab: exposure = \"lan\" (${listed}) can't be enforced with the tunnel (tunnel.enable): everything that comes through it reaches the gateway from the master's own address, so the internet looks like your LAN. Set those to \"public\" or \"none\", or turn the tunnel off.";
    }
  ];
in
{
  config.docs.services.gateway.summary =
    "Routes, certificates and who can reach each app: Traefik, or Cilium's gateway.";

  options.nixlab.gateway = {
    exposures = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            hosts = lib.mkOption { type = lib.types.listOf lib.types.str; };
            exposure = lib.mkOption { type = lib.types.str; };
            setting = lib.mkOption { type = lib.types.nullOr lib.types.str; };
            # Its (first) backend Service: { name; namespace; port; }.
            backend = lib.mkOption { type = lib.types.attrsOf lib.types.raw; };
            # Its HTTPRoute's rules, as the app wrote them (core/gateway
            # rules.nix reads them).
            rules = lib.mkOption {
              type = lib.types.listOf lib.types.raw;
              default = [ ];
            };
            # Its first rule's response headers, and whether it's behind
            # the login (auth = true).
            responseHeaders = lib.mkOption {
              type = lib.types.attrsOf lib.types.raw;
              default = { };
            };
            auth = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            # Whether its hosts get an HTTPS listener (Pi-hole's LAN names
            # don't).
            https = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
            # One of nixlab's own pages with a setting of its own (the web
            # UIs, the CA's page, their login: web-uis.nix, ca-page.nix);
            # one without (setting = null) is too.
            platform = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            # exposure = "vpn": who the VPN's Caddy lets in (null: every VPN
            # user).
            vpnGroups = lib.mkOption {
              type = lib.types.nullOr (lib.types.listOf lib.types.str);
              default = null;
            };
          };
        }
      );
      default = { };
      internal = true;
      description = "Every route's exposure (lib/apps/common.nix exposeRoute), by <namespace>/<name>: its hosts, its level and where that's set (null: fixed, a platform page), its backend Service, response headers and login; for \"vpn\", the VPN groups it lets in.";
    };
    hosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      internal = true;
      description = "Hostnames the gateway serves over HTTPS (each gets a listener and a certificate): the lan and public routes' (exposures).";
    };
    passthroughHosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Hostnames whose TLS the gateway passes through to a TLSRoute's backend.";
    };
  };

  config.nixlab.gateway.hosts = allHosts;

  # Cilium's gateway (ingress.implementation = "cilium"): the
  # Gateway and its routes, plus the Gateway API's install.
  config.applications.cilium-gateway = lib.mkIf (vars.layers.ingress && cilium) {
    inherit namespace;
    syncWave = 1;
    syncPolicy.syncOptions.serverSideApply = true;
    assertions = lanAssertions ++ [
      {
        # One machine has no address pool: no second address to serve
        # lan apps from, and Cilium's gateway has no per-route filter.
        assertion = !lanGateway || !vars.single;
        message = "nixlab: lan apps (${listed}) can't be served by Cilium's gateway on one machine (profile = \"single\"): it has no per-route allow-list, and one machine has no second address for a lan gateway. Use ingress.implementation = \"traefik\", or exposure = \"public\".";
      }
      {
        assertion = !lanGateway || vars.single || vars.ipPools.lanGateway != null;
        message = "nixlab: with Cilium's gateway, the lan apps (${listed}) are served from a second address, only to your LAN and the VPN: set lanGatewayIp (from the pool, not forwarded by your router).";
      }
    ];
    yamls = [
      gatewayApiInstall
    ]
    ++ map builtins.toJSON (
      [
        ciliumGatewayClass
        gateway
      ]
      ++ lib.optionals lanGateway lanGatewayObjects
      ++ lib.optional shared.redirect httpsRedirect
    );
  };

  config.applications.traefik = lib.mkIf (vars.layers.ingress && !cilium) {
    inherit namespace;
    syncWave = 1;
    # The Gateway API's CRDs are too big for client-side apply's annotation.
    syncPolicy.syncOptions.serverSideApply = true;
    assertions = lanAssertions;
    helm.releases.traefik = {
      chart = charts.traefik.traefik;
      values = traefikValues;
    };
    yamls = [
      gatewayApiInstall
    ]
    ++ map builtins.toJSON (
      [ gateway ] ++ lib.optional shared.redirect httpsRedirect ++ lib.optional vars.edge.enable edgeOnly
    );
  };
}
