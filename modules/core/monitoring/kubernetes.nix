# Monitoring on Kubernetes: the monitoring namespace's charts
# (modules/k8s/platform/core/monitoring.nix). The light flavor (the
# prometheus chart) loads nixlab's rules and the essentials
# (rules-essential.nix); the full flavor (kube-prometheus-stack) has the
# chart's standard rules instead, but nixlab's KubeJobFailed. Alertmanager
# reads its notification secrets from the Secret, mounted; node-exporter is
# a DaemonSet that sees the host's root at /host/root.
{ lib }:

let
  gitops = import ../../k8s/backends/gitops { inherit lib; };
  essential = import ./rules-essential.nix;
in
{
  name = "Prometheus on Kubernetes";
  runtime = "kubernetes";

  enable = derived: derived.monitoring.enable && derived.kube;

  secretFile = key: "/etc/alertmanager/secrets/alertmanager-notifications/${key}";
  hostRoot = "/host/root";

  # The GitOps alerts of the controller in use (Argo CD's or Flux's) only.
  keepRule =
    derived:
    let
      engine = gitops.selected derived;
      others = lib.filter (e: engine == null || e.alertPrefix != engine.alertPrefix) (
        lib.attrValues gitops.engines
      );
    in
    r: !(lib.any (e: lib.hasPrefix e.alertPrefix r.alert) others);

  ownGroups =
    { derived, scrapeJobs }:
    let
      inherit (essential { inherit scrapeJobs; }) groups;
    in
    if derived.monitoring.flavor == "light" then
      groups
    else
      [
        {
          # Replaces the chart's (defaultRules.disabled): it forgets a
          # scheduled job's failed run once a later run succeeded.
          name = "nixlab.jobs";
          rules = lib.filter (r: (r.alert or "") == "KubeJobFailed") (lib.concatMap (g: g.rules) groups);
        }
      ];
}
