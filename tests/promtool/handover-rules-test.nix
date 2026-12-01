# promtool unit tests for the runtime switch's alerts (nixlab.handover in
# modules/k8s/platform/core/monitoring-rules.nix), run by
# tests/unit/handover.nix.
let
  docs = "docs: Switching an app between Kubernetes and native";
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1m";
  tests = [
    {
      interval = "1m";
      input_series = [
        # Natively: one takeover waiting 40 minutes, one briefly.
        {
          series = ''nixlab_handover_waiting{instance="n",app="slow",side="native",role="takeover"}'';
          values = "1x40";
        }
        {
          series = ''nixlab_handover_waiting{instance="n",app="quick",side="native",role="takeover"}'';
          values = "1x5 0x35";
        }
        {
          series = ''nixlab_handover_timeout{instance="n",app="gave-up",side="native",role="takeover"}'';
          values = "1x40";
        }
        {
          series = ''nixlab_handover_conflict{instance="n",app="both",side="native",role="takeover"}'';
          values = "1x40";
        }
        # On Kubernetes: a takeover waiting, a crash-looping one, a failed
        # retire Job.
        {
          series = ''kube_pod_init_container_status_running{namespace="w",pod="w-1",container="nixlab-handover"}'';
          values = "1x40";
        }
        {
          series = ''kube_pod_init_container_status_waiting_reason{namespace="c",pod="c-1",container="nixlab-handover",reason="CrashLoopBackOff"}'';
          values = "1x40";
        }
        {
          series = ''kube_job_status_failed{namespace="r",job_name="r-handover-0123abcd"}'';
          values = "1x40";
        }
        {
          series = ''kube_job_status_failed{namespace="o",job_name="other-job"}'';
          values = "1x40";
        }
      ];
      alert_rule_test = [
        {
          eval_time = "10m";
          alertname = "NixlabHandoverConflict";
          exp_alerts = [
            {
              exp_labels = {
                severity = "critical";
                instance = "n";
                app = "both";
                side = "native";
                role = "takeover";
              };
              exp_annotations = {
                summary = "both doesn't start on n: data handed over from Kubernetes, but it has data of its own";
                description = "Nothing was overwritten. Keep this side's data: delete the other side's (or set apps.<name>.fresh); keep the other side's: empty its state here. ${docs}.";
              };
            }
            {
              exp_labels = {
                severity = "critical";
                namespace = "c";
                pod = "c-1";
                container = "nixlab-handover";
                reason = "CrashLoopBackOff";
              };
              exp_annotations = {
                summary = "c/c-1 doesn't start: its takeover fails (a conflict, or the restore)";
                description = "kubectl -n c logs c-1 -c nixlab-handover says which. Nothing was overwritten. ${docs}.";
              };
            }
          ];
        }
        {
          eval_time = "30m";
          alertname = "NixlabHandoverStuck";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                instance = "n";
                app = "slow";
                side = "native";
                role = "takeover";
              };
              exp_annotations = {
                summary = "slow on n has waited 25 minutes for its data from Kubernetes";
                description = "Its takeover (systemctl status nixlab-handover-slow) waits for the retire Job in its namespace to hand its data over; after 30 minutes the app starts empty. ${docs}.";
              };
            }
            {
              exp_labels = {
                severity = "critical";
                instance = "n";
                app = "gave-up";
                side = "native";
                role = "takeover";
              };
              exp_annotations = {
                summary = "gave-up on n started EMPTY: its data never came from Kubernetes";
                description = "Its data is still on the other side and in its backups. Stop the app, empty its state, fix the retire Job, and restart nixlab-handover-gave-up. ${docs}.";
              };
            }
            {
              exp_labels = {
                severity = "warning";
                namespace = "w";
                pod = "w-1";
                container = "nixlab-handover";
              };
              exp_annotations = {
                summary = "w/w-1 has waited 25 minutes for its data from its native node";
                description = "Its takeover waits for the node's retire step (systemctl status nixlab-handover-retire-<app> on the app's node); after 30 minutes it starts empty (kubectl logs -c nixlab-handover says so). ${docs}.";
              };
            }
            {
              exp_labels = {
                severity = "warning";
                namespace = "r";
                job_name = "r-handover-0123abcd";
              };
              exp_annotations = {
                summary = "The retire Job r/r-handover-0123abcd failed: the app's data isn't handed over to its node";
                description = "kubectl -n r logs job/r-handover-0123abcd. ${docs}.";
              };
            }
          ];
        }
      ];
    }
  ];
}
