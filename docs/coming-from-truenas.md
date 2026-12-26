# Coming From TrueNAS SCALE

This page is for you if your homelab runs on TrueNAS SCALE's Apps. You'll end with each app either turned on from the catalog or running as its own app, its data moved over, and TrueNAS still running until you switch.

> **See also:** [Moving to nixlab](./moving-to-nixlab.md) for the shape of a move in general, and [Coming From Docker Compose](./coming-from-docker-compose.md) for the catalog-vs-`composeApp` mapping, secrets, databases and cut-over steps this page builds on.

TrueNAS SCALE 24.10 and newer runs Apps on Docker (Docker Compose under the hood, in a hidden `ix-apps` dataset). Before 24.10, Apps ran on a built-in Kubernetes cluster with Helm charts instead, in an `ix-applications` dataset laid out quite differently. If you're still on an older release, update to 24.10 or newer first - TrueNAS migrates your apps from Kubernetes to Docker for you during that update - then come back to this page.

## Take stock

- **Apps:** the **Apps** screen's **Installed** tab lists each app, its image and its state.
- **Each app's containers, volumes and environment:** SSH into the TrueNAS host (24.10+ runs its own `dockerd`) and run `docker ps -a`, then `docker inspect <container> --format '{{json .Mounts}}'` and `docker inspect <container> --format '{{json .Config.Env}}'`.
- **Data folders:** an app's own storage (an "ixVolume") lives under the hidden `/mnt/.ix-apps/app_mounts/<app>/` - `zfs list -r <pool>/ix-apps/app_mounts` (or the **Datasets** screen, with hidden datasets shown) lists them. An app you pointed at a dataset of your own directly (a "Host Path" mount) shows that path on its own **Edit** screen, under storage.
- **Your reverse proxy:** check it the same way as [Coming From Docker Compose: Take stock](./coming-from-docker-compose.md#take-stock), whichever app provides it.
- **DNS records:** whatever you pointed at these apps by hand, in your router or a DNS app.

## Map each app

The same three outcomes as [Coming From Docker Compose: Map each service](./coming-from-docker-compose.md#map-each-service) apply - a TrueNAS app is a Docker container either way:

1. **It's in the [App Catalog](./catalog.md):** turn it on with one line, `apps.<name>.enable = true;`. Compare the app's image against the catalog app's own page, the same way as [spotting a catalog app by its image](./coming-from-docker-compose.md#spotting-a-catalog-app-by-its-image).
2. **It isn't, but you'd rather keep its setup as is:** write a small `docker-compose.yml` with that image, its ports, volumes and environment (read off `docker inspect`, above), then run it with [`nixlab.composeApp`](./coming-from-docker-compose.md#compose-files-as-one-app).
3. **Something you'd rather rewrite:** describe it as an app of your own ([Apps in Depth](./app-modules.md)).

**Secrets:** split an app's environment variables the way [Coming From Docker Compose: Secrets](./coming-from-docker-compose.md#secrets) does: plain values stay in `environment`/`env`, anything sensitive becomes a nixlab secret and a `secretEnv` entry.

## Move the data

Stop the app first, so nothing writes to it while you copy: the **Apps** screen's **Stop** button (it stops the underlying containers cleanly; prefer it over stopping containers by hand).

- **An ixVolume** (`/mnt/.ix-apps/app_mounts/<app>/...`) or **a dataset you pointed a Host Path mount at** is, either way, a plain folder: copy it in with `rsync`, the same way [Bringing Your Data](./importing-data.md) shows for any app, into the catalog app's declared data directory, or, for a `composeApp` running natively, `/var/lib/nixlab/<name>/<volume>/`. Then `chown` it to the app's user.
- **Databases:** TrueNAS doesn't export a dump for you. Run the database's own dump tool inside the running container before stopping it, for example `docker exec <container> pg_dump -U <user> <db> > backup.sql`, the same as [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data).

## TrueNAS datasets as NAS mounts

nixlab doesn't move an app's own data onto an outside NAS: that stays on the machine's disk (or Longhorn, on a cluster). A dataset you already share over SMB or NFS for other things - your media library, documents, and so on - is an outside NAS from nixlab's point of view, same as for any NAS ([Bringing Your Data: an existing NAS](./importing-data.md#an-existing-nas-nfs-or-smb)):

- **Mount it for an app to read**, such as a media share for Jellyfin, with a module of your own:
  ```nix
  # extraNixosModules, e.g. ./modules/media.nix
  { fileSystems."/mnt/media" = { device = "truenas:/mnt/tank/media"; fsType = "nfs"; }; }
  ```
  (or `fsType = "cifs"`, `device = "//truenas/media"`).
- **Use it as a backup target:** an `nfs://` [backup target](./backups.md) pointed at a dataset on TrueNAS works like any NAS target.

This needs no change on TrueNAS's side beyond exporting the share (its SMB or NFS sharing screens). It doesn't replace TrueNAS as a NAS - see [NAS](./nas.md) if you'd rather have nixlab run its own (ZFS) NAS instead, on its own disks.

## ZFS snapshots as a pre-move safety net

Before stopping anything, snapshot the dataset you're about to touch: **Datasets -> Snapshots -> Add**, or `zfs snapshot <pool>/<dataset>@pre-nixlab-move`. If a copy goes wrong partway, you can roll the dataset back to it (**Datasets -> Snapshots -> Rollback**, or `zfs rollback <pool>/<dataset>@pre-nixlab-move`) - TrueNAS warns that rollback discards anything newer than the snapshot and can upset replication ordering, which is fine here since you're not replicating a snapshot you only took for this move. Treat it as your "nothing was touched yet" checkpoint, not a live undo while the app is still in use elsewhere.

## Proxy and DNS

Same as [Coming From Docker Compose: Proxy and DNS](./coming-from-docker-compose.md#proxy-and-dns): once an app is on nixlab, it gets its route, certificate and DNS record by itself. Delete the matching entry from your TrueNAS-side reverse proxy and any hand-added DNS record once the app works on nixlab.

## Cut-over and rollback

1. Bring the app up on nixlab at its own address while the TrueNAS app keeps answering its old one - nothing points at nixlab yet.
2. Check it with your data copied in: logs in, your files and settings are there.
3. Point DNS (or your router, or a hosts file) at nixlab's address instead.
4. Keep the TrueNAS app stopped, not deleted, and keep your pre-move snapshot, until nixlab has backed the app up at least once (`nixlab status` shows it). Rolling back is pointing DNS at TrueNAS's address again and starting the app.
5. Only then delete the app and its data on TrueNAS. The rest of the pool can keep running as a plain NAS - see [above](#truenas-datasets-as-nas-mounts).

## What isn't automatic yet

Nothing here reads your installed apps and proposes the catalog match or secrets for you - that's `nixlab import compose`, [planned on the roadmap](./roadmap.md#moving-to-nixlab-from-elsewhere) as for Docker Compose, no date set yet; this page is the way to match apps until then. Each app's data, once matched, moves with [`nixlab import data`](./importing-data.md).
