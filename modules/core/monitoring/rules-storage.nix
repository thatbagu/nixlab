# Longhorn's volumes and disks, and its gated updates (storage.longhorn.autoUpdate,
# modules/nixos/cluster/longhorn-update-tool.nix) and a volume the render
# moves to another storage class (modules/nixos/cluster/
# changed-storage-classes.nix). Plain data, a group of nixlab's rules like
# rules-leftovers.nix's (rules.nix puts them together); promtool tests it
# (tests/promtool/monitoring-rules-test.nix, longhorn-update-rules-test.nix,
# storage-class-rules-test.nix).
{
  groups = [
    {
      name = "nixlab.storage";
      rules = [
        {
          alert = "LonghornVolumeDegraded";
          expr = "longhorn_volume_robustness == 2";
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Longhorn volume {{ $labels.volume }} ({{ $labels.pvc_namespace }}/{{ $labels.pvc }}) is degraded";
            description = "It has fewer healthy replicas than configured. Longhorn rebuilds them if a node has room; check the Longhorn UI.";
            when = "A Longhorn volume has fewer healthy replicas than configured, for 15 minutes.";
          };
        }
        {
          alert = "LonghornVolumeFaulted";
          expr = "longhorn_volume_robustness == 3";
          for = "2m";
          labels.severity = "critical";
          annotations = {
            summary = "Longhorn volume {{ $labels.volume }} ({{ $labels.pvc_namespace }}/{{ $labels.pvc }}) is faulted: no healthy replica";
            description = "Its app can't read or write its data. Longhorn tries to salvage it from its replicas by itself: check the volume in the Longhorn UI. If none can be used, restore it from a backup (docs/backups.md, \"Restoring\").";
            when = "A Longhorn volume has no healthy replica, for 2 minutes.";
          };
        }
        {
          alert = "LonghornDiskAlmostFull";
          expr = "longhorn_disk_usage_bytes / longhorn_disk_capacity_bytes > 0.85";
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Longhorn disk on {{ $labels.node }} is {{ $value | humanizePercentage }} full";
            description = "Longhorn stops placing replicas on a disk that's too full, so volumes can't grow or rebuild there. Free space (volumes left by removed apps: OrphanedVolume), add a disk, or move replicas off it in the Longhorn UI.";
            when = "A node's Longhorn disk is over 85% full, for 30 minutes.";
          };
        }
        {
          # A volume claim the render gives another storage class: it can't
          # sync (Kubernetes can't change a claim's class), its app stays
          # OutOfSync. From the masters' nixlab-changed-storage-classes
          # (modules/nixos/cluster/changed-storage-classes.nix).
          alert = "VolumeStorageClassChanged";
          expr = "max by (pvc_namespace, pvc, have, want, backed_up) (nixlab_volume_storage_class_changed) == 1";
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Volume {{ $labels.pvc_namespace }}/{{ $labels.pvc }} is on {{ $labels.have }}, the render says {{ $labels.want }}: its app can't sync";
            description = ''Kubernetes can't change a volume's storage class (storage.enable changed?), so the GitOps controller retries forever. {{ if eq $labels.backed_up "true" }}Move it: nixlab restore --storage-class {{ $labels.want }} {{ $labels.pvc_namespace }}/{{ $labels.pvc }} (it backs it up with its apps stopped, recreates it on {{ $labels.want }} and restores it).{{ else }}It has no per-app backups to move it with: turn them on for it (backups.apps), wait for its first backup, then: nixlab restore --storage-class {{ $labels.want }} {{ $labels.pvc_namespace }}/{{ $labels.pvc }}. If its data doesn't matter, delete it instead, to be created anew.{{ end }} See docs/backups.md, "Changing a volume's storage class".'';
            when = "A volume is on another storage class than the render gives it, for 15 minutes.";
          };
        }
        {
          # The master's gated Longhorn sync (storage.longhorn.autoUpdate,
          # modules/nixos/cluster/longhorn-update-tool.nix) has held a new
          # Longhorn render back for a day: why is in reason.
          alert = "LonghornUpdateHeld";
          expr = ''
            nixlab_longhorn_update{state="held"} == 1
              and ignoring(state, reason)
            time() - nixlab_longhorn_update_since_timestamp_seconds > 86400
          '';
          labels.severity = "warning";
          annotations = {
            summary = "A Longhorn update has waited for a day on {{ $labels.instance }} ({{ $labels.reason }})";
            description = ''{{ if eq $labels.reason "minor-skip" }}The render is more than one minor version ahead of the running Longhorn, which upgrades one minor version at a time: bump the Longhorn chart one minor version at a time (pins/charts/longhorn, or hold it in your chartsDir).{{ else if eq $labels.reason "major" }}The render changes Longhorn's major version: read Longhorn's upgrade notes, then sync it by hand.{{ else if eq $labels.reason "downgrade" }}The render has an older Longhorn than the one running, and Longhorn can't be downgraded: put the chart back to the running version or newer.{{ else if eq $labels.reason "volumes-degraded" }}Not every volume is healthy: Longhorn updates wait for them (LonghornVolumeDegraded, the Longhorn UI).{{ else if eq $labels.reason "rebuilding" }}Replicas are rebuilding: Longhorn updates wait for them to finish.{{ else if eq $labels.reason "engine-upgrade" }}An engine upgrade is running: Longhorn updates wait for it to finish.{{ else }}cat /var/lib/nixlab-longhorn-update/status on the master says why.{{ end }} It applies by itself once that's resolved (journalctl -u nixlab-longhorn-update).'';
            when = "The master's gated Longhorn sync has held a new Longhorn render back for a day.";
          };
        }
        {
          alert = "LonghornUpdateFailed";
          expr = ''nixlab_longhorn_update{state="failed"} == 1'';
          labels.severity = "warning";
          annotations = {
            summary = "Applying a Longhorn update failed on {{ $labels.instance }} ({{ $labels.reason }})";
            description = "It isn't tried again for the same render. Look at the Longhorn app (kubectl -n argocd get application longhorn, or flux get kustomization longhorn) and journalctl -u nixlab-longhorn-update; once fixed, sync it by hand, or push a new render.";
            when = "Applying a new Longhorn render failed.";
          };
        }
      ];
    }
  ];
}
