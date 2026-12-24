# The gateway on Kubernetes: Traefik or Cilium's gateway
# (ingress.implementation), through the Gateway API
# (modules/k8s/platform/core/gateway.nix): one Gateway with an HTTPS
# listener and a cert-manager certificate per host, an HTTPRoute per app
# (lib/apps/common.nix exposeRoute), lan routes behind an ipAllowList
# middleware (Traefik) or on the lan Gateway (Cilium), the edge proxy
# (HAProxy, edge.nix) in front with edge.enable. vpn routes have no gateway
# route: the VPN pod's Caddy serves them (core/vpn/).
{ lib }:

{
  name = "Traefik or Cilium's gateway on Kubernetes (HTTPRoutes)";

  enable = derived: derived.layers.ingress;

  # Every route the gateway knows of (nixlab.gateway.exposures: each
  # exposeRoute's entry, by <namespace>/<name>), one per host, in that order;
  # exposure = "none" has none. nixlab's own pages (Pi-hole's, Grafana's)
  # have no setting. The upstream is the route's (first) backend Service.
  routes =
    {
      nixidy,
      net ? null,
      ...
    }:
    lib.concatLists (
      lib.mapAttrsToList (
        key: e:
        map (host: {
          inherit host;
          app = lib.last (lib.splitString "/" key);
          inherit (e)
            exposure
            vpnGroups
            responseHeaders
            auth
            setting
            ;
          platform = e.platform || e.setting == null;
          upstream = {
            app = e.backend.name;
            inherit (e.backend) port;
          };
          target = net.serviceUrl {
            inherit (e.backend) name namespace port;
          };
        }) e.hosts
      ) (lib.filterAttrs (_: e: e.exposure != "none") nixidy.nixlab.gateway.exposures)
    );

  # The shared ranges, with the pod network between them: VPN users reach
  # the gateway masqueraded to the WireGuard pod's address, and in-cluster
  # callers come from it too.
  lanSources =
    derived:
    { lan, vpn }:
    [
      lan
      derived.gateway.podCidr
      vpn
    ];

  # Certificates from cert-manager (certManager.enable); without it, plain
  # HTTP.
  tls = derived: derived.layers.certManager;

  # The edge proxy (HAProxy, modules/k8s/platform/core/edge.nix).
  edge = derived: derived.edge.enable;

  # A route's rules (rules.nix): its HTTPRoute's (exposeRoute's entry),
  # each backend at its Service; none for one plain rule.
  rules =
    {
      nixidy,
      net ? null,
      ...
    }:
    r:
    let
      gatewayRules = import ./rules.nix { inherit lib; };
      exposures = lib.filterAttrs (_: e: e.exposure != "none") nixidy.nixlab.gateway.exposures;
      key = lib.findFirst (k: lib.elem r.host exposures.${k}.hosts) null (lib.attrNames exposures);
      e = exposures.${key};
      n = gatewayRules.normalize {
        namespace = lib.head (lib.splitString "/" key);
        inherit (e) rules;
      };
    in
    if key == null || e.rules == [ ] || gatewayRules.plain n.rules then
      null
    else
      map (
        rule:
        rule
        // {
          backends = map (
            b:
            b
            // {
              target = net.serviceUrl {
                name = b.app;
                inherit (b) namespace port;
              };
            }
          ) rule.backends;
        }
      ) n.rules;
}
