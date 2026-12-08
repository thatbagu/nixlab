# promtool unit tests for the runtime switch's alerts (nixlab.handover in
# modules/core/monitoring/rules.nix), run by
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
      # Natively: one takeover waiting 40 minutes (S3 unreadable), one
      # briefly, a retire step that keeps failing, a takeover that failed
      # once, one conflict. On Kubernetes: a takeover waiting, a
      # crash-looping one, a failed retire Job (not another Job).
      interval = "1m";
      input_series = series {
        "nixlab_handover_waiting{instance=\"n\",app=\"slow\",side=\"native\",role=\"takeover\",reason=\"marker-unreadable\"}" =
          "1x40";
        "nixlab_handover_waiting{instance=\"n\",app=\"quick\",side=\"native\",role=\"takeover\"}" =
          "1x5 0x35";
        "nixlab_handover_failed{instance=\"n\",app=\"broken\",side=\"native\",role=\"retire\"}" = "1x40";
        "nixlab_handover_failed{instance=\"n\",app=\"blip\",side=\"native\",role=\"takeover\"}" =
          "1x3 0x37";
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
                side = "kubernetes";
              }
              {
                summary = "c/c-1 doesn't start: its takeover fails (a conflict, or the restore)";
                description = "kubectl -n c logs c-1 -c nixlab-handover says which. Nothing was overwritten. ${docs}.";
              }
            )
          ];
        }
        {
          # Not yet at 25 minutes.
          eval_time = "25m";
          alertname = "NixlabHandoverWaiting";
          exp_alerts = [ ];
        }
        {
          eval_time = "35m";
          alertname = "NixlabHandoverWaiting";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                instance = "n";
                app = "slow";
                side = "native";
                role = "takeover";
                reason = "marker-unreadable";
              }
              {
                summary = "slow on n has waited 30 minutes for its data, and doesn't start (marker-unreadable)";
                description = "retire-pending: the other side hasn't handed it over (its retire Job: kubectl -n <namespace> get jobs -l nixlab.dev/handover=retire). marker-unreadable or backups-unreadable: S3 can't be read (reachable? the keys?). backups-without-marker: it has backups but nobody says where its data is: restore them (nixlab-restore), or start it empty with apps.slow.fresh = true. journalctl -u nixlab-handover-slow says more. ${docs}.";
              }
            )
            (alert
              {
                severity = "warning";
                namespace = "w";
                pod = "w-1";
                container = "nixlab-handover";
                side = "kubernetes";
              }
              {
                summary = "w/w-1 has waited 30 minutes for its data, and doesn't start";
                description = "Why: kubectl -n w logs w-1 -c nixlab-handover (its native node's retire step not done: systemctl status nixlab-handover-retire-<app> there; S3 unreadable; backups but no marker). ${docs}.";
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
                app = "broken";
                side = "native";
                role = "retire";
              }
              {
                summary = "The handover retire of broken on n keeps failing";
                description = "It's tried again, less and less often, but fails: journalctl -u nixlab-handover-broken (the takeover: the app doesn't start meanwhile) or -u nixlab-handover-retire-broken (the retire step). ${docs}.";
              }
            )
            (alert
              {
                severity = "warning";
                namespace = "r";
                job_name = "r-handover-0123abcd";
                side = "kubernetes";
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
