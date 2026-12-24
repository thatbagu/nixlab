# The connections apps' isolation (networkPolicies) refuses, with Cilium as
# the pod network: its agents count every packet a policy drops
# (cilium_drop_count_total, network/stacks/cilium/cilium-app.nix turns their metrics on
# with monitoring). Loaded on Kubernetes with Cilium and isolation on
# (core/monitoring/default.nix). (With flannel there is no metric: the
# refusals are in the node's journal, modules/nixos/cluster/
# isolation-drops.nix.) Plain data: promtool tests it as is
# (tests/promtool/).
{
  groups = [
    {
      name = "nixlab.isolation";
      rules = [
        {
          # A few a minute, for 15 minutes: something keeps trying, not a
          # one-off. (The reason's spelling differs between Cilium
          # versions: both.)
          alert = "NetworkPolicyDrops";
          expr = ''
            sum by (node) (rate(cilium_drop_count_total{reason=~"Policy denied|POLICY_DENIED"}[5m])) * 60 > 3
          '';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Isolation refuses {{ $value | humanize }} packets a minute on {{ $labels.node }}";
            description = "An app on {{ $labels.node }} keeps trying to reach something its isolation doesn't allow (or something keeps trying to reach it): usually an app calling another it doesn't name. nixlab status counts the refusals per node; who and where: kubectl -n kube-system exec <the cilium pod on {{ $labels.node }}> -- hubble observe --verdict DROPPED. If it should get through, name the app it calls in the caller's calls (apps.<name>.calls), or the caller in the callee's allowFrom; docs: Adding Apps, Isolation.";
            when = "Cilium drops packets isolation refuses, at over 3 a minute on a node, for 15 minutes.";
          };
        }
      ];
    }
  ];
}
