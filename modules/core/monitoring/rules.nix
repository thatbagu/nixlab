# nixlab's own Prometheus alerts (on top of kube-prometheus-stack's standard
# Kubernetes and node alerts). Plain data: which runtime loads which group is
# core/monitoring/default.nix's `runtimesOf`; `nix flake check` validates them
# with promtool (tests/promtool/).
{
  groups = [
    {
      name = "nixlab.disks";
      rules = [
        {
          # Slow cache flushes stall every fsync on the node (etcd/k3s
          # included) long before the disk "fails". Seen in practice on
          # consumer SSDs: ~2 s per flush brought k3s down.
          alert = "NodeDiskFlushSlow";
          expr = ''
            rate(node_disk_flush_requests_time_seconds_total[5m])
              / rate(node_disk_flush_requests_total[5m]) > 0.5
          '';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} takes {{ $value | humanizeDuration }} per cache flush";
            description = "Average flush latency has been over 500 ms for 15 minutes. Everything that fsyncs on this node (k3s, databases) stalls; consider replacing the disk.";
            when = "A disk's average cache flush takes over 500 ms, for 15 minutes.";
          };
        }
        # SMART, from smartctl_exporter on every node (job "smartctl").
        {
          # The disk's own verdict.
          alert = "DiskSmartFailing";
          expr = "smartctl_device_smart_status == 0";
          for = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} reports that it is failing";
            description = "Its SMART self-assessment failed. Make sure backups are current and replace the disk soon: Longhorn keeps replicas on other nodes, but this node's local data is at risk.";
            when = "A disk's SMART self-assessment fails, for 5 minutes.";
          };
        }
        {
          # NVMe: spare space low, temperature, read-only mode, ...
          alert = "DiskCriticalWarning";
          expr = "smartctl_device_critical_warning > 0";
          for = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} raised an NVMe critical warning";
            description = "Check it with: sudo smartctl -a /dev/{{ $labels.device }} on the node.";
            when = "An NVMe disk raises a critical warning (spare space low, too hot, read-only), for 5 minutes.";
          };
        }
        {
          # Bad sectors are normal in small numbers; new ones mean it's degrading.
          alert = "DiskSectorsGrowing";
          expr = ''
            delta(smartctl_device_attribute{attribute_value_type="raw", attribute_name=~"Reallocated_Sector_Ct|Current_Pending_Sector|Offline_Uncorrectable|Reported_Uncorrect"}[1d]) > 0
              or delta(smartctl_device_media_errors[1d]) > 0
          '';
          labels.severity = "warning";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} has new bad sectors or media errors";
            description = "Its count of bad sectors or media errors grew in the last day. One-offs happen; if it keeps growing, replace the disk.";
            when = "A disk's count of bad sectors (reallocated, pending, uncorrectable) or media errors grew in the last day.";
          };
        }
        {
          alert = "DiskWornOut";
          expr = "smartctl_device_percentage_used >= 90";
          labels.severity = "warning";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} has used {{ $value }}% of its rated endurance";
            description = "SSDs wear out with writes. Plan its replacement.";
            when = "An SSD has used 90% or more of its rated write endurance.";
          };
        }
        {
          alert = "DiskHot";
          expr = ''smartctl_device_temperature{temperature_type="current"} > 60'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} is at {{ $value }}°C";
            description = "Over 60°C for 30 minutes: check the machine's airflow. Heat shortens a disk's life and can throttle it.";
            when = "A disk is over 60°C, for 30 minutes.";
          };
        }
        {
          # The NAS pool (docs/nas.md): a disk missing or failing.
          alert = "ZfsPoolUnhealthy";
          expr = ''node_zfs_zpool_state{state!="online"} == 1'';
          for = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "ZFS pool {{ $labels.zpool }} on {{ $labels.instance }} is {{ $labels.state }}";
            description = "A disk is missing or failing. Check: sudo zpool status {{ $labels.zpool }} on the node, then replace the disk (docs: NAS).";
            when = "The NAS's ZFS pool is in any state but online, for 5 minutes.";
          };
        }
        {
          alert = "DiskHealthUnknown";
          expr = ''up{job="smartctl"} == 0'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Disk health of {{ $labels.instance }} is unknown";
            description = "Prometheus can't reach the node's smartctl exporter. Check: systemctl status prometheus-smartctl-exporter on the node.";
            when = "Prometheus can't scrape a node's smartctl exporter, for 30 minutes.";
          };
        }
      ];
    }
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
            description = ''Kubernetes can't change a volume's storage class (longhorn.enable changed?), so the GitOps controller retries forever. {{ if eq $labels.backed_up "true" }}Move it: nixlab restore --storage-class {{ $labels.want }} {{ $labels.pvc_namespace }}/{{ $labels.pvc }} (it backs it up with its apps stopped, recreates it on {{ $labels.want }} and restores it).{{ else }}It has no per-app backups to move it with: turn them on for it (backups.apps), wait for its first backup, then: nixlab restore --storage-class {{ $labels.want }} {{ $labels.pvc_namespace }}/{{ $labels.pvc }}. If its data doesn't matter, delete it instead, to be created anew.{{ end }} See docs/backups.md, "Changing a volume's storage class".'';
            when = "A volume is on another storage class than the render gives it, for 15 minutes.";
          };
        }
        {
          # The master's gated Longhorn sync (longhorn.autoUpdate,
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
    {
      name = "nixlab.certificates";
      rules = [
        {
          # cert-manager renews 30 days ahead, so this only fires when renewal
          # keeps failing.
          alert = "CertificateExpiringSoon";
          expr = "certmanager_certificate_expiration_timestamp_seconds - time() < 14 * 86400";
          for = "1h";
          labels.severity = "warning";
          annotations = {
            summary = "Certificate {{ $labels.namespace }}/{{ $labels.name }} expires in {{ $value | humanizeDuration }}";
            description = "cert-manager renews 30 days ahead, so renewing it keeps failing. Why: kubectl -n <namespace> describe certificate <name>, then its CertificateRequest (and, from Let's Encrypt, its Order and Challenge).";
            when = "A certificate expires in under 14 days, for an hour.";
          };
        }
        {
          alert = "CertificateNotReady";
          expr = ''certmanager_certificate_ready_status{condition="False"} == 1'';
          for = "1h";
          labels.severity = "warning";
          annotations = {
            summary = "Certificate {{ $labels.namespace }}/{{ $labels.name }} isn't ready";
            description = "It isn't issued (or renewed), so its hosts serve an old certificate or none. Why: kubectl -n <namespace> describe certificate <name>, then its CertificateRequest (and, from Let's Encrypt, its Order and Challenge).";
            when = "A certificate isn't Ready, for an hour.";
          };
        }
      ];
    }
    {
      name = "nixlab.gitops";
      rules = [
        {
          alert = "ArgoAppDegraded";
          expr = ''argocd_app_info{health_status=~"Degraded|Missing"} == 1'';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD app {{ $labels.name }} is {{ $labels.health_status }}";
            description = "Something it deploys isn't healthy (a pod crash-looping, a rollout stuck) or doesn't exist. Which: kubectl -n argocd get application <name> -o yaml (status.resources), then that resource's events and logs (docs/troubleshooting.md).";
            when = "An Argo CD app is Degraded or Missing, for 15 minutes.";
          };
        }
        {
          # Longhorn is manual-sync on purpose (OutOfSync there just means
          # "press Sync"), so it's left out.
          alert = "ArgoAppOutOfSync";
          expr = ''argocd_app_info{sync_status="OutOfSync", name!="longhorn"} == 1'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD app {{ $labels.name }} has been OutOfSync for 30 minutes";
            description = "What's in git isn't applied: its sync fails, or hasn't started. Why: kubectl -n argocd get application <name> -o jsonpath='{.status.operationState.message}' (ArgoAppSyncFailed comes with it once Argo CD gives up; docs/troubleshooting.md).";
            when = "An Argo CD app (but Longhorn) is OutOfSync, for 30 minutes.";
          };
        }
        {
          # Argo CD can't even compare the app with git (a ComparisonError:
          # a manifest that doesn't render, a repo it can't read), Longhorn
          # included.
          alert = "ArgoAppSyncUnknown";
          expr = ''argocd_app_info{sync_status="Unknown"} == 1'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD can't tell whether app {{ $labels.name }} is in sync (a comparison error?)";
            description = "It can't compare the app with git: a manifest that doesn't render, or a repository it can't read. The error: kubectl -n argocd get application <name> -o jsonpath='{.status.conditions}' (docs/troubleshooting.md).";
            when = "Argo CD can't tell whether an app is in sync, for 30 minutes.";
          };
        }
        {
          # Stuck coming up: a rollout that never becomes ready, a PVC that
          # never binds.
          alert = "ArgoAppProgressingTooLong";
          expr = ''argocd_app_info{health_status="Progressing"} == 1'';
          for = "1h";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD app {{ $labels.name }} has been Progressing for an hour";
            description = "Something it deploys never becomes ready: pods that don't start, a volume that never binds. In its namespace: kubectl -n <namespace> get pods,pvc, then the stuck one's events (kubectl describe).";
            when = "An Argo CD app is Progressing, for an hour.";
          };
        }
        {
          # Its sync ran out of retries (an hour of attempts) or of time (2
          # hours: controller.sync.timeout.seconds), from kube-state-metrics
          # (gitops/argocd). It stays so until the next commit (or a sync by
          # hand) starts a new one.
          alert = "ArgoAppSyncFailed";
          expr = ''nixlab_argocd_app_operation{phase=~"Failed|Error"} == 1'';
          for = "5m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD gave up syncing app {{ $labels.name }} ({{ $labels.phase }})";
            description = "Its last sync failed after its retries, or ran too long and was stopped. Why: kubectl -n argocd get application {{ $labels.name }} -o jsonpath='{.status.operationState.message}'. Fix it and push (a new commit syncs again), or sync it by hand (docs/troubleshooting.md).";
            when = "Argo CD's last sync of an app ended Failed or Error (out of retries, or stopped after 2 hours), for 5 minutes.";
          };
        }
        {
          # A sync still going after 30 minutes: retrying something that
          # keeps failing, or waiting for a hook or a resource that never
          # becomes healthy. Nothing else syncs this app meanwhile.
          alert = "ArgoAppSyncRunningTooLong";
          expr = ''nixlab_argocd_app_operation{phase="Running"} == 1'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD has been syncing app {{ $labels.name }} for 30 minutes";
            description = "Later commits wait for it. Argo CD stops it after 2 hours (then ArgoAppSyncFailed). What it waits for: kubectl -n argocd get application {{ $labels.name }} -o jsonpath='{.status.operationState.message}' (docs/troubleshooting.md).";
            when = "An Argo CD sync of an app is still running after 30 minutes.";
          };
        }
        {
          # Flux (gitops.engine = "flux"): an app that doesn't apply or come
          # up healthy, or git that can't be read. Suspended ones (Longhorn,
          # on purpose) are left out. From kube-state-metrics.
          alert = "FluxNotReady";
          expr = ''gotk_resource_info{customresource_kind=~"Kustomization|GitRepository", ready!="True", suspended!="true"} == 1'';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Flux {{ $labels.customresource_kind }} {{ $labels.name }} isn't ready";
            description = "An app that doesn't apply or come up healthy, or git that can't be read. Why: flux get kustomizations (or flux get sources git), then kubectl -n flux-system describe kustomization <name> (docs/troubleshooting.md).";
            when = "With Flux: a Kustomization or the GitRepository (not suspended) isn't Ready, for 15 minutes.";
          };
        }
      ];
    }
    {
      name = "nixlab.upgrades";
      rules = [
        {
          # Written by each node's nixos-upgrade (modules/nixos/base/auto-upgrade).
          alert = "NixlabUpgradeFailed";
          expr = "nixlab_upgrade_success == 0";
          labels.severity = "warning";
          annotations = {
            summary = "The nightly upgrade failed on {{ $labels.instance }} (journalctl -u nixos-upgrade)";
            description = "The node keeps running its current system. Why: journalctl -u nixos-upgrade on it (with continuous deploys, a commit that doesn't build counts too: journalctl -u comin). Fix main and the next run picks it up, or run nix run .#upgrade (docs/updates.md).";
            when = "A node's last upgrade failed.";
          };
        }
        {
          alert = "NixlabUpgradeNotRunning";
          # (Continuous deploys run only on a new commit: a quiet week isn't a
          # stalled upgrade. Their failures still raise NixlabUpgradeFailed.)
          expr = "time() - nixlab_upgrade_last_run_timestamp_seconds{mode!=\"continuous\"} > 3 * 86400";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.instance }} hasn't run its nightly upgrade for 3 days";
            description = "Its upgrade timer isn't firing, or the node was off: systemctl list-timers nixos-upgrade on it.";
            when = "A node hasn't run its nightly upgrade for 3 days (not with continuous deploys).";
          };
        }
        {
          # The rollout stopped at this node: a node before it failed its
          # upgrade (that one raises NixlabUpgradeFailed), so it didn't
          # upgrade (modules/nixos/base/auto-upgrade/gate.nix).
          alert = "NixlabUpgradeHeld";
          expr = "nixlab_upgrade_held == 1";
          labels.severity = "warning";
          annotations = {
            summary = "The nightly upgrade is held on {{ $labels.instance }}: a node before it failed its upgrade";
            description = "Later nodes don't upgrade until it succeeds. Fix the failing node (NixlabUpgradeFailed, journalctl -u nixos-upgrade), or upgrade anyway: nixlab upgrade --force.";
            when = "A node's nightly upgrade is held because a node before it failed its upgrade.";
          };
        }
        {
          # Runs that didn't upgrade: held, the nodes before it not done
          # in time, or a reboot its drain couldn't make room for.
          alert = "NixlabUpgradeSkipped";
          expr = "nixlab_upgrade_skipped_runs >= 3";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.instance }} has skipped its nightly upgrade {{ $value }} times in a row";
            description = "It waited too long for the nodes before it (not Ready, still upgrading), or its pods couldn't leave before a reboot. journalctl -u nixos-upgrade says which.";
            when = "A node skipped its nightly upgrade 3 or more times in a row.";
          };
        }
        {
          # The image switch (autoUpgrade.imageSwitch, gate.nix
          # imageUpgrade) failed 3 times in a row for an image a pod on the
          # node waits for; it goes on trying, every hour at most.
          alert = "NixlabImageSwitchFailing";
          expr = "nixlab_image_upgrade_failures >= 3";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.instance }} failed {{ $value }} times in a row to switch for the catalog image {{ $labels.image }}";
            description = "A pod on it waits for that image, which the node builds when it switches to main, and its switch fails (journalctl -u nixos-upgrade -u nixlab-image-upgrade). It tries again every hour; fix main (or the node) and it picks it up, or run nix run .#upgrade.";
            when = "A node's switch for a missing catalog image failed 3 or more times in a row.";
          };
        }
        {
          # A catalog app's NixOS image is built by the nodes, at their
          # switch, and never pulled: the render may deploy it first.
          alert = "NixlabCatalogImageMissing";
          expr = ''max_over_time(kube_pod_container_status_waiting_reason{reason="ErrImageNeverPull"}[5m]) >= 1'';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.namespace }}/{{ $labels.pod }}: its catalog image isn't on its node yet: run nix run .#upgrade (or wait for the nightly upgrade)";
            description = "Its catalog app's NixOS image is built by the nodes when they switch, never pulled, and the node switches by itself within minutes (autoUpgrade.imageSwitch): that switch failed, or is off. Why: journalctl -u nixlab-image-upgrade -u nixos-upgrade on the node (NixlabImageSwitchFailing comes with it); then nix run .#upgrade.";
            when = "A pod waits in ErrImageNeverPull, for 15 minutes.";
          };
        }
      ];
    }
    {
      name = "nixlab.native-apps";
      rules = [
        {
          # Written every minute by nodes running native apps (modules/nixos/native/apps).
          alert = "NixlabNativeAppDown";
          expr = "nixlab_native_app_up == 0";
          "for" = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "Native app {{ $labels.app }} isn't running on {{ $labels.instance }} (systemctl status {{ $labels.unit }})";
            description = "Its systemd unit (in the summary) stopped or keeps failing. Why: systemctl status and journalctl -u for that unit on the node.";
            when = "A native app's service isn't running, for 5 minutes.";
          };
        }
      ];
    }
    {
      # The runtime switch (modules/apps/handover): natively, the takeover's and
      # retire step's textfile metrics; on Kubernetes, the takeover Jobs'
      # init container (nixlab-handover, in <app>-restore-*: before the
      # app's workload) and the retire Jobs (<app>-handover-*),
      # from kube-state-metrics. Each alert has a rule per side, told apart
      # by its side label (the native metrics carry it too): one alert, one
      # name and labels, defined once.
      name = "nixlab.handover";
      rules =
        let
          docs = "docs: Switching an app between Kubernetes and native";
        in
        [
          {
            # Natively: a takeover that can't find the app's data, and so
            # doesn't start it (it never starts empty while the data may be
            # elsewhere); reason says why (modules/apps/handover explain).
            alert = "NixlabHandoverWaiting";
            expr = "nixlab_handover_waiting == 1";
            "for" = "30m";
            labels = {
              severity = "warning";
              side = "native";
            };
            annotations = {
              summary = "{{ $labels.app }} on {{ $labels.instance }} has waited 30 minutes for its data, and doesn't start ({{ $labels.reason }})";
              description = "retire-pending: the other side hasn't handed it over (its retire Job: kubectl -n <namespace> get jobs -l nixlab.dev/handover=retire). marker-unreadable or backups-unreadable: S3 can't be read (reachable? the keys?). backups-without-marker: it has backups but nobody says where its data is: restore them (nixlab-restore), or start it empty with apps.{{ $labels.app }}.fresh = true. journalctl -u nixlab-handover-{{ $labels.app }} says more. ${docs}.";
              when = "Natively: an app's takeover has found no data to start from, for 30 minutes.";
            };
          }
          {
            # On Kubernetes: the same, in the app's takeover Job (its init
            # container waits on; the app's workload isn't deployed
            # meanwhile); its log says why.
            alert = "NixlabHandoverWaiting";
            expr = ''kube_pod_init_container_status_running{container="nixlab-handover"} == 1'';
            "for" = "30m";
            labels = {
              severity = "warning";
              side = "kubernetes";
            };
            annotations = {
              summary = "{{ $labels.namespace }}/{{ $labels.pod }} (an app's takeover) has waited 30 minutes for its data: the app doesn't start";
              description = "Why: kubectl -n {{ $labels.namespace }} logs {{ $labels.pod }} -c nixlab-handover (its native node's retire step not done: systemctl status nixlab-handover-retire-<app> there; S3 unreadable; backups but no marker). ${docs}.";
              when = "On Kubernetes: an app's takeover Job has waited for its data in its nixlab-handover init container, for 30 minutes.";
            };
          }
          {
            # Natively: a takeover or retire run that fails (S3 down, a
            # restore error); systemd tries again, less and less often.
            alert = "NixlabHandoverStuck";
            expr = "nixlab_handover_failed == 1";
            "for" = "15m";
            labels = {
              severity = "warning";
              side = "native";
            };
            annotations = {
              summary = "The handover {{ $labels.role }} of {{ $labels.app }} on {{ $labels.instance }} keeps failing";
              description = "It's tried again, less and less often, but fails: journalctl -u nixlab-handover-{{ $labels.app }} (the takeover: the app doesn't start meanwhile) or -u nixlab-handover-retire-{{ $labels.app }} (the retire step). ${docs}.";
              when = "Natively: a handover step (the takeover or the retire step) fails, for 15 minutes.";
            };
          }
          {
            alert = "NixlabHandoverStuck";
            expr = ''kube_job_status_failed{job_name=~".+-handover-[0-9a-f]{8}"} > 0'';
            labels = {
              severity = "warning";
              side = "kubernetes";
            };
            annotations = {
              summary = "The retire Job {{ $labels.namespace }}/{{ $labels.job_name }} failed: the app's data isn't handed over to its node";
              description = "kubectl -n {{ $labels.namespace }} logs job/{{ $labels.job_name }}. ${docs}.";
              when = "On Kubernetes: an app's retire Job failed.";
            };
          }
          {
            alert = "NixlabHandoverConflict";
            expr = "nixlab_handover_conflict == 1";
            labels = {
              severity = "critical";
              side = "native";
            };
            annotations = {
              summary = "{{ $labels.app }} doesn't start on {{ $labels.instance }}: data handed over from Kubernetes, but it has data of its own";
              description = "Nothing was overwritten. Keep this side's data: delete the other side's (or set apps.<name>.fresh); keep the other side's: empty its state here. ${docs}.";
              when = "Natively: a takeover finds data handed over from Kubernetes and data of its own.";
            };
          }
          {
            alert = "NixlabHandoverConflict";
            expr = ''kube_pod_init_container_status_waiting_reason{container="nixlab-handover",reason="CrashLoopBackOff"} == 1'';
            "for" = "5m";
            labels = {
              severity = "critical";
              side = "kubernetes";
            };
            annotations = {
              summary = "{{ $labels.namespace }}/{{ $labels.pod }} (an app's takeover) fails (a conflict, or the restore): the app doesn't start";
              description = "kubectl -n {{ $labels.namespace }} logs {{ $labels.pod }} -c nixlab-handover says which. Nothing was overwritten. ${docs}.";
              when = "On Kubernetes: an app's takeover Job's nixlab-handover init container is crash-looping, for 5 minutes.";
            };
          }
        ];
    }
  ];
}
