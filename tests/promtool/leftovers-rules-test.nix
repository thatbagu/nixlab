# promtool unit tests for modules/core/monitoring/rules-leftovers.nix (what
# removed apps left behind: modules/nixos/cluster/leftovers.nix and the
# backup maintenance), run by tests/unit/leftovers.nix.
let
  doc = ''docs/troubleshooting.md, "After removing an app"'';
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1m";
  tests = [
    {
      # A volume orphaned at 0 (reported since then, every hour); one
      # orphaned at 20h; a failed final backup; backups of removed apps.
      interval = "1h";
      input_series = [
        {
          series = ''nixlab_orphaned_volume_since_seconds{instance="m",namespace="old",persistentvolumeclaim="data",app="gone",size="5Gi"}'';
          values = "0x30";
        }
        {
          series = ''nixlab_orphaned_volume_since_seconds{instance="m",namespace="new",persistentvolumeclaim="data",app="gone",size="1Gi"}'';
          values = "_x20 72000x10";
        }
        {
          series = ''nixlab_orphaned_volume_final_backup_failed{instance="m",namespace="old",persistentvolumeclaim="data"}'';
          values = "1x30";
        }
        {
          series = ''nixlab_removed_app_repository_seconds{instance="m",repository="old-data"}'';
          values = "0x30";
        }
        {
          series = ''nixlab_removed_app_longhorn_backup_seconds{instance="m",name="pvc-1-ab"}'';
          values = "0x30";
        }
      ];
      alert_rule_test = [
        {
          # Not within the first day.
          eval_time = "23h";
          alertname = "OrphanedVolume";
          exp_alerts = [ ];
        }
        {
          eval_time = "25h";
          alertname = "OrphanedVolume";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                instance = "m";
                namespace = "old";
                persistentvolumeclaim = "data";
                app = "gone";
                size = "5Gi";
              };
              exp_annotations = {
                summary = "The volume old/data (5Gi) is left from gone, which is gone";
                description = "Its data stays, taking space, until you delete it: kubectl -n old delete pvc data. To keep it: kubectl -n old annotate pvc data nixlab.dev/keep=true. With per-app backups, cleanup.volumes.delete deletes such volumes after a final backup (${doc}).";
              };
            }
          ];
        }
        {
          eval_time = "2h";
          alertname = "OrphanedVolumeFinalBackupFailed";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                instance = "m";
                namespace = "old";
                persistentvolumeclaim = "data";
              };
              exp_annotations = {
                summary = "The final backup of old/data, a removed app's volume, failed";
                description = "The volume stays until one succeeds (the master tries again every hour). On m: journalctl -u nixlab-leftovers; kubectl -n old get events (${doc}).";
              };
            }
          ];
        }
        {
          eval_time = "2h";
          alertname = "RemovedAppBackups";
          exp_alerts = [
            {
              exp_labels = {
                severity = "info";
                instance = "m";
                repository = "old-data";
              };
              exp_annotations = {
                summary = "The per-app backups old-data are of an app that's gone";
                description = "No app of your lab has its namespace, and its newest backup is old. Delete them if you don't need them (${doc}), or turn on cleanup.backups.delete.";
              };
            }
          ];
        }
        {
          eval_time = "2h";
          alertname = "RemovedAppLonghornBackups";
          exp_alerts = [
            {
              exp_labels = {
                severity = "info";
                instance = "m";
                name = "pvc-1-ab";
              };
              exp_annotations = {
                summary = "Longhorn's backups pvc-1-ab are of a volume that's gone";
                description = "Its volume no longer exists and its newest backup is old. Delete them if you don't need them: nixlab longhorn-prune-backups on a master (${doc}), or turn on cleanup.backups.delete.";
              };
            }
          ];
        }
      ];
    }
  ];
}
