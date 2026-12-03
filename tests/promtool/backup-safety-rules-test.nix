# promtool unit tests for the backup-safety alerts in
# modules/core/monitoring/rules.nix (the master's backup
# maintenance and the off-site etcd snapshots, modules/nixos/cluster/
# backup-safety.nix), run by tests/unit/backup-safety.nix.
let
  inherit (import ./lib.nix) series fires;
  maint = "journalctl -u nixlab-backup-maintenance";
  deleting = "Retention doesn't do that: check who can delete from the bucket, and restore lost versions from Object Lock (docs/backups.md).";
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1m";
  tests = [
    {
      # A failed restic check and prune, on one repository of two; a failed
      # maintenance run; one that stopped running.
      interval = "1h";
      input_series = series {
        "nixlab_backup_repository_check_success{instance=\"m\",repository=\"bad\"}" = "0x5";
        "nixlab_backup_repository_check_success{instance=\"m\",repository=\"ok\"}" = "1x5";
        "nixlab_backup_repository_prune_success{instance=\"m\",repository=\"bad\"}" = "0x5";
        "nixlab_backup_repository_prune_success{instance=\"m\",repository=\"ok\"}" = "1x5";
        "nixlab_backup_maintenance_success{instance=\"m\"}" = "0x5";
        "nixlab_backup_maintenance_success{instance=\"n\"}" = "1x60";
        # Ran at 0 and never again (m), every hour (n).
        "nixlab_backup_maintenance_last_run_timestamp_seconds{instance=\"m\"}" = "0x60";
        "nixlab_backup_maintenance_last_run_timestamp_seconds{instance=\"n\"}" = "0+3600x60";
      };
      alert_rule_test = [
        (fires "2h" "BackupRepositoryCheckFailed"
          {
            severity = "critical";
            instance = "m";
            repository = "bad";
          }
          {
            summary = "restic check found a problem in the backup repository bad";
            description = "Its backups may not restore. On m: ${maint} (docs/backups.md, \"Knowing backups work\").";
          }
        )
        (fires "2h" "BackupPruneFailed"
          {
            severity = "warning";
            instance = "m";
            repository = "bad";
          }
          {
            summary = "Old backups of bad couldn't be pruned";
            description = "backups.appendOnly prunes from the master, with the prune key: is it set and allowed to delete? ${maint} on m.";
          }
        )
        (fires "2h" "BackupMaintenanceFailed" {
          severity = "warning";
          instance = "m";
        } { summary = "The backup maintenance on m failed (${maint})"; })
        {
          eval_time = "1d";
          alertname = "BackupMaintenanceNotRecent";
          exp_alerts = [ ];
        }
        (fires "50h" "BackupMaintenanceNotRecent"
          {
            severity = "warning";
            instance = "m";
          }
          {
            summary = "The backup maintenance on m hasn't run for 2d 2h 0m 0s (systemctl list-timers nixlab-backup-maintenance)";
          }
        )
      ];
    }
    {
      # Retention's steady count (ok), against a repository and an off-site
      # copy that lose most of theirs at once (after a day).
      interval = "1h";
      input_series = series {
        "nixlab_backup_repository_snapshots{instance=\"m\",repository=\"gone\"}" = "20x24 8x10";
        "nixlab_backup_repository_snapshots{instance=\"m\",repository=\"ok\"}" = "20x24 19x10";
        "nixlab_backup_offsite_objects{instance=\"m\"}" = "1000x24 100x10";
      };
      alert_rule_test = [
        {
          eval_time = "20h";
          alertname = "BackupSnapshotsDropped";
          exp_alerts = [ ];
        }
        (fires "26h" "BackupSnapshotsDropped"
          {
            severity = "critical";
            instance = "m";
            repository = "gone";
          }
          {
            summary = "The backup repository gone lost over half its snapshots (8 left)";
            description = deleting;
          }
        )
        (fires "26h" "BackupOffsiteShrunk"
          {
            severity = "critical";
            instance = "m";
          }
          {
            summary = "The off-site backup copy lost over half its objects (100 left)";
            description = deleting;
          }
        )
      ];
    }
    {
      # Off-site etcd snapshots: one every 6 hours (ok), the last a day and
      # more ago (old), none at all (none), a bucket that can't be listed.
      interval = "1m";
      input_series = series {
        "nixlab_etcd_snapshot_offsite_last_timestamp_seconds{instance=\"ok\"}" = "0+60x2000";
        "nixlab_etcd_snapshot_offsite_last_timestamp_seconds{instance=\"old\"}" = "0x2000";
        "nixlab_etcd_snapshot_offsite_count{instance=\"ok\"}" = "5x2000";
        "nixlab_etcd_snapshot_offsite_count{instance=\"none\"}" = "0x2000";
        "nixlab_etcd_snapshot_offsite_list_success{instance=\"ok\"}" = "1x2000";
        "nixlab_etcd_snapshot_offsite_list_success{instance=\"denied\"}" = "0x2000";
      };
      alert_rule_test =
        let
          alert = instance: {
            exp_labels = {
              severity = "critical";
              inherit instance;
            };
            exp_annotations = {
              summary = "No recent etcd snapshot off-site (${instance})";
              description = "The newest snapshot of the control plane in S3 is over 26 hours old, there's none, or the bucket can't be listed. Check: journalctl -u k3s | grep -i s3; sudo k3s etcd-snapshot ls.";
            };
          };
        in
        [
          {
            eval_time = "20h";
            alertname = "EtcdSnapshotOffsiteNotRecent";
            exp_alerts = [
              (alert "none")
              (alert "denied")
            ];
          }
          {
            eval_time = "30h";
            alertname = "EtcdSnapshotOffsiteNotRecent";
            exp_alerts = [
              (alert "old")
              (alert "none")
              (alert "denied")
            ];
          }
        ];
    }
  ];
}
