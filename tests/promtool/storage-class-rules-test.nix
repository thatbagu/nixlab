# promtool unit tests for VolumeStorageClassChanged (nixlab.storage,
# modules/core/monitoring/rules.nix), run by tests/unit/storage-class.nix:
# a volume the render moved to another storage class, reported by two
# masters (one alert), backed up or not (what to do differs).
let
  series = s: builtins.attrValues (builtins.mapAttrs (series: values: { inherit series values; }) s);
  alert = exp_labels: exp_annotations: { inherit exp_labels exp_annotations; };
  why = "Kubernetes can't change a volume's storage class (longhorn.enable changed?), so the GitOps controller retries forever.";
  docs = ''See docs/backups.md, "Changing a volume's storage class".'';
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "5m";
  tests = [
    {
      interval = "5m";
      input_series = series {
        "nixlab_volume_storage_class_changed{instance=\"m1\",pvc_namespace=\"myapp\",pvc=\"myapp-data\",have=\"local-path\",want=\"longhorn\",backed_up=\"true\"}" =
          "1x12";
        "nixlab_volume_storage_class_changed{instance=\"m2\",pvc_namespace=\"myapp\",pvc=\"myapp-data\",have=\"local-path\",want=\"longhorn\",backed_up=\"true\"}" =
          "1x12";
        "nixlab_volume_storage_class_changed{instance=\"m1\",pvc_namespace=\"myapp\",pvc=\"myapp-db-dumps\",have=\"local-path\",want=\"longhorn\",backed_up=\"false\"}" =
          "1x12";
      };
      alert_rule_test = [
        {
          # Not yet: for 15 minutes.
          eval_time = "10m";
          alertname = "VolumeStorageClassChanged";
          exp_alerts = [ ];
        }
        {
          eval_time = "20m";
          alertname = "VolumeStorageClassChanged";
          exp_alerts = [
            (alert
              {
                severity = "warning";
                pvc_namespace = "myapp";
                pvc = "myapp-data";
                have = "local-path";
                want = "longhorn";
                backed_up = "true";
              }
              {
                summary = "Volume myapp/myapp-data is on local-path, the render says longhorn: its app can't sync";
                description = "${why} Move it, on a master: sudo nixlab restore myapp/myapp-data --storage-class longhorn (it backs it up with its apps stopped, recreates it on longhorn and restores it). ${docs}";
              }
            )
            (alert
              {
                severity = "warning";
                pvc_namespace = "myapp";
                pvc = "myapp-db-dumps";
                have = "local-path";
                want = "longhorn";
                backed_up = "false";
              }
              {
                summary = "Volume myapp/myapp-db-dumps is on local-path, the render says longhorn: its app can't sync";
                description = "${why} It has no per-app backups to move it with: turn them on for it (backups.apps), wait for its first backup, then on a master: sudo nixlab restore myapp/myapp-db-dumps --storage-class longhorn. If its data doesn't matter, delete it instead, to be created anew. ${docs}";
              }
            )
          ];
        }
      ];
    }
  ];
}
