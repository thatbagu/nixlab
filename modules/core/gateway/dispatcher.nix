# The gateway (vars.nix ingress.enable): Traefik (or Cilium's gateway,
# gateway.implementation), configured through the Kubernetes Gateway API.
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
#
# A module of nixlab's top-level evaluation (modules/top-level.nix): its
# nixidy module, nixlab.modules.nixidy.gateway (it used to be
# modules/k8s/platform/core/gateway.nix, picked up by nixidy.nix's
# platform/core/ folder scan).
{
  nixlab.modules.nixidy.gateway =
    {
      lib,
      config,
      charts,
      ...
    }:

    let
      # The lab, read from the top-level evaluation (this evaluation's own
      # nixlab.top option: modules/top-level.nix), not from module arguments
      # threaded in through extraSpecialArgs.
      inherit (config.nixlab.top) lab;
      userVars = lab.settings;
      vars = userVars._nixlab.derived;
      nixlab = lab.library;
      gw = vars.gateway;
      inherit (gw) namespace;
      # The gateway's shared values (core/gateway/), its Kubernetes side.
      shared = nixlab.core.gateway.for {
        derived = vars;
        nixidy = config;
        inherit (nixlab) net;
      };
      tls = shared.tls.enable;
      lanRoutes = lib.filter (r: r.exposure == "lan") shared.routes;
      # What serves the Gateway API (gateway.implementation): Traefik, or
      # Cilium's own gateway (Envoy in the Cilium agent, behind a LoadBalancer
      # Service Cilium makes for the Gateway).
      cilium = vars.gatewayImplementation == "cilium";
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
          lb' = nixlab.network.lbService {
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
        className = vars.gatewayImplementation;
        ip = vars.ipPools.gateway;
        inherit hosts passthroughHosts;
      };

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

      # The Gateway API's standard-channel install, for whichever gateway runs
      # (Traefik's chart stopped bundling its CRDs in 40.1): upstream's
      # standard-install.yaml for the release pinned in pins/default.nix
      # (releases.gateway-api), fetched by the hash pins/lock.json has for it
      # (a fixed-output fetch, pure-eval safe, so never committed; `nix run
      # .#fix` and the release's own update write the hash). Its CRDs, plus its
      # ValidatingAdmissionPolicy and binding, which refuse Gateway API CRDs
      # older than the release, or of the experimental channel over the
      # standard one. Parsed, not attached as a
      # raw file: the CRDs need the render's transforms (an earlier wave, never
      # pruned) and a file each, which the bootstraps read. The policy needs no
      # wave of its own: it reads only writes to CRDs, so it applies with the
      # rest after them; it's kept like the CRDs it guards (nixidy.nix
      # protect-stateful).
      gatewayApiInstall = nixlab.pins.gatewayApiCrds;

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

      # What serves the Gateway API (gateway.implementation): each provider is a
      # plain function (providers/<name>/), self-gated with the same condition
      # as before; combined by lib.mkMerge, not a second `imports` list, so a
      # list-typed option either provider added to couldn't be reordered by the
      # module system's own merge (the risk a straight `imports` split would
      # have: core-audit-2026-12-22, "Risks").
      config = lib.mkMerge [
        {
          docs.services.gateway.summary = "Routes, certificates and who can reach each app: Traefik, or Cilium's gateway.";
          nixlab.gateway.hosts = allHosts;
        }
        (import ./providers/cilium {
          inherit
            lib
            vars
            gw
            namespace
            cilium
            mkGateway
            gateway
            gatewayApiInstall
            httpsRedirect
            lanAssertions
            shared
            lanGateway
            lanHosts
            listed
            ;
        })
        (import ./providers/traefik {
          inherit
            lib
            config
            charts
            vars
            nixlab
            gw
            namespace
            cilium
            ports
            lanRoutes
            gateway
            gatewayApiInstall
            httpsRedirect
            lanAssertions
            shared
            ;
        })
      ];
    };
}
