# promtool unit tests for what isolation refuses with Cilium
# (nixlab.isolation in modules/core/monitoring/rules-isolation.nix), run by
# tests/unit/cilium-drops.nix.
let
  inherit (import ./lib.nix) series fires;
  description =
    node:
    "An app on ${node} keeps trying to reach something its isolation doesn't allow (or something keeps trying to reach it): usually an app calling another it doesn't name. nixlab status counts the refusals per node; who and where: kubectl -n kube-system exec <the cilium pod on ${node}> -- hubble observe --verdict DROPPED. If it should get through, name the app it calls in the caller's calls (apps.<name>.calls), or the caller in the callee's allowFrom; docs: Adding Apps, Isolation.";
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1m";
  tests = [
    {
      # n1: 12 a minute refused coming in, 6 going out (both spellings of
      # the reason). n2: one a minute. n3: other drops, many. n4: a burst
      # of 5 minutes.
      interval = "1m";
      input_series = series {
        "cilium_drop_count_total{node=\"n1\",direction=\"INGRESS\",reason=\"Policy denied\"}" = "0+12x40";
        "cilium_drop_count_total{node=\"n1\",direction=\"EGRESS\",reason=\"POLICY_DENIED\"}" = "0+6x40";
        "cilium_drop_count_total{node=\"n2\",direction=\"INGRESS\",reason=\"Policy denied\"}" = "0+1x40";
        "cilium_drop_count_total{node=\"n3\",direction=\"INGRESS\",reason=\"CT: Map insertion failed\"}" =
          "0+60x40";
        "cilium_drop_count_total{node=\"n4\",direction=\"INGRESS\",reason=\"Policy denied\"}" =
          "0+60x5 300x35";
      };
      alert_rule_test = [
        {
          # Not yet: 15 minutes.
          eval_time = "12m";
          alertname = "NetworkPolicyDrops";
          exp_alerts = [ ];
        }
        (fires "25m" "NetworkPolicyDrops"
          {
            severity = "warning";
            node = "n1";
          }
          {
            summary = "Isolation refuses 18 packets a minute on n1";
            description = description "n1";
          }
        )
      ];
    }
  ];
}
