# promtool unit tests for the gated Longhorn sync's alerts
# (LonghornUpdateHeld, LonghornUpdateFailed in nixlab.storage,
# modules/core/monitoring/rules.nix), run by tests/unit/longhorn-update.nix.
let
  # input_series from { "<series>" = "<values>"; }.
  series = s: builtins.attrValues (builtins.mapAttrs (series: values: { inherit series values; }) s);
  # One alert: its labels and annotations.
  alert = exp_labels: exp_annotations: { inherit exp_labels exp_annotations; };
  after = "It applies by itself once that's resolved (journalctl -u nixlab-longhorn-update).";
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1h";
  tests = [
    {
      # Two masters' worth of states (instances a-d): held since the start
      # (minor-skip), held since 20 hours in (degraded volumes), held since
      # the start for an unknown reason, and a failed sync. Time 0 is the
      # Unix epoch: "since" 0 is the start, 72000 is 20 hours in.
      interval = "1h";
      input_series = series {
        "nixlab_longhorn_update{instance=\"a\",state=\"held\",reason=\"minor-skip\"}" = "1x50";
        "nixlab_longhorn_update_since_timestamp_seconds{instance=\"a\"}" = "0x50";
        "nixlab_longhorn_update{instance=\"b\",state=\"held\",reason=\"volumes-degraded\"}" = "1x50";
        "nixlab_longhorn_update_since_timestamp_seconds{instance=\"b\"}" = "72000x50";
        "nixlab_longhorn_update{instance=\"c\",state=\"held\",reason=\"not-installed\"}" = "1x50";
        "nixlab_longhorn_update_since_timestamp_seconds{instance=\"c\"}" = "0x50";
        "nixlab_longhorn_update{instance=\"d\",state=\"failed\",reason=\"sync-failed\"}" = "1x50";
        "nixlab_longhorn_update_since_timestamp_seconds{instance=\"d\"}" = "0x50";
      };
      alert_rule_test = [
        {
          # 20 hours in: nothing has been held for a day yet.
          eval_time = "20h";
          alertname = "LonghornUpdateHeld";
          exp_alerts = [ ];
        }
        {
          # 26 hours in: a and c (held 26 hours), not b (6 hours).
          eval_time = "26h";
          alertname = "LonghornUpdateHeld";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                instance = "a";
                state = "held";
                reason = "minor-skip";
              }
              {
                summary = "A Longhorn update has waited for a day on a (minor-skip)";
                description = "The render is more than one minor version ahead of the running Longhorn, which upgrades one minor version at a time: bump the Longhorn chart one minor version at a time (pins/charts/longhorn, or hold it in your chartsDir). ${after}";
              }
            )
            (alert
              {
                severity = "warning";
                instance = "c";
                state = "held";
                reason = "not-installed";
              }
              {
                summary = "A Longhorn update has waited for a day on c (not-installed)";
                description = "cat /var/lib/nixlab-longhorn-update/status on the master says why. ${after}";
              }
            )
          ];
        }
        {
          # 45 hours in: b too (held 25 hours).
          eval_time = "45h";
          alertname = "LonghornUpdateHeld";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                instance = "a";
                state = "held";
                reason = "minor-skip";
              }
              {
                summary = "A Longhorn update has waited for a day on a (minor-skip)";
                description = "The render is more than one minor version ahead of the running Longhorn, which upgrades one minor version at a time: bump the Longhorn chart one minor version at a time (pins/charts/longhorn, or hold it in your chartsDir). ${after}";
              }
            )
            (alert
              {
                severity = "warning";
                instance = "b";
                state = "held";
                reason = "volumes-degraded";
              }
              {
                summary = "A Longhorn update has waited for a day on b (volumes-degraded)";
                description = "Not every volume is healthy: Longhorn updates wait for them (LonghornVolumeDegraded, the Longhorn UI). ${after}";
              }
            )
            (alert
              {
                severity = "warning";
                instance = "c";
                state = "held";
                reason = "not-installed";
              }
              {
                summary = "A Longhorn update has waited for a day on c (not-installed)";
                description = "cat /var/lib/nixlab-longhorn-update/status on the master says why. ${after}";
              }
            )
          ];
        }
        {
          eval_time = "1h";
          alertname = "LonghornUpdateFailed";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                instance = "d";
                state = "failed";
                reason = "sync-failed";
              }
              {
                summary = "Applying a Longhorn update failed on d (sync-failed)";
                description = "It isn't tried again for the same render. Look at the Longhorn app (kubectl -n argocd get application longhorn, or flux get kustomization longhorn) and journalctl -u nixlab-longhorn-update; once fixed, sync it by hand, or push a new render.";
              }
            )
          ];
        }
      ];
    }
  ];
}
