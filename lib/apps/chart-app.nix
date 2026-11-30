# Any Helm chart as an app, wired up like nixlab.webApp: a route at `host`
# to the chart's Service (the gateway serves it, with a certificate), and
# per-app backups of the volumes you name. The chart: pin it in charts/
# (docs/adding-charts.md) and pass charts.<repo>.<chart>.
#   { charts, nixlab, ... }: nixlab.chartApp {
#     name = "gitea"; chart = charts.gitea.gitea;
#     values = { ... }; host = "git.${nixlab.vars.domain}";
#     service = "gitea-http"; port = 3000; backupClaims = [ "data-gitea-0" ];
#   }
{
  lib,
  vars,
  common,
}:

let
  inherit (common) exposeRoute;
in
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
  vpnGroups ? null, # as nixlab.webApp's
}:
let
  routed = host != null && vars.layers.ingress;
  level = vars.exposure.of host exposure;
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
  nixlab.gateway.hosts = lib.optional (routed && vars.exposure.routed level) host;
  nixlab.gateway.exposures = lib.optionalAttrs registered exposed.gateway;
  nixlab.routes = lib.optionalAttrs registered {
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
}
