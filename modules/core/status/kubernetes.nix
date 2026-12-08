# The status page on Kubernetes: Gatus as a webApp in the status namespace
# (modules/k8s/apps/status-page.nix). It monitors every app's route (the
# gateway's, nixlab.gateway.exposures: webApps, charts, native apps; not
# nixlab's own pages) at the route's backend Service, from inside the
# cluster: so native apps too
# (their Service's endpoint is their node), and no dependence on the
# cluster resolving your domain.
{ lib }:

{
  name = "Gatus on Kubernetes (apps at their Services)";

  enable = { derived, ... }: derived.features.statusPage;

  # By host, grouped by namespace; the page's own route and nixlab's own
  # pages (platform, or no setting: the web UIs, Pi-hole's, Grafana's) left out.
  monitored =
    { nixidy, ... }:
    let
      # <namespace>/<name>: its route's entry (lib/apps/common.nix exposeRoute).
      monitorsOf =
        key: e:
        let
          namespace = lib.head (lib.splitString "/" key);
          app = lib.last (lib.splitString "/" key);
        in
        lib.optionals (!e.platform && e.setting != null && app != "status") (
          map (host: {
            inherit host app;
            group = namespace;
            target = "${e.backend.name}.${namespace}.svc:${toString e.backend.port}";
          }) e.hosts
        );
    in
    lib.sort (a: b: a.host < b.host) (
      lib.concatLists (lib.mapAttrsToList monitorsOf nixidy.nixlab.gateway.exposures)
    );

  web.port = 8080;
  header = "Status";
}
