# promtool unit tests for the runtime switch's alerts (nixlab.handover in
# modules/k8s/platform/core/monitoring-rules.nix), run by
# tests/unit/handover.nix.
let
  docs = "docs: Switching an app between Kubernetes and native";
  # input_series from { "<series>" = "<values>"; }.
  series = s: builtins.attrValues (builtins.mapAttrs (series: values: { inherit series values; }) s);
  # One alert: its labels and annotations.
  alert = exp_labels: exp_annotations: { inherit exp_labels exp_annotations; };
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1m";
  tests = [
    {
      # Natively: one takeover waiting 40 minutes, one briefly, one that
      # gave up, one conflict. On Kubernetes: a takeover waiting, a
      # crash-looping one, a failed retire Job (not another Job).
      interval = "1m";
      input_series = series {
        "nixlab_handover_waiting{instance=\"n\",app=\"slow\",side=\"native\",role=\"takeover\"}" = "1x40";
        "nixlab_handover_waiting{instance=\"n\",app=\"quick\",side=\"native\",role=\"takeover\"}" =
          "1x5 0x35";
        "nixlab_handover_timeout{instance=\"n\",app=\"gave-up\",side=\"native\",role=\"takeover\"}" =
          "1x40";
        "nixlab_handover_conflict{instance=\"n\",app=\"both\",side=\"native\",role=\"takeover\"}" = "1x40";
        "kube_pod_init_container_status_running{namespace=\"w\",pod=\"w-1\",container=\"nixlab-handover\"}" =
          "1x40";
        "kube_pod_init_container_status_waiting_reason{namespace=\"c\",pod=\"c-1\",container=\"nixlab-handover\",reason=\"CrashLoopBackOff\"}" =
          "1x40";
        "kube_job_status_failed{namespace=\"r\",job_name=\"r-handover-0123abcd\"}" = "1x40";
        "kube_job_status_failed{namespace=\"o\",job_name=\"other-job\"}" = "1x40";
      };
      alert_rule_test = [
        {
          eval_time = "10m";
          alertname = "NixlabHandoverConflict";
          exp_alerts = [
            (alert
              {
                severity = "critical";
                instance = "n";
                app = "both";
                side = "native";
                role = "takeover";
              }
              {
                summary = "both doesn't start on n: data handed over from Kubernetes, but it has data of its own";
                description = "Nothing was overwritten. Keep this side's data: delete the other side's (or set apps.<name>.fresh); keep the other side's: empty its state here. ${docs}.";
              }
            )
            (alert
              {
                severity = "critical";
                namespace = "c";
                pod = "c-1";
                container = "nixlab-handover";
                reason = "CrashLoopBackOff";
              }
              {
                summary = "c/c-1 doesn't start: its takeover fails (a conflict, or the restore)";
                description = "kubectl -n c logs c-1 -c nixlab-handover says which. Nothing was overwritten. ${docs}.";
              }
            )
          ];
        }
        {
          eval_time = "30m";
          alertname = "NixlabHandoverStuck";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                instance = "n";
                app = "slow";
                side = "native";
                role = "takeover";
              }
              {
                summary = "slow on n has waited 25 minutes for its data from Kubernetes";
                description = "Its takeover (systemctl status nixlab-handover-slow) waits for the retire Job in its namespace to hand its data over; after 30 minutes the app starts empty. ${docs}.";
              }
            )
            (alert
              {
                severity = "critical";
                instance = "n";
                app = "gave-up";
                side = "native";
                role = "takeover";
              }
              {
                summary = "gave-up on n started EMPTY: its data never came from Kubernetes";
                description = "Its data is still on the other side and in its backups. Stop the app, empty its state, fix the retire Job, and restart nixlab-handover-gave-up. ${docs}.";
              }
            )
            (alert
              {
                severity = "warning";
                namespace = "w";
                pod = "w-1";
                container = "nixlab-handover";
              }
              {
                summary = "w/w-1 has waited 25 minutes for its data from its native node";
                description = "Its takeover waits for the node's retire step (systemctl status nixlab-handover-retire-<app> on the app's node); after 30 minutes it starts empty (kubectl logs -c nixlab-handover says so). ${docs}.";
              }
            )
            (alert
              {
                severity = "warning";
                namespace = "r";
                job_name = "r-handover-0123abcd";
              }
              {
                summary = "The retire Job r/r-handover-0123abcd failed: the app's data isn't handed over to its node";
                description = "kubectl -n r logs job/r-handover-0123abcd. ${docs}.";
              }
            )
          ];
        }
      ];
    }
  ];
}
