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
  isolate,
}:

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
  allowFrom ? [ ], # as nixlab.webApp's
  calls ? [ ], # as nixlab.webApp's
  isolation ? true, # as nixlab.webApp's
}:
let
  routing = common.routeFor {
    inherit
      name
      namespace
      host
      exposure
      vpnGroups
      ;
    backend = {
      name = service;
      inherit port;
    };
  };
in
{
  applications.${name} = {
    inherit namespace syncWave;
    helm.releases.${name} = { inherit chart values; };
    yamls = map builtins.toJSON (
      routing.objects
      ++ isolate.policies {
        inherit
          name
          namespace
          routing
          isolation
          allowFrom
          ;
      }
      ++ extraResources
    );
  };
  nixlab.gateway = routing.gateway;
  nixlab.isolation = isolate.entry {
    inherit
      name
      namespace
      isolation
      allowFrom
      calls
      ;
  };
  nixlab.routes = routing.routes;
  nixlab.backupVolumes = map (claim: { inherit namespace claim; }) backupClaims;
}
