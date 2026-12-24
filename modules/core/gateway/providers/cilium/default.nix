# Cilium's own gateway (ingress.implementation = "cilium"): its
# GatewayClass and, with lan apps, a second Gateway at its own address
# (lanGatewayIp), served only to the LAN, the pod network and the VPN.
# A plain function (not a module: see the dispatcher's own header on why),
# merged into the dispatcher's config with Traefik's own (../traefik) by
# lib.mkMerge.
{
  lib,
  vars,
  gw,
  namespace,
  cilium,
  mkGateway,
  gateway,
  gatewayApiInstall,
  httpsRedirect,
  lanAssertions,
  shared,
  lanGateway,
  lanHosts,
  listed,
}:

let
  # Cilium's GatewayClass: its chart creates one only when it sees the
  # Gateway API's CRDs at install ("auto"), which a render can't, so without
  # this no class "cilium" existed and nothing served the Gateway.
  ciliumGatewayClass = {
    apiVersion = "gateway.networking.k8s.io/v1";
    kind = "GatewayClass";
    metadata.name = "cilium";
    spec.controllerName = "io.cilium/gateway-controller";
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
in
{
  # Cilium's gateway (ingress.implementation = "cilium"): the
  # Gateway and its routes, plus the Gateway API's install.
  applications.cilium-gateway = lib.mkIf (vars.layers.ingress && cilium) {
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
}
