# What a removed app left behind (docs/troubleshooting.md, "After removing
# an app"): the primary master's textfile metrics (modules/nixos/cluster/
# leftovers.nix, hourly; per-app backups' repositories from the backup
# maintenance, nightly). Plain data, a group of nixlab's rules like
# rules.nix's (core/monitoring/default.nix puts them together); promtool
# tests it (tests/promtool/leftovers-rules-test.nix).
let
  doc = ''docs/troubleshooting.md, "After removing an app"'';
in
{
  groups = [
    {
      name = "nixlab.leftovers";
      rules = [
        {
          # A day after its app went: long enough for a removal you undo.
          alert = "OrphanedVolume";
          expr = "time() - nixlab_orphaned_volume_since_seconds > 86400";
          labels.severity = "warning";
          annotations = {
            summary = "The volume {{ $labels.namespace }}/{{ $labels.persistentvolumeclaim }} ({{ $labels.size }}) is left from {{ $labels.app }}, which is gone";
            description = "Its data stays, taking space, until you delete it: kubectl -n {{ $labels.namespace }} delete pvc {{ $labels.persistentvolumeclaim }}. To keep it: kubectl -n {{ $labels.namespace }} annotate pvc {{ $labels.persistentvolumeclaim }} nixlab.dev/keep=true. With per-app backups, cleanup.volumes.delete deletes such volumes after a final backup (${doc}).";
            when = "A removed app's volume has been left for over a day.";
          };
        }
        {
          alert = "OrphanedVolumeFinalBackupFailed";
          expr = "nixlab_orphaned_volume_final_backup_failed == 1";
          labels.severity = "warning";
          annotations = {
            summary = "The final backup of {{ $labels.namespace }}/{{ $labels.persistentvolumeclaim }}, a removed app's volume, failed";
            description = "The volume stays until one succeeds (the master tries again every hour). On {{ $labels.instance }}: journalctl -u nixlab-leftovers; kubectl -n {{ $labels.namespace }} get events (${doc}).";
            when = "The final backup of a removed app's volume, before it's deleted, failed.";
          };
        }
        {
          # Reported only once its newest backup is cleanup.backups.afterDays
          # old, while cleanup.backups.delete is off, or when it can't be
          # deleted.
          alert = "RemovedAppBackups";
          expr = "nixlab_removed_app_repository_seconds";
          labels.severity = "info";
          annotations = {
            summary = "The per-app backups {{ $labels.repository }} are of an app that's gone";
            description = "No app of your lab has its namespace, and its newest backup is old. Delete them if you don't need them (${doc}), or turn on cleanup.backups.delete.";
            when = "A removed app's per-app backups are kept, the newest cleanup.backups.afterDays old.";
          };
        }
        {
          alert = "RemovedAppLonghornBackups";
          expr = "nixlab_removed_app_longhorn_backup_seconds";
          labels.severity = "info";
          annotations = {
            summary = "Longhorn's backups {{ $labels.name }} are of a volume that's gone";
            description = "Its volume no longer exists and its newest backup is old. Delete them if you don't need them: nixlab longhorn-prune-backups on a master (${doc}), or turn on cleanup.backups.delete.";
            when = "Longhorn's backups of a deleted volume are kept, the newest cleanup.backups.afterDays old.";
          };
        }
      ];
    }
  ];
}
