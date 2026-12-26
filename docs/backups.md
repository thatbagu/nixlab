# Backups & Restore

Your cluster's *configuration* is already safe: it is all in git (NixOS, the Kubernetes manifests) and SOPS (secrets). What needs backing up is the *data* on Longhorn volumes: your [apps'](./glossary.md#app) files and databases, WireGuard and Pi-hole state.

Backups are off by default. With `backups.enable = true`, nixlab sets up:

- **Volume backups.** Longhorn backs up every volume to your backup target on a schedule (`backups.schedule`, daily at 02:00 in the [nodes'](./glossary.md#node) time zone by default, before the nightly upgrades' reboot window, 03:00–06:00) and keeps the last `backups.retain` backups of each. Backups are incremental: only changed blocks are uploaded. New volumes are covered automatically.
- **Database dumps.** Every night (`backups.dumpSchedule`, 01:30 in the nodes' time zone) a job runs `pg_dump` of each [`nixlab.database`](./app-modules.md) onto a volume of its own (`<name>-dumps`; the last 7 dumps kept), so the next volume backup includes it. A dump restores cleanly; a copy of a live database volume is only crash-consistent. Each dump is checked with `pg_restore --list` before it's kept, and a failed dump job alerts (`KubeJobFailed`, with monitoring on).
- **Off-site copy** (optional, with an NFS target): every night (`backups.offsite.schedule`) the whole backup store is mirrored to S3.
- **The control plane** (with an S3 target and etcd, i.e. any profile but `single`): k3s' etcd snapshots go to the same bucket every 6 hours ([below](#the-control-plane-etcd-snapshots)), so a lost master disk is a restore, not a new cluster.
- **A nightly check** on the master: `restic check` of every repository, and a count of what's off-site, with alerts ([Knowing backups work](#knowing-backups-work)).

To make the backups something the cluster itself can't delete (ransomware, a compromised app, a mistake), see [Backups the cluster can't delete](#backups-the-cluster-cant-delete).

**Per-app backups** (`backups.apps`, below) work alongside them, or alone: they back each app up on its own and restore one app at a time, on any storage, a single machine included.


Unlike a Proxmox or VM snapshot, these back up **each app's data**, not the whole machine: the machine itself is rebuilt from your repo, so there's nothing else worth keeping. Coming from Proxmox Backup Server: PBS backs up whole VMs and LXC containers as units; nixlab's per-app backups back up each app's own data to restic/S3 instead, one app at a time — keep PBS, if you like, for the hypervisor layer underneath a nixlab VM ([Coming From Proxmox](./coming-from-proxmox.md#running-nixlab-itself-as-a-proxmox-vm-during-the-move)).

## Choosing a target

| Setup | `target` | `offsite` | Notes |
|---|---|---|---|
| Cloud only | `s3://bucket@region/` | off | Simplest off-site setup. Restores download from the cloud. |
| NAS only | `nfs://nas:/export` | off | Fast restores, but a fire or theft at home takes the backups too. |
| **NAS + cloud** | `nfs://nas:/export` | `s3://bucket@region/longhorn` | The 3-2-1 setup: fast local restores plus an off-site copy. |

Any S3-compatible service works: AWS S3, Backblaze B2, Cloudflare R2, Wasabi, MinIO. For anything but AWS set the endpoint (`backups.s3Endpoint`, or `backups.offsite.s3Endpoint` for the off-site copy), e.g. `https://s3.eu-central-003.backblazeb2.com`. Region is part of the URL; for R2 use `auto`.

### S3 providers

| Provider | `target` | `s3Endpoint` | Notes |
|---|---|---|---|
| Cloudflare R2 | `s3://<bucket>@auto/longhorn` | `https://<account-id>.r2.cloudflarestorage.com` | No download fees, 10 GB free. Use the Standard storage class: Infrequent Access has a 30-day minimum, and Longhorn deletes old backup blocks sooner. The keys come from an **R2 API token** (R2 → Manage R2 API tokens) scoped to the bucket, not from the DNS token cert-manager uses. |
| Backblaze B2 | `s3://<bucket>@<region>/longhorn` | `https://s3.<region>.backblazeb2.com` | Cheapest storage, downloads free up to 3× what you store. A delete only hides a file (an old version): set the bucket's lifecycle to delete hidden versions after a few days (`daysFromHidingToDeleting`), or after `backups.immutable.days` with [Object Lock](#object-lock-per-provider). |
| AWS S3 | `s3://<bucket>@<region>/longhorn` | (empty) | Downloads (restores) cost egress. |
| Google Cloud Storage | `s3://<bucket>@<region>/longhorn` | `https://storage.googleapis.com` | Use an HMAC key for a service account. Restores cost egress; colder classes have minimum storage durations. |

**What it costs:** roughly your data's size plus `retain` days of changes. Backups are incremental (only changed 2 MB blocks are uploaded) and compressed. Uploads are a handful of requests per night, within every provider's free requests.

## Setting it up

1. **Create the destination.**
   - S3: create a bucket and an access key limited to that bucket (read, write, list, delete). Better: turn on Object Lock when you create the bucket, and give the cluster a key that can't delete ([Backups the cluster can't delete](#backups-the-cluster-cant-delete)).
   - NFS: export a share writable by the nodes (e.g. `/volume1/backups`). The nodes already have the NFS client.

2. **Add the S3 keys** (S3 target or off-site copy only), once `backups` is on in `vars.nix`:

   ```bash
   nixlab secrets sync   # asks for backup_s3_access_key_id and backup_s3_secret_access_key
   ```

3. **Configure** `backups` in `vars.nix`:

   ```nix
   # vars.nix
   backups = {
     enable = true;
     target = "s3://my-homelab-backups@eu-central-003/";
     s3Endpoint = "https://s3.eu-central-003.backblazeb2.com";
   };
   ```

4. **Commit and push** (the `backup-s3` Secret comes with it):

   ```bash
   git commit -am "enable backups" && git push
   ```

5. **Check it works.** The backup target should become available within a minute or two:

   ```bash
   kubectl -n longhorn-system get backuptarget default   # AVAILABLE: true
   ```

   Then either wait for the first scheduled run or take one now from the Longhorn UI (Volume → Create Backup). With a `nixlab.database`, check its dump job too:

   ```bash
   kubectl -n myapp create job --from=cronjob/myapp-db-dump dump-now
   kubectl -n myapp logs job/dump-now   # "wrote /dumps/app-....dump (…)"
   kubectl -n myapp delete job dump-now
   ```

The Longhorn UI (`https://longhorn.<domain>`: [who reaches it](./services.md#the-platforms-web-uis)) shows every volume's backups under **Backup**.

## Restoring

**Do a test restore once** after setting backups up. A backup you've never restored is a guess.

### A volume (e.g. after a disk failure)

1. Stop the workload that uses the volume, e.g. Jellyfin: in Argo CD disable auto-sync for the app, then `kubectl -n jellyfin scale deploy/jellyfin --replicas=0`.
2. In the Longhorn UI: **Backup** → pick the volume → pick a backup → **Restore**. Name the new volume, e.g. `jellyfin-restored`, and wait until it's restored.
3. Point the PVC at it: on the restored volume choose **Create PV/PVC** with the original PVC name and namespace (delete the old, broken PVC first).
4. Scale the workload back up and re-enable auto-sync.

To restore into a fresh cluster, configure the same backup target first; Longhorn lists the existing backups once it's available.

### A `nixlab.database` from a dump

The same for your apps' databases (`nixlab.database`), from your machine:

```bash
nixlab restore --db myapp/myapp-db     # <namespace>/<database name>: its newest dump
```

(A given older dump: on a master, `sudo nixlab restore-db myapp/myapp-db app-20261119T013000Z.dump`.)

It stops the apps reading the database's Secret (pausing Argo CD or Flux for them), restores the dump with `pg_restore --clean` as the database's own user, and starts them again. The dumps on the volume go back 7 nights; for an older one, restore the app first (`nixlab restore --as-of <time> myapp`, its dumps with it). It needs [per-app backups](#per-app-backups). Without them (Longhorn's backups only), by hand: restore the `<name>-dumps` volume, stop the app, then run `pg_restore --clean --if-exists --no-owner -d <database>` on a dump from a pod that mounts it, with `PGHOST=<name>` and the user and password from the database's Secret.

### Nextcloud's database

The catalog's Nextcloud keeps its database inside the app and dumps it hourly (its live files aren't backed up): it's restored from that dump by itself when it comes back without its database, or with one that isn't the dumps' (into a new cluster). To go back to a dump on purpose: `nixlab restore --db nextcloud` ([Nextcloud: backups](./nextcloud.md#backups-and-restoring)).

## Knowing backups work

With [monitoring](./monitoring.md) on, you're alerted when a backup job fails, hasn't succeeded for 26 hours, or a Longhorn backup ends in Error. Per-app backups alert too (`AppBackupOutOfSync`): a volume whose last scheduled backup failed or didn't finish in time. Without it, check `kubectl -n longhorn-system get backups.longhorn.io` now and then.

Every night (`backups.maintenance.schedule`, 07:00 in the nodes' time zone, after the backups and the upgrades' reboot window) the primary master checks what's in the bucket, independently of what the cluster reports. `nixlab-backup-maintenance` (a systemd service; `sudo systemctl start nixlab-backup-maintenance` runs it now):

1. lists every restic repository under `<target>/volsync/` (per-app backups, [native](./glossary.md#native) apps' too), and for each: prunes it with `backups.apps.retain` (only with [`appendOnly`](#append-only-keys)), counts its snapshots, and runs `restic check` (the repository's structure and index: what a restore needs);
2. with an off-site copy: mirrors the store's deletions (only with `appendOnly`), and counts the objects off-site;
3. writes the results for node-exporter (`/var/lib/nixlab-metrics/backup-maintenance.prom`).

| Alert | When |
|---|---|
| `BackupRepositoryCheckFailed` | `restic check` found a problem in a repository: its backups may not restore. |
| `BackupSnapshotsDropped` | A repository has fewer than half the snapshots it had in the last 3 days. Retention keeps about as many every night, so this is something deleting backups. |
| `BackupOffsiteShrunk` | The same for the off-site copy's objects. |
| `BackupPruneFailed` | With `appendOnly`: the master couldn't prune (its key missing, or not allowed to delete). |
| `BackupMaintenanceFailed`, `BackupMaintenanceNotRecent` | The run failed, or didn't run for two days. |
| `EtcdSnapshotOffsiteNotRecent` | The newest etcd snapshot in the bucket is over 26 hours old, there's none, or the bucket can't be listed (checked hourly, `nixlab-etcd-snapshot-metrics`). |

`restic check` reads the repository's metadata, not every data file: a damaged data file shows up at a restore, which is what [the drill](#a-restore-drill) is for. For a full read now and then: `sudo -E restic -r <repository> check --read-data-subset=10%` on the master, with the keys of `/run/secrets/rendered/nixlab-backup-s3.env`.

### A restore drill

Worth doing once after setting up, and now and then afterwards. It proves the whole chain (credentials, uploads, restores) without touching your apps:

1. Make a scratch volume with known data, and record its checksums:
   ```bash
   kubectl create namespace backup-test
   # a 1Gi PVC with storageClassName: longhorn, and a pod that writes files to it
   # and records `sha256sum` of them on the volume
   ```
2. Back it up: create a Longhorn `Snapshot` of its volume, then a `Backup` of that snapshot (`kubectl -n longhorn-system get backups.longhorn.io` shows it reach `Completed`), or use the Longhorn UI.
3. Restore it: a StorageClass with `provisioner: driver.longhorn.io` and `parameters.fromBackup` set to the backup's `status.url`, a PVC of that class, and a pod that runs `sha256sum -c` on it.
4. Restore the newest dump of a database into a scratch database (`CREATE DATABASE restore_test`, then `pg_restore --no-owner -d restore_test`), compare the table count with the live database, and drop it.
5. Clean up: delete the namespace, the StorageClass, the test `Backup`, and its `BackupVolume` (which deletes it from the target).

**Backups you take by hand** (like step 2, or before a risky change) aren't part of the nightly job, so its `retain` rotation never deletes them. Delete them yourself once newer nightly backups exist.

### Backups of volumes that no longer exist

Longhorn never deletes the backups of a deleted volume: one you deleted after removing an app (with Argo CD, turning an app off keeps its volumes), or every volume of a cluster rebuilt with `--new-cluster`. They stay in your backup target, costing storage. On a master:

```bash
sudo nixlab longhorn-prune-backups
```

It lists them and deletes them once you confirm. Ones whose last backup is newer than 7 days stay (`--older-than <days>`), so a rebuild's old backups are kept while you check the new cluster.

A removed app's backups (Longhorn's and its per-app repositories) are listed by the `RemovedAppBackups` and `RemovedAppLonghornBackups` alerts once their newest backup is 30 days old, and `cleanup.backups.delete = true` has the master delete them: see [After removing an app](./troubleshooting.md#after-removing-an-app).

## Per-app backups

Longhorn's backups restore a **volume**: fine after a disk failure, heavy-handed for "I deleted a file yesterday". Per-app backups ([VolSync](https://volsync.readthedocs.io) with [restic](https://restic.net)) back up each app's volumes on their own, and restore **one app** to any backup, without touching the others. They need no Longhorn, so they're also how a [single node](./single-node.md) gets backups.

What's covered: every volume of a `nixlab.webApp` (`storage = ...`) or a `nixlab.chartApp` (`backupClaims`), each `nixlab.database`'s dumps (not its live files), the catalog apps' state but what they keep out (Nextcloud's live database: its dumps are covered), nixlab's own apps' volumes (Pi-hole, the VPN), and any you list. Each gets its own restic repository under `<target>/volsync/` on your S3 target (`<namespace>-<claim>`): encrypted, deduplicated, incremental.

VolSync keeps a restic cache per volume (1Gi). On Longhorn the caches use their own class, `longhorn-nobackup`, so Longhorn's nightly backups skip them: a lost cache is rebuilt from the repository. Caches made before that class came stay in Longhorn's backups until you delete them (`kubectl get pvc -A | grep -- -cache` lists them; delete one between two backups and VolSync makes a new one at the next). Prometheus' volume (with monitoring on) is still in Longhorn's backups: its history is worth keeping.

**Native apps** (`nixlab.app` with `runtime = "native"`) are backed up with restic on their node, on the same schedule (in UTC: a schedule other than `M H * * *`, `M H * * D` or steps like `*/30 * * * *` is refused, as a systemd timer can't express it) and retention, into the **same repositories as on Kubernetes**: one per `state` path, named after its volume there (`<namespace>-<name>-<path as name>`: `/var/lib/whoami` natively, `/data` on Kubernetes through a [catalog entry's](./glossary.md#catalog-entry) `stateMap`, is `whoami-whoami-data` either way). Each snapshot holds the path's contents at its root, as VolSync's, so either [runtime](./glossary.md#runtime) restores the other's backups, and an app that [switches runtime](./catalog-entries.md#switching-an-app-between-kubernetes-and-native) takes its data along through them. `systemctl status nixlab-backup-<app>` shows the last run; `restic-nixlab-<app>-<path as name> snapshots` (as root, on the node) lists a path's backups. The app **stops while it's backed up** (and its old backups are pruned), usually a minute or less, so its files, a database's included, are copied at rest; it starts again afterwards, also when the backup fails. An app with `stateOn = "nas"` isn't backed up: the NAS's snapshots keep its data.

```nix
# vars.nix
backups = {
  target = "s3://homelab-backup@auto/longhorn"; # the S3 target (or offsite.target)
  s3Endpoint = "https://<account-id>.r2.cloudflarestorage.com";
  apps = {
    enable = true;
    schedule = "15 2 * * *"; # UTC (unlike the others)
    retain = {
      within = "7d";
      daily = 7;
      weekly = 4;
      monthly = 6;
    };
    volumes = [ "myns/my-claim" ]; # optional: volumes of apps that aren't webApps
  };
};
```

They need the S3 keys (`backup_s3_access_key_id`, `backup_s3_secret_access_key`, as for Longhorn's S3 backups) and a password for the repositories, `backup_restic_password`. `nixlab secrets sync` generates the password and asks for the keys.

**Keep a copy of your age key somewhere safe:** without it (or the password it protects), these backups can't be read.

On Longhorn, VolSync backs up a clone of the volume (crash-consistent). On k3s' local storage it reads the volume itself while the app runs: fine for files, not for a live database, which is why databases (each `nixlab.database`, the catalog's Nextcloud's) are backed up through their dumps, on any storage.

### Restoring one app

From your machine, wherever the app runs:

```bash
nixlab restore jellyfin                                  # its latest backup
nixlab restore --as-of 2026-11-10T08:00:00Z jellyfin     # the last before that time
```

It asks you to confirm, then, for each of its volumes (natively: each of its backed-up paths, the app stopped meanwhile):
1. stops the apps using the volume (the Deployments and StatefulSets whose pods mount it, a StatefulSet's `volumeClaimTemplates` volumes included, like a [chart's](./glossary.md#chart) `data-gitea-0`), pausing Argo CD or Flux for them so they don't start them again;
2. replaces the volume's contents with the backup's: files written since are deleted;
3. starts the apps again (and resumes Argo CD or Flux). They also restart if the restore fails.

Databases come back from their dumps: restore the app, then `nixlab restore --db <namespace>/<name>` ([above](#a-nixlabdatabase-from-a-dump)); Nextcloud, see [above](#nextclouds-database).

### Changing a volume's storage class

Volumes are on Longhorn with `storage.enable`, on k3s' local-path storage without it. Kubernetes can't change the storage class of a volume that exists, so turning Longhorn on or off on a running cluster (or a `profile` change that flips its default) leaves each existing volume on its old class: its app can't sync (Argo CD or Flux says `spec: Forbidden: spec is immutable after creation`, or `field is immutable`) and retries forever. nixlab doesn't leave that unexplained: every 15 minutes the masters compare the volumes with the [render](./glossary.md#render), and for each one on another class `journalctl -u nixlab-changed-storage-classes` says so, with the command that moves it, and, with [monitoring](./monitoring.md), the `VolumeStorageClassChanged` alert does too.

Moving a volume needs its per-app backups (they carry the data across). From your machine:

```bash
nixlab restore --storage-class longhorn myapp              # every volume of the app
nixlab restore --storage-class longhorn myapp/myapp-data   # one volume (as the alert names it)
```

It asks you to confirm, stops the apps using the volume (pausing Argo CD or Flux for them), backs it up then (nothing writes to it any more), deletes it, creates it anew on the new class (the same claim otherwise), restores that backup into it, and starts the apps again, which then sync. If the backup fails, it stops there, the volume untouched.

A volume without per-app backups (`noBackup` paths, a `nixlab.database`'s dumps, the VPN's, Prometheus's): turn backups on for its app, wait for its first backup, then move it as above; or, if its data doesn't matter (dumps are made again, metrics start over), delete it (`kubectl -n <namespace> delete persistentvolumeclaim <name>`, and its pods) to be created anew, empty. Before turning Longhorn off on a cluster with data you care about, make sure every app you keep has backups.

### Everything, into a new cluster

After a new cluster (a rebuilt master, a new machine), every app starts empty, and **its first backups are of those empty volumes**, within minutes. So restore as of a time before, not the latest backup:

```bash
nixlab restore --all --as-of 2026-11-19T06:38:41Z
```

It restores every app with per-app backups as it was then, then each `nixlab.database` from that time's dump (Nextcloud restores its own database from its restored dumps when it starts again). [`nixlab reinstall <master> --new-cluster`](./adding-nodes.md#reinstalling-a-node) does all of it for you: it backs everything up right before, and restores it as of then.

Back a volume up right away, e.g. before an upgrade you're unsure of:

```bash
nixlab backup jellyfin      # or: nixlab backup --all
```

`nixlab status` shows every app's last backup.

### The repositories' layout

Under `<target>/volsync/`:

| Name | What |
|---|---|
| `<namespace>-<claim>` | a volume on Kubernetes (VolSync), and natively the same `state` path (since the runtime switch: [above](#per-app-backups)) |
| `<namespace>-<name>` | a native app's backups from before the runtime switch: every `state` path in one repository, at their absolute paths. Kept, never written again: restore from it with `restic -r <it> restore latest:<path> --target <path>` (stop the app first), or delete it once you no longer need it |
| `<namespace>-<name>.handover` | the runtime switch's marker for the app: where its data is, and the snapshots it was [handed over](./glossary.md#handover) in ([how](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)) |

The master's nightly maintenance checks (and with `appendOnly`, prunes) every one of them: it lists the directories there, so new names are covered by themselves.

## The control plane (etcd snapshots)

Everything the cluster runs is in git, but the cluster's own state isn't: Longhorn's volumes and their replicas, VolSync's backup history, the nodes, anything made by hand. Losing the only master's disk without a snapshot means a **new** cluster (`nixlab reinstall <master> --new-cluster`, then `nixlab restore-all`); with one, it's the same cluster again.

With backups going to S3 (`backups.enable` with an S3 target, or `backups.apps`, or the off-site copy) and embedded etcd (every profile but `single`, which runs SQLite), every master snapshots etcd into the same bucket, under `<path>/etcd` (`backups.etcd`):

```nix
# vars.nix
backups.etcd = {
  enable = true; # the default
  schedule = "0 */6 * * *"; # cron, the nodes' time zone
  retain = 28; # per master: a week at 6 hours
};
```

They're k3s' own snapshots ([etcd-snapshot](https://docs.k3s.io/cli/etcd-snapshot)): nixlab writes their settings, and the S3 keys, into `/etc/rancher/k3s/config.yaml.d/60-nixlab-etcd-s3.yaml` (root only; never on k3s' command line), so `sudo k3s etcd-snapshot ls` and `sudo k3s etcd-snapshot save` use them too. The local snapshots in `/var/lib/rancher/k3s/server/db/snapshots` stay (k3s keeps 5). The master's key is the prune key with [`appendOnly`](#append-only-keys), else the cluster's backup key. k3s deletes the snapshots past `retain` itself, so the key it uses must be able to delete.

With profile `single` there's no etcd and no snapshot: back up the master's disk another way if the cluster state matters to you (its apps' data is covered by per-app backups either way).

### Restoring the control plane

On the master (a reinstalled one too: install it as usual, from the same repository and secrets, and let it start its empty cluster):

```bash
sudo nixlab restore-etcd                                    # the newest snapshot in the bucket
sudo nixlab restore-etcd etcd-snapshot-mymaster-1796100000  # a given one (sudo k3s etcd-snapshot ls lists them)
```

It stops k3s, runs `k3s server --cluster-reset --cluster-reset-restore-path=<snapshot>` (k3s downloads it from the bucket, with the settings above) with the node's usual flags and the cluster's token (`k3s_token`: a snapshot only opens with the token of the cluster it came from), then starts k3s again. The volumes' data isn't touched: Longhorn finds its volumes on the nodes again.

By hand, it's the same:

```bash
sudo systemctl stop k3s
sudo k3s server --cluster-init --token-file /run/secrets/k3s_token \
  --cluster-reset --cluster-reset-restore-path=<snapshot>   # the etcd-s3 settings come from config.yaml.d
sudo systemctl start k3s
```

With several masters, restore on one, then on each of the others: `sudo systemctl stop k3s && sudo rm -rf /var/lib/rancher/k3s/server/db && sudo systemctl start k3s` (they join the restored cluster). Workers need nothing. Argo CD or Flux then syncs whatever changed in git since the snapshot.

## Backups the cluster can't delete

The keys that write backups can, by default, delete them too: Longhorn's backup target, VolSync's restic repositories and the off-site copy all use `backup_s3_*`, which is in the cluster. Whoever gets those keys (a compromised app reading its namespace's `volsync-*` Secret, ransomware on a node, a script gone wrong) can wipe every copy. Two layers fix that, best together:

### What protects what

| Threat | Default | `appendOnly` (keys) | Object Lock (bucket) |
|---|---|---|---|
| An app or namespace compromised: it reads its `volsync-<claim>` Secret | can delete every repository | can write, not delete (provider-enforced; not on R2) | locked versions can't go, whatever the key |
| A mistake in the cluster (a bad restore, a script with the backup Secret) | can delete | can't delete | can't destroy |
| Ransomware encrypting the NAS (an NFS target) | the off-site copy mirrors the damage | the copy only adds; the master refuses to mirror an empty store, but changed files are uploaded over the old ones | the old versions stay, for `days` |
| Cluster admin / root on the master (it can read the prune key) | can delete | **can delete** | GOVERNANCE: can't, unless a key has `s3:BypassGovernanceRetention` (never give it to these); COMPLIANCE: nobody can |
| Your cloud account itself taken over | lost | lost | COMPLIANCE only |
| Losing the master's disk | the cluster rebuilt, apps restored | | etcd snapshots: [restored](#restoring-the-control-plane) |

What nixlab enforces in code: the in-cluster writers never delete with `appendOnly` (VolSync's restic never forgets or prunes, the off-site copy uses `rclone copy`), pruning runs on the master with a key the cluster never gets, the off-site copy sets each upload's retention with `immutable.days`, and the nightly check alerts when backups shrink. What only the provider can enforce: that the cluster's key really can't delete (you create it so), and Object Lock.

### Append-only keys

```nix
# vars.nix
backups = {
  appendOnly = true;
  # ... as before
};
```

Then the cluster's key, `backup_s3_*`, needs no delete rights (create it as below), and a second key, `backup_prune_s3_*`, with delete rights, does the pruning **on the master** (`nixlab-backup-maintenance`, nightly). That key is in `secrets.yaml`, the nodes' file, which the cluster never gets ([Managing Secrets](./secrets.md)): `nixlab secrets sync` asks for it and puts it there. Retention stays what `backups.apps.retain` says; it's just applied from the master.

- **Per-app backups** (VolSync, native apps): the cluster's restic runs `backup` only (VolSync's forget keeps everything, `retain.within = "100y"`, and its prune never comes). restic still deletes its own **lock files**, so the key may delete under `*/locks/*` and nothing else.
- **The off-site copy** (NFS target): uploads new and changed files (`rclone copy`); the master mirrors what Longhorn's retention deleted (`rclone sync` from the NAS, with the prune key), and refuses to when the store looks empty.
- **Longhorn on an S3 target**: not possible. Longhorn deletes its old backups itself (and its lock files, and rewrites its `volume.cfg`), with the key it has. nixlab refuses `appendOnly` with it: back Longhorn up to NFS with the off-site copy, or keep its S3 target and protect the bucket with Object Lock alone.

Remember what the master can do: anyone who is cluster admin can run a privileged pod on it and read the prune key. `appendOnly` protects from everything less than that; Object Lock protects from that too.

#### Key scoping per provider

| Provider | A key that can't delete |
|---|---|
| AWS S3 (and Wasabi, Ceph, SeaweedFS: IAM-style policies) | A policy: `s3:ListBucket` and `s3:GetBucketLocation` on the bucket, `s3:GetObject` and `s3:PutObject` on `<bucket>/*`, and `s3:DeleteObject` only on `<bucket>/*/locks/*` (restic's lock files). Example below. |
| MinIO | The same policy: `mc admin policy create <alias> writer writer.json`, `mc admin user add <alias> <key> <secret>`, `mc admin policy attach <alias> writer --user <key>`. |
| Backblaze B2 | An application key for the bucket with `listBuckets`, `listFiles`, `readFiles`, `writeFiles`, and **not** `deleteFiles`. An S3 delete without a version on B2 only hides the file (a new version, which `writeFiles` allows), so restic can still drop its lock files, and nothing it hides is gone until your lifecycle rule removes it: keep hidden versions for days (`daysFromHidingToDeleting`). Try it once: deleting a file's version with that key must fail. |
| Cloudflare R2 | **Not possible.** R2 API tokens are Admin or Object Read & Write (which includes delete) or read-only. `appendOnly` still keeps pruning out of the cluster, but a stolen writer key can delete. Protect R2 with a second copy elsewhere, or use a provider above. |
| Google Cloud Storage | IAM: `roles/storage.objectCreator` plus `storage.objects.get` and `storage.objects.list`, without `storage.objects.delete`; restic then can't remove its lock files. Not tested with nixlab. |

The AWS/MinIO policy (`homelab-backups` is your bucket):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["s3:ListBucket", "s3:GetBucketLocation"], "Resource": ["arn:aws:s3:::homelab-backups"] },
    { "Effect": "Allow", "Action": ["s3:GetObject", "s3:PutObject"], "Resource": ["arn:aws:s3:::homelab-backups/*"] },
    { "Effect": "Allow", "Action": ["s3:DeleteObject"], "Resource": ["arn:aws:s3:::homelab-backups/*/locks/*"] }
  ]
}
```

The prune key: full rights on the bucket (list, read, write, delete). Never `s3:BypassGovernanceRetention`.

### Object Lock per provider

Object Lock keeps every version of every object for a time, whatever any key does: on a versioned bucket a delete only adds a delete marker, and an overwrite a new version; the old ones stay until their retention ends. Backups keep working as usual (restic's and Longhorn's deletes "succeed"), and what was deleted can be brought back for `days`. Say how long in `vars.nix`, so the off-site copy locks what it uploads and the docs' checks line up:

```nix
backups.immutable.days = 30;
```

nixlab can't turn it on for you (it's set when the bucket is made, with an account key the cluster never sees), and restic and Longhorn can't set retention per object: the bucket's **default retention** covers them. The off-site copy (rclone) sets it on each upload (GOVERNANCE mode, `days` from upload).

| Provider | How |
|---|---|
| AWS S3 | Create the bucket with Object Lock (it turns on versioning; existing buckets can enable it too). Default retention: GOVERNANCE, `days`. A lifecycle rule to expire noncurrent versions after `days` + 1 (else they're kept forever). `aws s3api create-bucket --bucket B --object-lock-enabled-for-bucket`, then `aws s3api put-object-lock-configuration --bucket B --object-lock-configuration '{"ObjectLockEnabled":"Enabled","Rule":{"DefaultRetention":{"Mode":"GOVERNANCE","Days":30}}}'`. |
| Backblaze B2 | Bucket settings → Object Lock: enable, default retention GOVERNANCE (B2 says "Governance"), `days`. Lifecycle: `daysFromHidingToDeleting` ≥ `days`. |
| MinIO | `mc mb --with-lock <alias>/B`, `mc retention set --default GOVERNANCE 30d <alias>/B`, and an ILM rule for noncurrent versions: `mc ilm rule add --noncurrent-expire-days 31 <alias>/B`. |
| Wasabi | Object Lock at bucket creation, default retention as on AWS. |
| Cloudflare R2 | R2 has **no versioning and no S3 Object Lock**. Its *bucket locks* (Settings → Bucket lock rules, or `wrangler r2 bucket lock add`) refuse deletes **and overwrites** under a prefix for a time. Longhorn rewrites `volume.cfg` and deletes lock files, and restic deletes lock and index files when it prunes, so a lock over their prefixes breaks them. What works: a rule on `<path>/etcd/` (k3s never overwrites a snapshot) shorter than `backups.etcd.retain` × the schedule (a week by default: say 6 days), or else k3s can't delete its old ones. |
| Google Cloud Storage | A bucket retention policy refuses deletes and overwrites, like R2's locks: not for Longhorn or restic. Object versioning with soft delete is the closest: deleted objects are kept (7 days by default). |

**GOVERNANCE or COMPLIANCE:** GOVERNANCE lets a key with `s3:BypassGovernanceRetention` (an account admin) remove locked versions, which saves you from paying for a mistake for months; COMPLIANCE lets nobody, not even the account owner. nixlab's keys never need the bypass.

**Getting deleted backups back:** the versions are still in the bucket. Copy the prefix as it was before into a new one, then restore from there: `rclone copy --s3-version-at "2026-11-30 00:00:00" s3:bucket/path s3:bucket/path-restored` (rclone's `--s3-version-at` reads every object as it was at that time).

## What isn't backed up

- **Caches** (the catalog's Nextcloud's Redis): they hold nothing that can't be rebuilt, so they have no volume to back up.
- **etcd / cluster state with profile `single`** (SQLite): rebuilt from git by Argo CD or Flux. Secrets come back from `secrets/k8s/` (decrypted in the cluster), given the age key. Other profiles snapshot it off-site ([above](#the-control-plane-etcd-snapshots)).
- **The age key** (`/persist/etc/sops-nix/keys.txt` and your workstation's copy): keep an offline copy. Without it the SOPS secrets, including the backup credentials, can't be decrypted.
