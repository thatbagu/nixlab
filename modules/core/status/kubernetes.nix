# The status page on Kubernetes: Gatus as a webApp in the status namespace
# (modules/k8s/apps/status-page.nix). It monitors every app's route
# (nixlab.routes: webApp, chartApp, native apps register theirs) at the
# route's backend Service, from inside the cluster: so native apps too
# (their Service's endpoint is their node), and no dependence on the
# cluster resolving your domain.
{ lib }:

{
  name = "Gatus on Kubernetes (apps at their Services)";

  enable = { derived, ... }: derived.features.statusPage;

  # By host, grouped by namespace; the page's own route left out.
  monitored =
    { nixidy, ... }:
    map
      (r: {
        inherit (r) app host;
        group = r.namespace;
        target = "${r.service}.${r.namespace}.svc:${toString r.port}";
      })
      (
        lib.sort (a: b: a.host < b.host) (
          lib.mapAttrsToList (app: r: r // { inherit app; }) (removeAttrs nixidy.nixlab.routes [ "status" ])
        )
      );

  web.port = 8080;
  header = "Status";
}
