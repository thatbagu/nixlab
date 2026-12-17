# Longhorn's scheduled backups and the off-site copy, per-app backups
# (VolSync), and the primary master's nightly backup maintenance and
# etcd snapshots off-site (modules/nixos/cluster/backup-safety.nix).
# Plain data, a group of nixlab's rules like rules-leftovers.nix's
# (rules.nix puts them together); promtool tests it
# (tests/promtool/monitoring-rules-test.nix, backup-safety-rules-test.nix).
{
  groups = [
    {
      name = "nixlab.backups";
      rules = [
        {
          # Longhorn's recurring backup job and the off-site copy run as
          # CronJobs (only those that exist match).
          alert = "BackupNotRecent";
          expr = ''
            time() - kube_cronjob_status_last_successful_time{cronjob=~"backup-daily|backup-offsite-copy"}
              > 26 * 3600
          '';
          for = "30m";
          labels.severity = "critical";
          annotations = {
            summary = "{{ $labels.cronjob }} hasn't succeeded for {{ $value | humanizeDuration }}";
            description = "The last successful run of {{ $labels.namespace }}/{{ $labels.cronjob }} is more than 26 hours old. Check: kubectl -n {{ $labels.namespace }} get jobs";
            when = "The Longhorn backup job (backup-daily) or the off-site copy (backup-offsite-copy) last succeeded over 26 hours ago, for 30 minutes.";
          };
        }
        {
          # A scheduled backup job that never succeeded at all.
          alert = "BackupNeverSucceeded";
          expr = ''
            (time() - kube_cronjob_created{cronjob=~"backup-daily|backup-offsite-copy"}) > 26 * 3600
              unless on (namespace, cronjob) kube_cronjob_status_last_successful_time
          '';
          for = "30m";
          labels.severity = "critical";
          annotations = {
            summary = "{{ $labels.cronjob }} has existed for over a day without a successful run";
            description = "None of its runs worked yet, so there's no backup of that kind at all. Its runs say why: kubectl get jobs -A | grep backup-, then kubectl -n <namespace> logs job/<job>. Often the backup target or its keys (docs/backups.md, \"Setting it up\").";
            when = "One of those CronJobs has existed for over 26 hours without a successful run, for 30 minutes.";
          };
        }
        {
          alert = "LonghornBackupFailed";
          expr = "longhorn_backup_state == 4";
          labels.severity = "warning";
          annotations = {
            summary = "Longhorn backup {{ $labels.backup }} of volume {{ $labels.volume }} is in state Error";
            description = "That backup didn't complete; the volume's other backups are unaffected and its next scheduled one tries again. Why: the backup's error in the Longhorn UI (often the backup target unreachable or full).";
            when = "A Longhorn backup is in state Error.";
          };
        }
        {
          # Per-app backups (VolSync): a volume whose last scheduled backup
          # failed or didn't finish before the next one was due.
          alert = "AppBackupOutOfSync";
          expr = ''volsync_volume_out_of_sync{role="source"} == 1'';
          for = "1h";
          labels.severity = "critical";
          annotations = {
            summary = "The per-app backup of {{ $labels.obj_namespace }}/{{ $labels.obj_name }} is out of date";
            description = "Its last scheduled backup failed or didn't finish in time. Check: kubectl -n {{ $labels.obj_namespace }} describe replicationsource {{ $labels.obj_name }}";
            when = "A per-app backup (a VolSync ReplicationSource) is out of sync, for an hour.";
          };
        }
        # The master's backup maintenance (modules/nixos/cluster/backup-safety.nix):
        # textfile metrics, written once a night.
        {
          alert = "BackupRepositoryCheckFailed";
          expr = "nixlab_backup_repository_check_success == 0";
          labels.severity = "critical";
          annotations = {
            summary = "restic check found a problem in the backup repository {{ $labels.repository }}";
            description = "Its backups may not restore. On {{ $labels.instance }}: journalctl -u nixlab-backup-maintenance (docs/backups.md, \"Knowing backups work\").";
            when = "The nightly restic check of a backup repository fails.";
          };
        }
        {
          alert = "BackupPruneFailed";
          expr = "nixlab_backup_repository_prune_success == 0";
          labels.severity = "warning";
          annotations = {
            summary = "Old backups of {{ $labels.repository }} couldn't be pruned";
            description = "backups.appendOnly prunes from the master, with the prune key: is it set and allowed to delete? journalctl -u nixlab-backup-maintenance on {{ $labels.instance }}.";
            when = "The nightly prune of a backup repository fails.";
          };
        }
        {
          # Retention keeps about as many snapshots each night: half of them
          # gone at once is someone (or something) deleting backups.
          alert = "BackupSnapshotsDropped";
          expr = ''
            nixlab_backup_repository_snapshots
              < 0.5 * max_over_time(nixlab_backup_repository_snapshots[3d])
          '';
          labels.severity = "critical";
          annotations = {
            summary = "The backup repository {{ $labels.repository }} lost over half its snapshots ({{ $value }} left)";
            description = "Retention doesn't do that: check who can delete from the bucket, and restore lost versions from Object Lock (docs/backups.md).";
            when = "A backup repository has under half the snapshots it had at most in the last 3 days.";
          };
        }
        {
          alert = "BackupOffsiteShrunk";
          expr = ''
            nixlab_backup_offsite_objects
              < 0.5 * max_over_time(nixlab_backup_offsite_objects[3d])
          '';
          labels.severity = "critical";
          annotations = {
            summary = "The off-site backup copy lost over half its objects ({{ $value }} left)";
            description = "Retention doesn't do that: check who can delete from the bucket, and restore lost versions from Object Lock (docs/backups.md).";
            when = "The off-site copy has under half the objects it had at most in the last 3 days.";
          };
        }
        {
          alert = "BackupMaintenanceFailed";
          expr = "nixlab_backup_maintenance_success == 0";
          labels.severity = "warning";
          annotations = {
            summary = "The backup maintenance on {{ $labels.instance }} failed (journalctl -u nixlab-backup-maintenance)";
            description = "Until it works again, nothing checks the backup repositories, prunes them or counts their snapshots. Why: journalctl -u nixlab-backup-maintenance on the node (docs/backups.md, \"Knowing backups work\").";
            when = "The master's nightly backup maintenance fails.";
          };
        }
        {
          alert = "BackupMaintenanceNotRecent";
          expr = "time() - nixlab_backup_maintenance_last_run_timestamp_seconds > 2 * 86400 + 3600";
          labels.severity = "warning";
          annotations = {
            summary = "The backup maintenance on {{ $labels.instance }} hasn't run for {{ $value | humanizeDuration }} (systemctl list-timers nixlab-backup-maintenance)";
            description = "Its timer isn't firing (the node off, or the timer gone): systemctl list-timers nixlab-backup-maintenance on the node. Meanwhile nothing checks the backup repositories.";
            when = "The master's backup maintenance hasn't run for over 2 days.";
          };
        }
        {
          # k3s' etcd snapshots in S3 (backups.etcd: every 6 hours by
          # default). Without one, losing the master's disk means a new
          # cluster, not a restored one.
          alert = "EtcdSnapshotOffsiteNotRecent";
          expr = ''
            time() - nixlab_etcd_snapshot_offsite_last_timestamp_seconds > 26 * 3600
              or nixlab_etcd_snapshot_offsite_count == 0
              or nixlab_etcd_snapshot_offsite_list_success == 0
          '';
          "for" = "2h";
          labels.severity = "critical";
          annotations = {
            summary = "No recent etcd snapshot off-site ({{ $labels.instance }})";
            description = "The newest snapshot of the control plane in S3 is over 26 hours old, there's none, or the bucket can't be listed. Check: journalctl -u k3s | grep -i s3; sudo k3s etcd-snapshot ls.";
            when = "The newest etcd snapshot in S3 is over 26 hours old, there's none, or the bucket can't be listed, for 2 hours.";
          };
        }
      ];
    }
  ];
}
