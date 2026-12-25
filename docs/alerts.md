<!-- Generated from the alert rules by modules/core/monitoring/alerts-page.nix: don't edit by hand.
     Regenerate: nix run .#fix -->
# Alerts Reference

Every alert nixlab defines, made from the rules themselves (`modules/core/monitoring/`). With `monitoring.enable`, Prometheus evaluates them and Alertmanager sends each one that fires to your channels ([Monitoring & Alerts](./monitoring.md#notifications)); its message is the alert's summary, with its description and `when` (this page's "Fires when") next to it.

- **Severity:** `critical` (act now: data or the whole lab at risk), `warning` (look soon), `info` (to know: nothing breaks). A critical alert silences the matching warnings. `Watchdog` (`none`) is no problem: it's how a dead man's switch knows alerting works.
- **For:** how long its condition must hold before it fires.
- **Message:** `<label>` stands for a label of the alert (`<instance>`: the node; `<namespace>`, ...), `<value>` for the value that tripped it.

Which alerts your lab has follows its settings: each group below says where it's loaded and what gives it data (an alert without data never fires). With the full flavor (`monitoring.flavor = "full"`), kube-prometheus-stack adds its own standard alerts instead of the essentials: see [its runbooks](https://runbooks.prometheus-operator.dev/).

| Alert | Severity | Fires when |
|---|---|---|
| [NodeDiskFlushSlow](#nodediskflushslow) | warning | A disk's average cache flush takes over 500 ms, for 15 minutes. |
| [DiskSmartFailing](#disksmartfailing) | critical | A disk's SMART self-assessment fails, for 5 minutes. |
| [DiskCriticalWarning](#diskcriticalwarning) | critical | An NVMe disk raises a critical warning (spare space low, too hot, read-only), for 5 minutes. |
| [DiskSectorsGrowing](#disksectorsgrowing) | warning | A disk's count of bad sectors (reallocated, pending, uncorrectable) or media errors grew in the last day. |
| [DiskWornOut](#diskwornout) | warning | An SSD has used 90% or more of its rated write endurance. |
| [DiskHot](#diskhot) | warning | A disk is over 60°C, for 30 minutes. |
| [ZfsPoolUnhealthy](#zfspoolunhealthy) | critical | The NAS's ZFS pool is in any state but online, for 5 minutes. |
| [DiskHealthUnknown](#diskhealthunknown) | warning | Prometheus can't scrape a node's smartctl exporter, for 30 minutes. |
| [BackupNotRecent](#backupnotrecent) | critical | The Longhorn backup job (backup-daily) or the off-site copy (backup-offsite-copy) last succeeded over 26 hours ago, for 30 minutes. |
| [BackupNeverSucceeded](#backupneversucceeded) | critical | One of those CronJobs has existed for over 26 hours without a successful run, for 30 minutes. |
| [LonghornBackupFailed](#longhornbackupfailed) | warning | A Longhorn backup is in state Error. |
| [AppBackupOutOfSync](#appbackupoutofsync) | critical | A per-app backup (a VolSync ReplicationSource) is out of sync, for an hour. |
| [BackupRepositoryCheckFailed](#backuprepositorycheckfailed) | critical | The nightly restic check of a backup repository fails. |
| [BackupPruneFailed](#backupprunefailed) | warning | The nightly prune of a backup repository fails. |
| [BackupSnapshotsDropped](#backupsnapshotsdropped) | critical | A backup repository has under half the snapshots it had at most in the last 3 days. |
| [BackupOffsiteShrunk](#backupoffsiteshrunk) | critical | The off-site copy has under half the objects it had at most in the last 3 days. |
| [BackupMaintenanceFailed](#backupmaintenancefailed) | warning | The master's nightly backup maintenance fails. |
| [BackupMaintenanceNotRecent](#backupmaintenancenotrecent) | warning | The master's backup maintenance hasn't run for over 2 days. |
| [EtcdSnapshotOffsiteNotRecent](#etcdsnapshotoffsitenotrecent) | critical | The newest etcd snapshot in S3 is over 26 hours old, there's none, or the bucket can't be listed, for 2 hours. |
| [LonghornVolumeDegraded](#longhornvolumedegraded) | warning | A Longhorn volume has fewer healthy replicas than configured, for 15 minutes. |
| [LonghornVolumeFaulted](#longhornvolumefaulted) | critical | A Longhorn volume has no healthy replica, for 2 minutes. |
| [LonghornDiskAlmostFull](#longhorndiskalmostfull) | warning | A node's Longhorn disk is over 85% full, for 30 minutes. |
| [VolumeStorageClassChanged](#volumestorageclasschanged) | warning | A volume is on another storage class than the render gives it, for 15 minutes. |
| [LonghornUpdateHeld](#longhornupdateheld) | warning | The master's gated Longhorn sync has held a new Longhorn render back for a day. |
| [LonghornUpdateFailed](#longhornupdatefailed) | warning | Applying a new Longhorn render failed. |
| [CertificateExpiringSoon](#certificateexpiringsoon) | warning | A certificate expires in under 14 days, for an hour. |
| [CertificateNotReady](#certificatenotready) | warning | A certificate isn't Ready, for an hour. |
| [ArgoAppDegraded](#argoappdegraded) | warning | An Argo CD app is Degraded or Missing, for 15 minutes. |
| [ArgoAppOutOfSync](#argoappoutofsync) | warning | An Argo CD app (but Longhorn) is OutOfSync, for 30 minutes. |
| [ArgoAppSyncUnknown](#argoappsyncunknown) | warning | Argo CD can't tell whether an app is in sync, for 30 minutes. |
| [ArgoAppProgressingTooLong](#argoappprogressingtoolong) | warning | An Argo CD app is Progressing, for an hour. |
| [ArgoAppSyncFailed](#argoappsyncfailed) | warning | Argo CD's last sync of an app ended Failed or Error (out of retries, or stopped after 2 hours), for 5 minutes. |
| [ArgoAppSyncRunningTooLong](#argoappsyncrunningtoolong) | warning | An Argo CD sync of an app is still running after 30 minutes. |
| [FluxNotReady](#fluxnotready) | warning | With Flux: a Kustomization or the GitRepository (not suspended) isn't Ready, for 15 minutes. |
| [NixlabUpgradeFailed](#nixlabupgradefailed) | warning | A node's last upgrade failed. |
| [NixlabUpgradeNotRunning](#nixlabupgradenotrunning) | warning | A node hasn't run its nightly upgrade for 3 days (not with continuous deploys). |
| [NixlabUpgradeHeld](#nixlabupgradeheld) | warning | A node's nightly upgrade is held because a node before it failed its upgrade. |
| [NixlabUpgradeSkipped](#nixlabupgradeskipped) | warning | A node skipped its nightly upgrade 3 or more times in a row. |
| [NixlabImageSwitchFailing](#nixlabimageswitchfailing) | warning | A node's switch for a missing catalog image failed 3 or more times in a row. |
| [NixlabCatalogImageMissing](#nixlabcatalogimagemissing) | warning | A pod waits in ErrImageNeverPull, for 15 minutes. |
| [NixlabNativeAppDown](#nixlabnativeappdown) | critical | A native app's service isn't running, for 5 minutes. |
| [NixlabHandoverWaiting](#nixlabhandoverwaiting) | warning | Natively: an app's takeover has found no data to start from, for 30 minutes. On Kubernetes: an app's takeover Job has waited for its data in its nixlab-handover init container, for 30 minutes. |
| [NixlabHandoverStuck](#nixlabhandoverstuck) | warning | Natively: a handover step (the takeover or the retire step) fails, for 15 minutes. On Kubernetes: an app's retire or retire.running Job failed. |
| [NixlabHandoverConflict](#nixlabhandoverconflict) | critical | Natively: a takeover finds data handed over from Kubernetes and data of its own. On Kubernetes: an app's takeover Job's nixlab-handover init container (or a hook's, nixlab-hook-&lt;hook&gt;) is crash-looping, for 5 minutes. |
| [OrphanedVolume](#orphanedvolume) | warning | A removed app's volume has been left for over a day. |
| [OrphanedVolumeFinalBackupFailed](#orphanedvolumefinalbackupfailed) | warning | The final backup of a removed app's volume, before it's deleted, failed. |
| [RemovedAppBackups](#removedappbackups) | info | A removed app's per-app backups are kept, the newest cleanup.backups.afterDays old. |
| [RemovedAppLonghornBackups](#removedapplonghornbackups) | info | Longhorn's backups of a deleted volume are kept, the newest cleanup.backups.afterDays old. |
| [NetworkPolicyDrops](#networkpolicydrops) | warning | Cilium drops packets isolation refuses, at over 3 a minute on a node, for 15 minutes. |
| [Watchdog](#watchdog) | none | Always, while Prometheus and Alertmanager work. |
| [TargetDown](#targetdown) | warning | Something Prometheus scrapes doesn't answer, for 10 minutes. |
| [ScrapeJobMissing](#scrapejobmissing) | warning | One of nixlab's scrape jobs finds no target at all, for 15 minutes. |
| [AlertmanagerFailedToSendAlerts](#alertmanagerfailedtosendalerts) | warning | Over 1% of a channel's notifications fail, for 15 minutes. |
| [PrometheusRuleFailures](#prometheusrulefailures) | critical | Prometheus failed to evaluate a rule in the last 5 minutes, for 15 minutes. |
| [PrometheusConfigReloadFailed](#prometheusconfigreloadfailed) | warning | Prometheus' last configuration reload failed, for 10 minutes. |
| [AlertmanagerConfigReloadFailed](#alertmanagerconfigreloadfailed) | warning | Alertmanager's last configuration reload failed, for 10 minutes. |
| [NodeFilesystemAlmostFull](#nodefilesystemalmostfull) | warning | A node's filesystem has under 10% of its space left, for 30 minutes. |
| [NodeMemoryAlmostFull](#nodememoryalmostfull) | warning | A node has under 5% of its memory available, for 15 minutes. |
| [NodeSystemdUnitFailed](#nodesystemdunitfailed) | warning | A systemd unit on a node is failed, for 15 minutes. |
| [KubeNodeNotReady](#kubenodenotready) | critical | A Kubernetes node isn't Ready, for 15 minutes. |
| [KubePodCrashLooping](#kubepodcrashlooping) | warning | A container is in CrashLoopBackOff, for 15 minutes. |
| [KubeJobFailed](#kubejobfailed) | warning | A Job failed, unless a later run of its CronJob succeeded, for 15 minutes. |
| [KubePersistentVolumeAlmostFull](#kubepersistentvolumealmostfull) | warning | A volume has under 10% of its space left, for 30 minutes. |
| [NodeDown](#nodedown) | critical | Prometheus can't scrape a node's node-exporter, for 5 minutes. |
| [NodeFilesystemAlmostFull](#nodefilesystemalmostfull-1) | warning | A node's filesystem is over 90% full, for 15 minutes. |
| [Watchdog](#watchdog-1) | none | Always, while Prometheus and Alertmanager work. |

## Disks

`nixlab.disks` (in `modules/core/monitoring/rules.nix`), loaded on Kubernetes and without. Every node's disks, from node-exporter and from the disks' own SMART data (smartctl_exporter runs on every node with monitoring on). `ZfsPoolUnhealthy` watches the [NAS](./nas.md)'s pool (`nas.enable`).

### NodeDiskFlushSlow

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A disk's average cache flush takes over 500 ms, for 15 minutes.
- **Message:** Disk &lt;device&gt; on &lt;instance&gt; takes &lt;value&gt; per cache flush
- **What it means, what to do:** Average flush latency has been over 500 ms for 15 minutes. Everything that fsyncs on this node (k3s, databases) stalls; consider replacing the disk.

### DiskSmartFailing

- **Severity:** critical
- **For:** `5m`
- **Fires when:** A disk's SMART self-assessment fails, for 5 minutes.
- **Message:** Disk &lt;device&gt; on &lt;instance&gt; reports that it is failing
- **What it means, what to do:** Its SMART self-assessment failed. Make sure backups are current and replace the disk soon: Longhorn keeps replicas on other nodes, but this node's local data is at risk.

### DiskCriticalWarning

- **Severity:** critical
- **For:** `5m`
- **Fires when:** An NVMe disk raises a critical warning (spare space low, too hot, read-only), for 5 minutes.
- **Message:** Disk &lt;device&gt; on &lt;instance&gt; raised an NVMe critical warning
- **What it means, what to do:** Check it with: sudo smartctl -a /dev/&lt;device&gt; on the node.

### DiskSectorsGrowing

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** A disk's count of bad sectors (reallocated, pending, uncorrectable) or media errors grew in the last day.
- **Message:** Disk &lt;device&gt; on &lt;instance&gt; has new bad sectors or media errors
- **What it means, what to do:** Its count of bad sectors or media errors grew in the last day. One-offs happen; if it keeps growing, replace the disk.

### DiskWornOut

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** An SSD has used 90% or more of its rated write endurance.
- **Message:** Disk &lt;device&gt; on &lt;instance&gt; has used &lt;value&gt;% of its rated endurance
- **What it means, what to do:** SSDs wear out with writes. Plan its replacement.

### DiskHot

- **Severity:** warning
- **For:** `30m`
- **Fires when:** A disk is over 60°C, for 30 minutes.
- **Message:** Disk &lt;device&gt; on &lt;instance&gt; is at &lt;value&gt;°C
- **What it means, what to do:** Over 60°C for 30 minutes: check the machine's airflow. Heat shortens a disk's life and can throttle it.

### ZfsPoolUnhealthy

- **Severity:** critical
- **For:** `5m`
- **Fires when:** The NAS's ZFS pool is in any state but online, for 5 minutes.
- **Message:** ZFS pool &lt;zpool&gt; on &lt;instance&gt; is &lt;state&gt;
- **What it means, what to do:** A disk is missing or failing. Check: sudo zpool status &lt;zpool&gt; on the node, then replace the disk (docs: NAS).

### DiskHealthUnknown

- **Severity:** warning
- **For:** `30m`
- **Fires when:** Prometheus can't scrape a node's smartctl exporter, for 30 minutes.
- **Message:** Disk health of &lt;instance&gt; is unknown
- **What it means, what to do:** Prometheus can't reach the node's smartctl exporter. Check: systemctl status prometheus-smartctl-exporter on the node.

## Backups

`nixlab.backups` (in `modules/core/monitoring/rules.nix`), loaded on Kubernetes. With [backups](./backups.md): Longhorn's scheduled backups and the off-site copy (`backups.enable`, `backups.offsite`), [per-app backups](./backups.md#per-app-backups) (`backups.apps`), the master's nightly backup maintenance ([Knowing backups work](./backups.md#knowing-backups-work)) and the control plane's snapshots off-site ([etcd snapshots](./backups.md#the-control-plane-etcd-snapshots), `backups.etcd`). An alert whose data isn't there (that kind of backup is off) never fires.

### BackupNotRecent

- **Severity:** critical
- **For:** `30m`
- **Fires when:** The Longhorn backup job (backup-daily) or the off-site copy (backup-offsite-copy) last succeeded over 26 hours ago, for 30 minutes.
- **Message:** &lt;cronjob&gt; hasn't succeeded for &lt;value&gt;
- **What it means, what to do:** The last successful run of &lt;namespace&gt;/&lt;cronjob&gt; is more than 26 hours old. Check: kubectl -n &lt;namespace&gt; get jobs

### BackupNeverSucceeded

- **Severity:** critical
- **For:** `30m`
- **Fires when:** One of those CronJobs has existed for over 26 hours without a successful run, for 30 minutes.
- **Message:** &lt;cronjob&gt; has existed for over a day without a successful run
- **What it means, what to do:** None of its runs worked yet, so there's no backup of that kind at all. Its runs say why: kubectl get jobs -A | grep backup-, then kubectl -n &lt;namespace&gt; logs job/&lt;job&gt;. Often the backup target or its keys (docs/backups.md, "Setting it up").

### LonghornBackupFailed

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** A Longhorn backup is in state Error.
- **Message:** Longhorn backup &lt;backup&gt; of volume &lt;volume&gt; is in state Error
- **What it means, what to do:** That backup didn't complete; the volume's other backups are unaffected and its next scheduled one tries again. Why: the backup's error in the Longhorn UI (often the backup target unreachable or full).

### AppBackupOutOfSync

- **Severity:** critical
- **For:** `1h`
- **Fires when:** A per-app backup (a VolSync ReplicationSource) is out of sync, for an hour.
- **Message:** The per-app backup of &lt;obj_namespace&gt;/&lt;obj_name&gt; is out of date
- **What it means, what to do:** Its last scheduled backup failed or didn't finish in time. Check: kubectl -n &lt;obj_namespace&gt; describe replicationsource &lt;obj_name&gt;

### BackupRepositoryCheckFailed

- **Severity:** critical
- **For:** none: it fires as soon as it matches
- **Fires when:** The nightly restic check of a backup repository fails.
- **Message:** restic check found a problem in the backup repository &lt;repository&gt;
- **What it means, what to do:** Its backups may not restore. On &lt;instance&gt;: journalctl -u nixlab-backup-maintenance (docs/backups.md, "Knowing backups work").

### BackupPruneFailed

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** The nightly prune of a backup repository fails.
- **Message:** Old backups of &lt;repository&gt; couldn't be pruned
- **What it means, what to do:** backups.appendOnly prunes from the master, with the prune key: is it set and allowed to delete? journalctl -u nixlab-backup-maintenance on &lt;instance&gt;.

### BackupSnapshotsDropped

- **Severity:** critical
- **For:** none: it fires as soon as it matches
- **Fires when:** A backup repository has under half the snapshots it had at most in the last 3 days.
- **Message:** The backup repository &lt;repository&gt; lost over half its snapshots (&lt;value&gt; left)
- **What it means, what to do:** Retention doesn't do that: check who can delete from the bucket, and restore lost versions from Object Lock (docs/backups.md).

### BackupOffsiteShrunk

- **Severity:** critical
- **For:** none: it fires as soon as it matches
- **Fires when:** The off-site copy has under half the objects it had at most in the last 3 days.
- **Message:** The off-site backup copy lost over half its objects (&lt;value&gt; left)
- **What it means, what to do:** Retention doesn't do that: check who can delete from the bucket, and restore lost versions from Object Lock (docs/backups.md).

### BackupMaintenanceFailed

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** The master's nightly backup maintenance fails.
- **Message:** The backup maintenance on &lt;instance&gt; failed (journalctl -u nixlab-backup-maintenance)
- **What it means, what to do:** Until it works again, nothing checks the backup repositories, prunes them or counts their snapshots. Why: journalctl -u nixlab-backup-maintenance on the node (docs/backups.md, "Knowing backups work").

### BackupMaintenanceNotRecent

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** The master's backup maintenance hasn't run for over 2 days.
- **Message:** The backup maintenance on &lt;instance&gt; hasn't run for &lt;value&gt; (systemctl list-timers nixlab-backup-maintenance)
- **What it means, what to do:** Its timer isn't firing (the node off, or the timer gone): systemctl list-timers nixlab-backup-maintenance on the node. Meanwhile nothing checks the backup repositories.

### EtcdSnapshotOffsiteNotRecent

- **Severity:** critical
- **For:** `2h`
- **Fires when:** The newest etcd snapshot in S3 is over 26 hours old, there's none, or the bucket can't be listed, for 2 hours.
- **Message:** No recent etcd snapshot off-site (&lt;instance&gt;)
- **What it means, what to do:** The newest snapshot of the control plane in S3 is over 26 hours old, there's none, or the bucket can't be listed. Check: journalctl -u k3s | grep -i s3; sudo k3s etcd-snapshot ls.

## Storage

`nixlab.storage` (in `modules/core/monitoring/rules.nix`), loaded on Kubernetes. Longhorn's volumes and disks (`storage.enable`) and its gated updates (`storage.longhorn.autoUpdate`, [Longhorn upgrades](./services.md#longhorn-upgrades)), and a volume the render moves to another storage class.

### LonghornVolumeDegraded

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A Longhorn volume has fewer healthy replicas than configured, for 15 minutes.
- **Message:** Longhorn volume &lt;volume&gt; (&lt;pvc_namespace&gt;/&lt;pvc&gt;) is degraded
- **What it means, what to do:** It has fewer healthy replicas than configured. Longhorn rebuilds them if a node has room; check the Longhorn UI.

### LonghornVolumeFaulted

- **Severity:** critical
- **For:** `2m`
- **Fires when:** A Longhorn volume has no healthy replica, for 2 minutes.
- **Message:** Longhorn volume &lt;volume&gt; (&lt;pvc_namespace&gt;/&lt;pvc&gt;) is faulted: no healthy replica
- **What it means, what to do:** Its app can't read or write its data. Longhorn tries to salvage it from its replicas by itself: check the volume in the Longhorn UI. If none can be used, restore it from a backup (docs/backups.md, "Restoring").

### LonghornDiskAlmostFull

- **Severity:** warning
- **For:** `30m`
- **Fires when:** A node's Longhorn disk is over 85% full, for 30 minutes.
- **Message:** Longhorn disk on &lt;node&gt; is &lt;value&gt; full
- **What it means, what to do:** Longhorn stops placing replicas on a disk that's too full, so volumes can't grow or rebuild there. Free space (volumes left by removed apps: OrphanedVolume), add a disk, or move replicas off it in the Longhorn UI.

### VolumeStorageClassChanged

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A volume is on another storage class than the render gives it, for 15 minutes.
- **Message:** Volume &lt;pvc_namespace&gt;/&lt;pvc&gt; is on &lt;have&gt;, the render says &lt;want&gt;: its app can't sync
- **What it means, what to do:** Kubernetes can't change a volume's storage class (storage.enable changed?), so the GitOps controller retries forever. *If backed_up is true:* Move it: nixlab restore --storage-class &lt;want&gt; &lt;pvc_namespace&gt;/&lt;pvc&gt; (it backs it up with its apps stopped, recreates it on &lt;want&gt; and restores it). *Otherwise:* It has no per-app backups to move it with: turn them on for it (backups.apps), wait for its first backup, then: nixlab restore --storage-class &lt;want&gt; &lt;pvc_namespace&gt;/&lt;pvc&gt;. If its data doesn't matter, delete it instead, to be created anew. See docs/backups.md, "Changing a volume's storage class".

### LonghornUpdateHeld

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** The master's gated Longhorn sync has held a new Longhorn render back for a day.
- **Message:** A Longhorn update has waited for a day on &lt;instance&gt; (&lt;reason&gt;)
- **What it means, what to do:** *If reason is minor-skip:* The render is more than one minor version ahead of the running Longhorn, which upgrades one minor version at a time: bump the Longhorn chart one minor version at a time (pins/charts/longhorn, or hold it in your chartsDir). *If reason is major:* The render changes Longhorn's major version: read Longhorn's upgrade notes, then sync it by hand. *If reason is downgrade:* The render has an older Longhorn than the one running, and Longhorn can't be downgraded: put the chart back to the running version or newer. *If reason is volumes-degraded:* Not every volume is healthy: Longhorn updates wait for them (LonghornVolumeDegraded, the Longhorn UI). *If reason is rebuilding:* Replicas are rebuilding: Longhorn updates wait for them to finish. *If reason is engine-upgrade:* An engine upgrade is running: Longhorn updates wait for it to finish. *Otherwise:* cat /var/lib/nixlab-longhorn-update/status on the master says why. It applies by itself once that's resolved (journalctl -u nixlab-longhorn-update).

### LonghornUpdateFailed

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** Applying a new Longhorn render failed.
- **Message:** Applying a Longhorn update failed on &lt;instance&gt; (&lt;reason&gt;)
- **What it means, what to do:** It isn't tried again for the same render. Look at the Longhorn app (kubectl -n argocd get application longhorn, or flux get kustomization longhorn) and journalctl -u nixlab-longhorn-update; once fixed, sync it by hand, or push a new render.

## Certificates

`nixlab.certificates` (in `modules/core/monitoring/rules.nix`), loaded on Kubernetes. cert-manager's certificates: the gateway's HTTPS.

### CertificateExpiringSoon

- **Severity:** warning
- **For:** `1h`
- **Fires when:** A certificate expires in under 14 days, for an hour.
- **Message:** Certificate &lt;namespace&gt;/&lt;name&gt; expires in &lt;value&gt;
- **What it means, what to do:** cert-manager renews 30 days ahead, so renewing it keeps failing. Why: kubectl -n &lt;namespace&gt; describe certificate &lt;name&gt;, then its CertificateRequest (and, from Let's Encrypt, its Order and Challenge).

### CertificateNotReady

- **Severity:** warning
- **For:** `1h`
- **Fires when:** A certificate isn't Ready, for an hour.
- **Message:** Certificate &lt;namespace&gt;/&lt;name&gt; isn't ready
- **What it means, what to do:** It isn't issued (or renewed), so its hosts serve an old certificate or none. Why: kubectl -n &lt;namespace&gt; describe certificate &lt;name&gt;, then its CertificateRequest (and, from Let's Encrypt, its Order and Challenge).

## GitOps

`nixlab.gitops` (in `modules/core/monitoring/rules.nix`), loaded on Kubernetes. The GitOps controller in use's only (`gitops.engine`): the `Argo*` alerts with Argo CD, `FluxNotReady` with Flux. Longhorn waits for a safe moment to sync on purpose, so its being OutOfSync (or suspended, with Flux) is left out: see `LonghornUpdateHeld`.

### ArgoAppDegraded

- **Severity:** warning
- **For:** `15m`
- **Fires when:** An Argo CD app is Degraded or Missing, for 15 minutes.
- **Message:** Argo CD app &lt;name&gt; is &lt;health_status&gt;
- **What it means, what to do:** Something it deploys isn't healthy (a pod crash-looping, a rollout stuck) or doesn't exist. Which: kubectl -n argocd get application &lt;name&gt; -o yaml (status.resources), then that resource's events and logs (docs/troubleshooting.md).

### ArgoAppOutOfSync

- **Severity:** warning
- **For:** `30m`
- **Fires when:** An Argo CD app (but Longhorn) is OutOfSync, for 30 minutes.
- **Message:** Argo CD app &lt;name&gt; has been OutOfSync for 30 minutes
- **What it means, what to do:** What's in git isn't applied: its sync fails, or hasn't started. Why: kubectl -n argocd get application &lt;name&gt; -o jsonpath='{.status.operationState.message}' (ArgoAppSyncFailed comes with it once Argo CD gives up; docs/troubleshooting.md).

### ArgoAppSyncUnknown

- **Severity:** warning
- **For:** `30m`
- **Fires when:** Argo CD can't tell whether an app is in sync, for 30 minutes.
- **Message:** Argo CD can't tell whether app &lt;name&gt; is in sync (a comparison error?)
- **What it means, what to do:** It can't compare the app with git: a manifest that doesn't render, or a repository it can't read. The error: kubectl -n argocd get application &lt;name&gt; -o jsonpath='{.status.conditions}' (docs/troubleshooting.md).

### ArgoAppProgressingTooLong

- **Severity:** warning
- **For:** `1h`
- **Fires when:** An Argo CD app is Progressing, for an hour.
- **Message:** Argo CD app &lt;name&gt; has been Progressing for an hour
- **What it means, what to do:** Something it deploys never becomes ready: pods that don't start, a volume that never binds. In its namespace: kubectl -n &lt;namespace&gt; get pods,pvc, then the stuck one's events (kubectl describe).

### ArgoAppSyncFailed

- **Severity:** warning
- **For:** `5m`
- **Fires when:** Argo CD's last sync of an app ended Failed or Error (out of retries, or stopped after 2 hours), for 5 minutes.
- **Message:** Argo CD gave up syncing app &lt;name&gt; (&lt;phase&gt;)
- **What it means, what to do:** Its last sync failed after its retries, or ran too long and was stopped. Why: kubectl -n argocd get application &lt;name&gt; -o jsonpath='{.status.operationState.message}'. Fix it and push (a new commit syncs again), or sync it by hand (docs/troubleshooting.md).

### ArgoAppSyncRunningTooLong

- **Severity:** warning
- **For:** `30m`
- **Fires when:** An Argo CD sync of an app is still running after 30 minutes.
- **Message:** Argo CD has been syncing app &lt;name&gt; for 30 minutes
- **What it means, what to do:** Later commits wait for it. Argo CD stops it after 2 hours (then ArgoAppSyncFailed). What it waits for: kubectl -n argocd get application &lt;name&gt; -o jsonpath='{.status.operationState.message}' (docs/troubleshooting.md).

### FluxNotReady

- **Severity:** warning
- **For:** `15m`
- **Fires when:** With Flux: a Kustomization or the GitRepository (not suspended) isn't Ready, for 15 minutes.
- **Message:** Flux &lt;customresource_kind&gt; &lt;name&gt; isn't ready
- **What it means, what to do:** An app that doesn't apply or come up healthy, or git that can't be read. Why: flux get kustomizations (or flux get sources git), then kubectl -n flux-system describe kustomization &lt;name&gt; (docs/troubleshooting.md).

## Upgrades

`nixlab.upgrades` (in `modules/core/monitoring/rules.nix`), loaded on Kubernetes and without. Every node's nightly upgrade (`autoUpgrade`, [Nightly node upgrades](./updates.md#nightly-node-upgrades)) and the catalog images the nodes build ([A missing catalog image switches the node](./updates.md#a-missing-catalog-image-switches-the-node)).

### NixlabUpgradeFailed

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** A node's last upgrade failed.
- **Message:** The nightly upgrade failed on &lt;instance&gt; (journalctl -u nixos-upgrade)
- **What it means, what to do:** The node keeps running its current system. Why: journalctl -u nixos-upgrade on it (with continuous deploys, a commit that doesn't build counts too: journalctl -u comin). Fix main and the next run picks it up, or run nix run .#upgrade (docs/updates.md).

### NixlabUpgradeNotRunning

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** A node hasn't run its nightly upgrade for 3 days (not with continuous deploys).
- **Message:** &lt;instance&gt; hasn't run its nightly upgrade for 3 days
- **What it means, what to do:** Its upgrade timer isn't firing, or the node was off: systemctl list-timers nixos-upgrade on it.

### NixlabUpgradeHeld

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** A node's nightly upgrade is held because a node before it failed its upgrade.
- **Message:** The nightly upgrade is held on &lt;instance&gt;: a node before it failed its upgrade
- **What it means, what to do:** Later nodes don't upgrade until it succeeds. Fix the failing node (NixlabUpgradeFailed, journalctl -u nixos-upgrade), or upgrade anyway: nixlab upgrade --force.

### NixlabUpgradeSkipped

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** A node skipped its nightly upgrade 3 or more times in a row.
- **Message:** &lt;instance&gt; has skipped its nightly upgrade &lt;value&gt; times in a row
- **What it means, what to do:** It waited too long for the nodes before it (not Ready, still upgrading), or its pods couldn't leave before a reboot. journalctl -u nixos-upgrade says which.

### NixlabImageSwitchFailing

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** A node's switch for a missing catalog image failed 3 or more times in a row.
- **Message:** &lt;instance&gt; failed &lt;value&gt; times in a row to switch for the catalog image &lt;image&gt;
- **What it means, what to do:** A pod on it waits for that image, which the node builds when it switches to main, and its switch fails (journalctl -u nixos-upgrade -u nixlab-image-upgrade). It tries again every hour; fix main (or the node) and it picks it up, or run nix run .#upgrade.

### NixlabCatalogImageMissing

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A pod waits in ErrImageNeverPull, for 15 minutes.
- **Message:** &lt;namespace&gt;/&lt;pod&gt;: its catalog image isn't on its node yet: run nix run .#upgrade (or wait for the nightly upgrade)
- **What it means, what to do:** Its catalog app's NixOS image is built by the nodes when they switch, never pulled, and the node switches by itself within minutes (autoUpgrade.imageSwitch): that switch failed, or is off. Why: journalctl -u nixlab-image-upgrade -u nixos-upgrade on the node (NixlabImageSwitchFailing comes with it); then nix run .#upgrade.

## Native apps

`nixlab.native-apps` (in `modules/core/monitoring/rules.nix`), loaded on Kubernetes and without. Apps running natively as NixOS services ([Without Kubernetes](./without-kubernetes.md)), next to Kubernetes too.

### NixlabNativeAppDown

- **Severity:** critical
- **For:** `5m`
- **Fires when:** A native app's service isn't running, for 5 minutes.
- **Message:** Native app &lt;app&gt; isn't running on &lt;instance&gt; (systemctl status &lt;unit&gt;)
- **What it means, what to do:** Its systemd unit (in the summary) stopped or keeps failing. Why: systemctl status and journalctl -u for that unit on the node.

## Switching an app between Kubernetes and native

`nixlab.handover` (in `modules/core/monitoring/rules.nix`), loaded on Kubernetes. An app moving to the other runtime (`apps.<name>.runtime`) hands its data over. Each alert has a rule per side, told apart by its label `side`: `native` (the node's units) or `kubernetes` (the app's init container, its retire Job).

### NixlabHandoverWaiting

With `side="native"`:

- **Severity:** warning
- **For:** `30m`
- **Fires when:** Natively: an app's takeover has found no data to start from, for 30 minutes.
- **Message:** &lt;app&gt; on &lt;instance&gt; has waited 30 minutes for its data, and doesn't start (&lt;reason&gt;)
- **What it means, what to do:** retire-pending: the other side hasn't handed it over (its retire Job: kubectl -n &lt;namespace&gt; get jobs -l nixlab.dev/handover=retire). marker-unreadable or backups-unreadable: S3 can't be read (reachable? the keys?). backups-without-marker: it has backups but nobody says where its data is: restore them (nixlab-restore), or start it empty with apps.&lt;app&gt;.fresh = true. journalctl -u nixlab-handover-&lt;app&gt; says more. docs: Switching an app between Kubernetes and native.

With `side="kubernetes"`:

- **Severity:** warning
- **For:** `30m`
- **Fires when:** On Kubernetes: an app's takeover Job has waited for its data in its nixlab-handover init container, for 30 minutes.
- **Message:** &lt;namespace&gt;/&lt;pod&gt; (an app's takeover) has waited 30 minutes for its data: the app doesn't start
- **What it means, what to do:** Why: kubectl -n &lt;namespace&gt; logs &lt;pod&gt; -c nixlab-handover (its native node's retire step not done: systemctl status nixlab-handover-retire-&lt;app&gt; there; S3 unreadable; backups but no marker). docs: Switching an app between Kubernetes and native.

### NixlabHandoverStuck

With `side="native"`:

- **Severity:** warning
- **For:** `15m`
- **Fires when:** Natively: a handover step (the takeover or the retire step) fails, for 15 minutes.
- **Message:** The handover &lt;role&gt; of &lt;app&gt; on &lt;instance&gt; keeps failing
- **What it means, what to do:** It's tried again, less and less often, but fails: journalctl -u nixlab-handover-&lt;app&gt; (the takeover: the app doesn't start meanwhile) or -u nixlab-handover-retire-&lt;app&gt; (the retire step). docs: Switching an app between Kubernetes and native.

With `side="kubernetes"`:

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** On Kubernetes: an app's retire or retire.running Job failed.
- **Message:** The handover Job &lt;namespace&gt;/&lt;job_name&gt; failed (the retire step, or its retire.running hook)
- **What it means, what to do:** kubectl -n &lt;namespace&gt; logs job/&lt;job_name&gt;. docs: Switching an app between Kubernetes and native.

### NixlabHandoverConflict

With `side="native"`:

- **Severity:** critical
- **For:** none: it fires as soon as it matches
- **Fires when:** Natively: a takeover finds data handed over from Kubernetes and data of its own.
- **Message:** &lt;app&gt; doesn't start on &lt;instance&gt;: data handed over from Kubernetes, but it has data of its own
- **What it means, what to do:** Nothing was overwritten. Keep this side's data: delete the other side's (or set apps.&lt;name&gt;.fresh); keep the other side's: empty its state here. docs: Switching an app between Kubernetes and native.

With `side="kubernetes"`:

- **Severity:** critical
- **For:** `5m`
- **Fires when:** On Kubernetes: an app's takeover Job's nixlab-handover init container (or a hook's, nixlab-hook-&lt;hook&gt;) is crash-looping, for 5 minutes.
- **Message:** &lt;namespace&gt;/&lt;pod&gt; (an app's takeover) fails (a conflict, the restore, or its takeover.before hook): the app doesn't start
- **What it means, what to do:** kubectl -n &lt;namespace&gt; logs &lt;pod&gt; -c &lt;container&gt; says which. Nothing was overwritten. docs: Switching an app between Kubernetes and native.

## Removed apps

`nixlab.leftovers` (in `modules/core/monitoring/rules-leftovers.nix`), loaded on Kubernetes and without. What a removed app left behind: its volumes, its backups ([After removing an app](./troubleshooting.md#after-removing-an-app), the `cleanup` settings).

### OrphanedVolume

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** A removed app's volume has been left for over a day.
- **Message:** The volume &lt;namespace&gt;/&lt;persistentvolumeclaim&gt; (&lt;size&gt;) is left from &lt;app&gt;, which is gone
- **What it means, what to do:** Its data stays, taking space, until you delete it: kubectl -n &lt;namespace&gt; delete pvc &lt;persistentvolumeclaim&gt;. To keep it: kubectl -n &lt;namespace&gt; annotate pvc &lt;persistentvolumeclaim&gt; nixlab.dev/keep=true. With per-app backups, cleanup.volumes.delete deletes such volumes after a final backup (docs/troubleshooting.md, "After removing an app").

### OrphanedVolumeFinalBackupFailed

- **Severity:** warning
- **For:** none: it fires as soon as it matches
- **Fires when:** The final backup of a removed app's volume, before it's deleted, failed.
- **Message:** The final backup of &lt;namespace&gt;/&lt;persistentvolumeclaim&gt;, a removed app's volume, failed
- **What it means, what to do:** The volume stays until one succeeds (the master tries again every hour). On &lt;instance&gt;: journalctl -u nixlab-leftovers; kubectl -n &lt;namespace&gt; get events (docs/troubleshooting.md, "After removing an app").

### RemovedAppBackups

- **Severity:** info
- **For:** none: it fires as soon as it matches
- **Fires when:** A removed app's per-app backups are kept, the newest cleanup.backups.afterDays old.
- **Message:** The per-app backups &lt;repository&gt; are of an app that's gone
- **What it means, what to do:** No app of your lab has its namespace, and its newest backup is old. Delete them if you don't need them (docs/troubleshooting.md, "After removing an app"), or turn on cleanup.backups.delete.

### RemovedAppLonghornBackups

- **Severity:** info
- **For:** none: it fires as soon as it matches
- **Fires when:** Longhorn's backups of a deleted volume are kept, the newest cleanup.backups.afterDays old.
- **Message:** Longhorn's backups &lt;name&gt; are of a volume that's gone
- **What it means, what to do:** Its volume no longer exists and its newest backup is old. Delete them if you don't need them: nixlab longhorn-prune-backups on a master (docs/troubleshooting.md, "After removing an app"), or turn on cleanup.backups.delete.

## Isolation

`nixlab.isolation` (in `modules/core/monitoring/rules-isolation.nix`), loaded on Kubernetes, with Cilium. With Cilium as the pod network (`network.stack`) and [isolation](./adding-charts.md#apps-are-isolated-from-each-other) on (`networkPolicies.enable`): the connections it refuses, counted by Cilium's agents. (With flannel they're in the node's journal, and `nixlab status` counts them.)

### NetworkPolicyDrops

- **Severity:** warning
- **For:** `15m`
- **Fires when:** Cilium drops packets isolation refuses, at over 3 a minute on a node, for 15 minutes.
- **Message:** Isolation refuses &lt;value&gt; packets a minute on &lt;node&gt;
- **What it means, what to do:** An app on &lt;node&gt; keeps trying to reach something its isolation doesn't allow (or something keeps trying to reach it): usually an app calling another it doesn't name. nixlab status counts the refusals per node; who and where: kubectl -n kube-system exec &lt;the cilium pod on &lt;node&gt;&gt; -- hubble observe --verdict DROPPED. If it should get through, name the app it calls in the caller's calls (apps.&lt;name&gt;.calls), or the caller in the callee's allowFrom; docs: Adding Apps, Isolation.

## Essentials: the alerting pipeline

`essential.pipeline` (in `modules/core/monitoring/rules-essential.nix`), loaded on Kubernetes, the light flavor. Prometheus and Alertmanager themselves, and whether alerts can reach you. The full flavor has kube-prometheus-stack's equivalents.

### Watchdog

- **Severity:** none
- **For:** none: it fires as soon as it matches
- **Fires when:** Always, while Prometheus and Alertmanager work.
- **Message:** Alerting works (feeds the dead man's switch)
- **What it means, what to do:** Not a problem: Alertmanager sends it to the dead man's switch (monitoring.alerts.deadMansSwitch) every minute, never to your channels. When those pings stop, that outside service tells you alerting is down (docs/monitoring.md).

### TargetDown

- **Severity:** warning
- **For:** `10m`
- **Fires when:** Something Prometheus scrapes doesn't answer, for 10 minutes.
- **Message:** &lt;job&gt; on &lt;instance&gt; can't be scraped
- **What it means, what to do:** Its metrics are missing, so the alerts on them can't fire. Prometheus' Targets page says why (is its pod or node up?).

### ScrapeJobMissing

- **Severity:** warning
- **For:** `15m`
- **Fires when:** One of nixlab's scrape jobs finds no target at all, for 15 minutes.
- **Message:** Prometheus finds nothing to scrape for &lt;job&gt; (its alerts can't fire)
- **What it means, what to do:** Usually a chart upgrade renamed a Service or its port. Until it's fixed, that job's alerts can't fire. Prometheus' Service Discovery page shows what it finds.

### AlertmanagerFailedToSendAlerts

- **Severity:** warning
- **For:** `15m`
- **Fires when:** Over 1% of a channel's notifications fail, for 15 minutes.
- **Message:** Alertmanager fails to send &lt;value&gt; of its &lt;integration&gt; notifications
- **What it means, what to do:** A revoked bot token, a dead webhook, SMTP refusing it; the other channels still get alerts. Alertmanager's log says why; set the channel's secret again with nixlab secrets set (docs/monitoring.md, "Notifications").

### PrometheusRuleFailures

- **Severity:** critical
- **For:** `15m`
- **Fires when:** Prometheus failed to evaluate a rule in the last 5 minutes, for 15 minutes.
- **Message:** Prometheus fails to evaluate rules in &lt;rule_group&gt;
- **What it means, what to do:** A rule that doesn't evaluate never fires. Prometheus' Rules page shows the error.

### PrometheusConfigReloadFailed

- **Severity:** warning
- **For:** `10m`
- **Fires when:** Prometheus' last configuration reload failed, for 10 minutes.
- **Message:** Prometheus can't load its new configuration (it keeps the old one)
- **What it means, what to do:** It keeps running with the old configuration. Its log says what's wrong with the new one.

### AlertmanagerConfigReloadFailed

- **Severity:** warning
- **For:** `10m`
- **Fires when:** Alertmanager's last configuration reload failed, for 10 minutes.
- **Message:** Alertmanager can't load its new configuration (it keeps the old one)
- **What it means, what to do:** It keeps running with the old configuration. Its log says what's wrong with the new one.

## Essentials: nodes

`essential.nodes` (in `modules/core/monitoring/rules-essential.nix`), loaded on Kubernetes, the light flavor. Every node's space, memory and systemd units. The full flavor has kube-prometheus-stack's equivalents (`NodeSystemdServiceFailed` for failed units).

### NodeFilesystemAlmostFull

- **Severity:** warning
- **For:** `30m`
- **Fires when:** A node's filesystem has under 10% of its space left, for 30 minutes.
- **Message:** &lt;mountpoint&gt; on &lt;instance&gt; has &lt;value&gt; left
- **What it means, what to do:** Full disks stop databases and k3s. What grew: sudo du -xhd1 &lt;mountpoint&gt; | sort -h on the node; old NixOS generations go with sudo nix-collect-garbage -d.

### NodeMemoryAlmostFull

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A node has under 5% of its memory available, for 15 minutes.
- **Message:** &lt;instance&gt; has &lt;value&gt; of its memory left
- **What it means, what to do:** The kernel soon starts killing processes. What uses it: kubectl top pods -A, or top on the node; set memory limits, or move apps to other nodes.

### NodeSystemdUnitFailed

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A systemd unit on a node is failed, for 15 minutes.
- **Message:** &lt;name&gt; failed on &lt;instance&gt; (systemctl status &lt;name&gt;)
- **What it means, what to do:** A service, or a timer's job (restic backups natively, DDNS, ...). Why: systemctl status and journalctl -u for that unit on the node; once fixed, systemctl reset-failed clears it.

## Essentials: Kubernetes

`essential.kubernetes` (in `modules/core/monitoring/rules-essential.nix`), loaded on Kubernetes, the light flavor. Nodes, pods, Jobs and volumes. The full flavor has kube-prometheus-stack's equivalents, but `KubeJobFailed`: nixlab's, below.

### KubeNodeNotReady

- **Severity:** critical
- **For:** `15m`
- **Fires when:** A Kubernetes node isn't Ready, for 15 minutes.
- **Message:** Node &lt;node&gt; isn't Ready
- **What it means, what to do:** Kubernetes moves its pods to other nodes. Is it on and reachable? On it: systemctl status k3s, journalctl -u k3s.

### KubePodCrashLooping

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A container is in CrashLoopBackOff, for 15 minutes.
- **Message:** &lt;namespace&gt;/&lt;pod&gt; (&lt;container&gt;) is crash-looping
- **What it means, what to do:** It keeps exiting soon after it starts. Why: kubectl -n &lt;namespace&gt; logs &lt;pod&gt; -c &lt;container&gt; --previous.

### KubeJobFailed

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A Job failed, unless a later run of its CronJob succeeded, for 15 minutes.
- **Message:** Job &lt;namespace&gt;/&lt;job_name&gt; failed
- **What it means, what to do:** Why: kubectl -n &lt;namespace&gt; logs job/&lt;job&gt;. Once fixed, deleting the failed Job clears it: kubectl -n &lt;namespace&gt; delete job &lt;job&gt;.

### KubePersistentVolumeAlmostFull

- **Severity:** warning
- **For:** `30m`
- **Fires when:** A volume has under 10% of its space left, for 30 minutes.
- **Message:** Volume &lt;namespace&gt;/&lt;persistentvolumeclaim&gt; has &lt;value&gt; left
- **What it means, what to do:** Its app fails once it's full. Free space in the app, or give the volume more room (Longhorn volumes can grow).

## Full flavor: Jobs

`nixlab.jobs` (in `modules/core/monitoring/kubernetes.nix`), loaded on Kubernetes, the full flavor. Replaces kube-prometheus-stack's `KubeJobFailed`, which keeps firing for a scheduled job's failed run after a later run succeeded.

### KubeJobFailed

The same rule as [KubeJobFailed](#kubejobfailed) above.

## Without Kubernetes: nodes

`nixlab.nodes` (in `modules/core/monitoring/native.nix`), loaded without Kubernetes. The nodes' own health when there's no cluster (the cluster has the essentials, or kube-prometheus-stack's rules, for these).

### NodeDown

- **Severity:** critical
- **For:** `5m`
- **Fires when:** Prometheus can't scrape a node's node-exporter, for 5 minutes.
- **Message:** &lt;instance&gt; isn't answering (is it on?)
- **What it means, what to do:** The node is off or unreachable, or node-exporter stopped. Is it on? On it: systemctl status prometheus-node-exporter.

### NodeFilesystemAlmostFull

- **Severity:** warning
- **For:** `15m`
- **Fires when:** A node's filesystem is over 90% full, for 15 minutes.
- **Message:** &lt;instance&gt;: &lt;mountpoint&gt; is over 90% full
- **What it means, what to do:** Full disks stop databases and k3s. What grew: sudo du -xhd1 &lt;mountpoint&gt; | sort -h on the node; old NixOS generations go with sudo nix-collect-garbage -d.

### NodeSystemdUnitFailed

The same rule as [NodeSystemdUnitFailed](#nodesystemdunitfailed) above.

### Watchdog

- **Severity:** none
- **For:** none: it fires as soon as it matches
- **Fires when:** Always, while Prometheus and Alertmanager work.
- **Message:** The alerting pipeline works
- **What it means, what to do:** Not a problem: Alertmanager sends it to the dead man's switch (monitoring.alerts.deadMansSwitch) every minute, never to your channels. When those pings stop, that outside service tells you alerting is down (docs/monitoring.md).
