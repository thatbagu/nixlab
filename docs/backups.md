# Backups & Restore

Your cluster's *configuration* is already safe: it is all in git (NixOS, the Kubernetes manifests) and SOPS (secrets). What needs backing up is the *data* on Longhorn volumes: Nextcloud's files and database, WireGuard and Pi-hole state.

Backups are off by default. With `backups.enable = true`, nixlab sets up:

- **Volume backups.** Longhorn backs up every volume to your backup target on a schedule (`backups.schedule`, daily at 02:00 in the nodes' time zone by default, before the nightly upgrades' reboot window, 03:00–06:00) and keeps the last `backups.retain` backups of each. Backups are incremental: only changed blocks are uploaded. New volumes are covered automatically.
- **Database dumps.** Every night (`backups.dumpSchedule`, 01:30 in the nodes' time zone) a job runs `pg_dump` of Nextcloud's database, and of each [`nixlab.database`](./app-modules.md), onto a volume of its own (`nextcloud-db-dumps`, `<name>-dumps`; the last 7 dumps kept), so the next volume backup includes it. A dump restores cleanly; a copy of a live database volume is only crash-consistent. Each dump is checked with `pg_restore --list` before it's kept, and a failed dump job alerts (`KubeJobFailed`, with monitoring on).
- **Off-site copy** (optional, with an NFS target): every night (`backups.offsite.schedule`) the whole backup store is mirrored to S3.

**Per-app backups** (`backups.apps`, below) work alongside them, or alone: they back each app up on its own and restore one app at a time, on any storage, a single machine included.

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
| Backblaze B2 | `s3://<bucket>@<region>/longhorn` | `https://s3.<region>.backblazeb2.com` | Cheapest storage, downloads free up to 3× what you store. Set the bucket's lifecycle to *keep only the last version*, or deleted blocks stay billed as hidden versions. Keep Object Lock off. |
| AWS S3 | `s3://<bucket>@<region>/longhorn` | (empty) | Downloads (restores) cost egress. |
| Google Cloud Storage | `s3://<bucket>@<region>/longhorn` | `https://storage.googleapis.com` | Use an HMAC key for a service account. Restores cost egress; colder classes have minimum storage durations. |

**What it costs:** roughly your data's size plus `retain` days of changes. Backups are incremental (only changed 2 MB blocks are uploaded) and compressed. Uploads are a handful of requests per night, within every provider's free requests.

## Setting it up

1. **Create the destination.**
   - S3: create a bucket and an access key limited to that bucket (read, write, list, delete). Turn on bucket versioning or object lock if the provider offers it: then even a compromised cluster can't destroy old backups.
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

   Then either wait for the first scheduled run or take one now from the Longhorn UI (Volume → Create Backup). Check the dump job too:

   ```bash
   kubectl -n nextcloud create job --from=cronjob/nextcloud-db-dump dump-now
   kubectl -n nextcloud logs job/dump-now   # "wrote /dumps/nextcloud-....dump (…)"
   kubectl -n nextcloud delete job dump-now
   ```

The Longhorn UI (`kubectl -n longhorn-system port-forward svc/longhorn-frontend 8000:80`) shows every volume's backups under **Backup**.

## Restoring

**Do a test restore once** after setting backups up. A backup you've never restored is a guess.

### A volume (e.g. after a disk failure)

1. Stop the workload that uses the volume, e.g. Nextcloud: in Argo CD disable auto-sync for the app, then `kubectl -n nextcloud scale deploy/nextcloud --replicas=0`.
2. In the Longhorn UI: **Backup** → pick the volume → pick a backup → **Restore**. Name the new volume, e.g. `nextcloud-restored`, and wait until it's restored.
3. Point the PVC at it: on the restored volume choose **Create PV/PVC** with the original PVC name and namespace (delete the old, broken PVC first).
4. Scale the workload back up and re-enable auto-sync.

To restore into a fresh cluster, configure the same backup target first; Longhorn lists the existing backups once it's available.

### A `nixlab.database` from a dump

The same for your apps' databases (`nixlab.database`), on a master:

```bash
sudo nixlab restore-db myapp/myapp-db                          # its newest dump
sudo nixlab restore-db myapp/myapp-db app-20261119T013000Z.dump   # a given one
```

It stops the apps reading the database's Secret (pausing Argo CD or Flux for them), restores the dump with `pg_restore --clean` as the database's own user, and starts them again. The dumps on the volume go back 7 nights; for an older one, restore the dumps volume first (`sudo nixlab restore myapp/myapp-dumps --as-of <time>`). It needs [per-app backups](#per-app-backups). Without them (Longhorn's backups only), by hand: restore the `<name>-dumps` volume, stop the app, then run `pg_restore --clean --if-exists --no-owner -d <database>` on a dump from a pod that mounts it, with `PGHOST=<name>` and the user and password from the database's Secret.

### Nextcloud's database from a dump

When the database is corrupted but the cluster is otherwise fine, or to go back to a known-good point, on a master:

```bash
sudo nixlab restore-nextcloud-db                                   # its newest dump
sudo nixlab restore-nextcloud-db nextcloud-20261119T063249Z.dump   # a given one
```

It stops Nextcloud (pausing Argo CD or Flux for it), restores the dump, and sets up the database user Nextcloud logs in as again: a dump holds the data but not that user (it's in `config.php`, made at install). Then it starts Nextcloud and tells sync clients the server went back in time, so they re-check their files instead of deleting newer local copies. It needs [per-app backups](#per-app-backups), which install it.

## Knowing backups work

With [monitoring](./monitoring.md) on, you're alerted when a backup job fails, hasn't succeeded for 26 hours, or a Longhorn backup ends in Error. Per-app backups alert too (`AppBackupOutOfSync`): a volume whose last scheduled backup failed or didn't finish in time. Without it, check `kubectl -n longhorn-system get backups.longhorn.io` now and then.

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
4. Restore the newest Nextcloud dump into a scratch database (`CREATE DATABASE restore_test`, then `pg_restore --no-owner -d restore_test`), compare the table count with the live database, and drop it.
5. Clean up: delete the namespace, the StorageClass, the test `Backup`, and its `BackupVolume` (which deletes it from the target).

**Backups you take by hand** (like step 2, or before a risky change) aren't part of the nightly job, so its `retain` rotation never deletes them. Delete them yourself once newer nightly backups exist.

### Backups of volumes that no longer exist

Longhorn never deletes the backups of a deleted volume: one you deleted after removing an app (with Argo CD, turning an app off keeps its volumes), or every volume of a cluster rebuilt with `--new-cluster`. They stay in your backup target, costing storage. On a master:

```bash
sudo nixlab longhorn-prune-backups
```

It lists them and deletes them once you confirm. Ones whose last backup is newer than 7 days stay (`--older-than <days>`), so a rebuild's old backups are kept while you check the new cluster.

## Per-app backups

Longhorn's backups restore a **volume**: fine after a disk failure, heavy-handed for "I deleted a file in Nextcloud yesterday". Per-app backups ([VolSync](https://volsync.readthedocs.io) with [restic](https://restic.net)) back up each app's volumes on their own, and restore **one app** to any backup, without touching the others. They need no Longhorn, so they're also how a [single node](./single-node.md) gets backups.

What's covered: every volume of a `nixlab.webApp` (`storage = ...`) or a `nixlab.chartApp` (`backupClaims`), each `nixlab.database`'s dumps (not its live files), nixlab's own apps' volumes (Nextcloud's files and its database dumps, Pi-hole, the VPN), and any you list. Each gets its own restic repository under `<target>/volsync/` on your S3 target (`<namespace>-<claim>`): encrypted, deduplicated, incremental.

VolSync keeps a restic cache per volume (1Gi). On Longhorn the caches use their own class, `longhorn-nobackup`, so Longhorn's nightly backups skip them: a lost cache is rebuilt from the repository. Caches made before that class came stay in Longhorn's backups until you delete them (`kubectl get pvc -A | grep -- -cache` lists them; delete one between two backups and VolSync makes a new one at the next). Prometheus' volume (with monitoring on) is still in Longhorn's backups: its history is worth keeping.

**Native apps** (`nixlab.app` with `runtime = "native"`) are backed up with restic on their node, on the same schedule (in UTC: a schedule other than `M H * * *`, `M H * * D` or steps like `*/30 * * * *` is refused, as a systemd timer can't express it) and retention, into one repository per app (`<namespace>-<name>`, all its `state`), where Kubernetes has one per volume. So a backup doesn't follow an app that switches runtime; `nixlab move-app` copies its data directly. The app **stops while it's backed up** (and its old backups are pruned), usually a minute or less, so its files, a database's included, are copied at rest; it starts again afterwards, also when the backup fails. An app with `stateOn = "nas"` isn't backed up: the NAS's snapshots keep its data.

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

On Longhorn, VolSync backs up a clone of the volume (crash-consistent). On k3s' local storage it reads the volume itself while the app runs: fine for files, not for a live database, which is why databases (Nextcloud's, each `nixlab.database`) are backed up through their nightly dumps, on any storage.

### Restoring one app

On a master:

```bash
sudo nixlab restore nextcloud/nextcloud-nextcloud                         # its latest backup
sudo nixlab restore nextcloud/nextcloud-nextcloud --as-of 2026-11-10T08:00:00Z   # the last before that time
```

It asks you to confirm, then:
1. stops the apps using the volume (the Deployments and StatefulSets whose pods mount it, a StatefulSet's `volumeClaimTemplates` volumes included, like a chart's `data-gitea-0`), pausing Argo CD or Flux for them so they don't start them again;
2. replaces the volume's contents with the backup's: files written since are deleted;
3. starts the apps again (and resumes Argo CD or Flux). They also restart if the restore fails.

Databases come back from their dumps: restore the dumps volume, then `sudo nixlab restore-db <namespace>/<name>` ([above](#a-nixlabdatabase-from-a-dump)), or for Nextcloud `sudo nixlab restore-nextcloud-db` ([above](#nextclouds-database-from-a-dump)).

### Everything, into a new cluster

After a new cluster (a rebuilt master, a new machine), every app starts empty, and **its first backups are of those empty volumes**, within minutes. So restore as of a time before, not the latest backup:

```bash
sudo nixlab restore-all --as-of 2026-11-19T06:38:41Z
```

It restores every volume with per-app backups as it was then, then Nextcloud's database and each `nixlab.database` from that time's dump. [`nixlab reinstall <master> --new-cluster`](./adding-nodes.md#reinstalling-a-node) does all of it for you: it backs everything up right before, and restores it as of then.

Back a volume up right away, e.g. before an upgrade you're unsure of:

```bash
sudo nixlab backup-now nextcloud/nextcloud-nextcloud
```

`kubectl get replicationsources -A` lists every volume with its last backup time.

## What isn't backed up

- **Valkey** (Nextcloud's cache): it holds nothing that can't be rebuilt, so it has no volume to back up.
- **etcd / cluster state**: rebuilt from git by Argo CD or Flux. Secrets come back from `secrets/k8s/` (decrypted in the cluster), given the age key.
- **The age key** (`/persist/etc/sops-nix/keys.txt` and your workstation's copy): keep an offline copy. Without it the SOPS secrets, including the backup credentials, can't be decrypted.
