# promtool unit tests for the alerts on what gives up or runs too long
# (modules/core/monitoring/rules.nix: ArgoAppSyncFailed,
# ArgoAppSyncRunningTooLong, NixlabImageSwitchFailing), run by
# tests/unit/sync-timeouts.nix.
let
  series = s: builtins.attrValues (builtins.mapAttrs (series: values: { inherit series values; }) s);
  alert = exp_labels: exp_annotations: { inherit exp_labels exp_annotations; };
  why =
    name: "kubectl -n argocd get application ${name} -o jsonpath='{.status.operationState.message}'";
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1m";
  tests = [
    {
      # Argo CD (kube-state-metrics): web's sync failed for good, db's
      # errored, cache's runs 40 minutes, quick's 10, ok's succeeded.
      interval = "1m";
      input_series = series {
        "nixlab_argocd_app_operation{name=\"web\",phase=\"Failed\"}" = "1x40";
        "nixlab_argocd_app_operation{name=\"db\",phase=\"Error\"}" = "1x40";
        "nixlab_argocd_app_operation{name=\"cache\",phase=\"Running\"}" = "1x40";
        "nixlab_argocd_app_operation{name=\"quick\",phase=\"Running\"}" = "1x10 _x30";
        "nixlab_argocd_app_operation{name=\"ok\",phase=\"Succeeded\"}" = "1x40";
      };
      alert_rule_test = [
        {
          eval_time = "10m";
          alertname = "ArgoAppSyncFailed";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                name = "web";
                phase = "Failed";
              }
              {
                summary = "Argo CD gave up syncing app web (Failed)";
                description = "Its last sync failed after its retries, or ran too long and was stopped. Why: ${why "web"}. Fix it and push (a new commit syncs again), or sync it by hand (docs/troubleshooting.md).";
              }
            )
            (alert
              {
                severity = "warning";
                name = "db";
                phase = "Error";
              }
              {
                summary = "Argo CD gave up syncing app db (Error)";
                description = "Its last sync failed after its retries, or ran too long and was stopped. Why: ${why "db"}. Fix it and push (a new commit syncs again), or sync it by hand (docs/troubleshooting.md).";
              }
            )
          ];
        }
        {
          eval_time = "25m";
          alertname = "ArgoAppSyncRunningTooLong";
          exp_alerts = [ ];
        }
        {
          eval_time = "35m";
          alertname = "ArgoAppSyncRunningTooLong";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                name = "cache";
                phase = "Running";
              }
              {
                summary = "Argo CD has been syncing app cache for 30 minutes";
                description = "Later commits wait for it. Argo CD stops it after 2 hours (then ArgoAppSyncFailed). What it waits for: ${why "cache"} (docs/troubleshooting.md).";
              }
            )
          ];
        }
      ];
    }
    {
      # The image switch: w1 failed 3 times for one image, w2 twice, w3
      # failed but then worked.
      interval = "1m";
      input_series = series {
        "nixlab_image_upgrade_failures{instance=\"w1\",image=\"docker.io/nixlab-catalog/forgejo:abc\"}" =
          "3x10";
        "nixlab_image_upgrade_failures{instance=\"w2\",image=\"docker.io/nixlab-catalog/forgejo:abc\"}" =
          "2x10";
        "nixlab_image_upgrade_failures{instance=\"w3\"}" = "0x10";
      };
      alert_rule_test = [
        {
          eval_time = "5m";
          alertname = "NixlabImageSwitchFailing";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                instance = "w1";
                image = "docker.io/nixlab-catalog/forgejo:abc";
              }
              {
                summary = "w1 failed 3 times in a row to switch for the catalog image docker.io/nixlab-catalog/forgejo:abc";
                description = "A pod on it waits for that image, which the node builds when it switches to main, and its switch fails (journalctl -u nixos-upgrade -u nixlab-image-upgrade). It tries again every hour; fix main (or the node) and it picks it up, or run nix run .#upgrade.";
              }
            )
          ];
        }
      ];
    }
  ];
}
