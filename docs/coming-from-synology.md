# Coming From Synology

This page is for you if your homelab runs on a Synology NAS, with apps in Container Manager (Docker, formerly the separate Docker package). You'll end with each app either turned on from the catalog or running as its own app, its data moved over, and the Synology still running - as a NAS, if you want - until you switch.

> **See also:** [Moving to nixlab](./moving-to-nixlab.md) for the shape of a move in general, and [Coming From Docker Compose](./coming-from-docker-compose.md) for the catalog-vs-`composeApp` mapping, secrets, databases and cut-over steps this page builds on - Container Manager runs plain Docker and Docker Compose underneath, so they carry over as is.

## Take stock

- **Containers:** Container Manager's **Container** tab, or SSH into the NAS and run `docker ps -a` (DSM 7.2+'s Container Manager; the older Docker package works the same way).
- **Compose projects:** Container Manager's **Project** tab lists each one; a project is a Docker Compose stack, stored by default under `/volume1/docker/<project>/docker-compose.yml` (wherever you pointed its **Path** field when you created it).
- **Each container's image, ports, volumes and environment:** a project's own compose file has them; for a container added outside a project, `docker inspect <container> --format '{{json .Mounts}}'` and `--format '{{json .Config.Env}}'` read them straight from Docker, the same as [Coming From Docker Compose: Take stock](./coming-from-docker-compose.md#take-stock).
- **Data folders:** a project's bind mounts usually live next to its compose file, under `/volume1/docker/<project>/...` - check the compose file's `volumes:` section. Named volumes (not bind mounts) are stored separately, under `/volume1/@docker/volumes/<volume>/_data`.
- **Shared folders:** **Control Panel -> Shared Folder** lists every one, which volume it's on, and whether it's exported over SMB and/or NFS (**Control Panel -> File Services**).
- **Your reverse proxy:** DSM's own **Control Panel -> Login Portal -> Advanced -> Reverse Proxy**, if you used it instead of (or alongside) a containerized one - check it the same way as [Coming From Docker Compose: Take stock](./coming-from-docker-compose.md#take-stock) for a containerized NPM/Traefik/Caddy.
- **DNS records:** whatever you pointed at these containers by hand, in your router, DSM's own DDNS, or a DNS container.

## Map each app

The same three outcomes as [Coming From Docker Compose: Map each service](./coming-from-docker-compose.md#map-each-service) apply - a Synology container is a Docker container either way:

1. **It's in the [App Catalog](./catalog.md):** turn it on with one line, `apps.<name>.enable = true;`. Compare the image in your project's compose file (or `docker inspect`) against the catalog app's own page, the same way as [spotting a catalog app by its image](./coming-from-docker-compose.md#spotting-a-catalog-app-by-its-image).
2. **It isn't, but you have a compose file for it (a Container Manager project):** run that file as is, as one app, with [`nixlab.composeApp`](./coming-from-docker-compose.md#compose-files-as-one-app) - Container Manager's projects are plain Compose files, so this is usually a direct copy.
3. **Something you'd rather rewrite:** describe it as an app of your own ([Apps in Depth](./app-modules.md)).

**Secrets:** split a project's environment values the way [Coming From Docker Compose: Secrets](./coming-from-docker-compose.md#secrets) does: plain values stay in `environment`/`env`, anything sensitive becomes a nixlab secret and a `secretEnv` entry.

## Move the data

Stop the container first, so nothing writes to it while you copy: Container Manager's **Stop** button on the project or container, or `docker compose stop` (over SSH, from the project's folder) / `docker stop <container>`.

- **A bind mount** (`/volume1/docker/<project>/...`) is a plain folder: copy it in with `rsync`, the same way [Bringing Your Data](./importing-data.md) shows for any app, into the catalog app's declared data directory, or, for a `composeApp` running natively, `/var/lib/nixlab/<name>/<volume>/`. Then `chown` it to the app's user.
- **A named volume** lives under `/volume1/@docker/volumes/<volume>/_data` - with SSH (root) access to the NAS, that's a plain folder too: `rsync` it the same way, straight from that path, without needing the `docker run --rm -v ... tar` trick [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data) uses where you don't have host access.
- **Databases** need their own export, not a file copy: dump them with the app's own tool inside the running container before stopping it (`docker exec <container> pg_dump -U <user> <db> > backup.sql`), the same as [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data).

## Shared folders as NAS mounts

nixlab doesn't move an app's own data onto an outside NAS: that stays on the machine's disk (or Longhorn, on a cluster). A shared folder you already export over SMB or NFS for other things - your media library, documents, and so on - is an outside NAS from nixlab's point of view, same as for any NAS ([Bringing Your Data: an existing NAS](./importing-data.md#an-existing-nas-nfs-or-smb)):

- **Mount it for an app to read**, such as a media share for Jellyfin, with a module of your own:
  ```nix
  # extraNixosModules, e.g. ./modules/media.nix
  { fileSystems."/mnt/media" = { device = "synology:/volume1/media"; fsType = "nfs"; }; }
  ```
  (or `fsType = "cifs"`, `device = "//synology/media"`).
- **Use it as a backup target:** an `nfs://` [backup target](./backups.md) pointed at a shared folder on the Synology works like any NAS target.

This needs no change on the Synology's side beyond exporting the shared folder (**Control Panel -> Shared Folder -> Edit -> NFS/SMB Permissions**). It doesn't replace the Synology as a NAS - see [NAS](./nas.md) if you'd rather have nixlab run its own (ZFS) NAS instead, on its own disks.

## Hyper Backup and Snapshot Replication as a pre-move safety net

Before stopping anything, back the shared folder up: **Hyper Backup** (any DSM, to another volume, a USB disk or the cloud) or, for a Btrfs volume, **Snapshot Replication -> Shared Folder -> Take a snapshot now**. Either gives you a point you can restore the whole shared folder to if a copy goes wrong partway - take it as your "nothing was touched yet" checkpoint, the same role [Coming From TrueNAS SCALE: ZFS snapshots](./coming-from-truenas.md#zfs-snapshots-as-a-pre-move-safety-net) gives a ZFS snapshot.

## Proxy and DNS

Same as [Coming From Docker Compose: Proxy and DNS](./coming-from-docker-compose.md#proxy-and-dns): once an app is on nixlab, it gets its route, certificate and DNS record by itself. Delete the matching entry from DSM's reverse proxy (or your containerized one) and any hand-added DNS record once the app works on nixlab.

## Cut-over and rollback

1. Bring the app up on nixlab at its own address while the Synology container keeps answering its old one - nothing points at nixlab yet.
2. Check it with your data copied in: logs in, your files and settings are there.
3. Point DNS (or your router, or a hosts file) at nixlab's address instead.
4. Keep the Synology container stopped, not removed, and keep your Hyper Backup/snapshot, until nixlab has backed the app up at least once (`nixlab status` shows it). Rolling back is pointing DNS at the Synology's address again and starting the container.
5. Only then remove the project/container and its data folder on the Synology. The NAS itself can keep running shared folders for as long as you want - moving the apps off it doesn't require retiring it, see [above](#shared-folders-as-nas-mounts).

## What isn't automatic yet

Nothing here reads a Container Manager project and proposes the catalog match or secrets for you - that's `nixlab import compose`, [planned on the roadmap](./roadmap.md#moving-to-nixlab-from-elsewhere) as for Docker Compose, no date set yet; this page is the way to match apps until then. Each app's data, once matched, moves with [`nixlab import data`](./importing-data.md).
