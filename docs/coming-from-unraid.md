# Coming From Unraid

This page is for you if your homelab runs on Unraid, with apps installed through Community Applications. You'll end with each app either turned on from the catalog or running as its own app, its data moved over, and Unraid still running until you switch.

> **See also:** [Moving to nixlab](./moving-to-nixlab.md) for the shape of a move in general, and [Coming From Docker Compose](./coming-from-docker-compose.md) for the catalog-vs-`composeApp` mapping, secrets, databases and cut-over steps this page builds on - Unraid runs plain Docker underneath, so they carry over as is.

## Take stock

Unraid has no compose file: each app is a Docker container, installed from a Community Applications template or added by hand. List what you run before you touch anything:

- **Containers:** the **Docker** tab in the Unraid web UI, or, over SSH, `docker ps -a`.
- **Each container's image, ports, volumes and environment:** click a container -> **Edit** shows its template's fields, or read them straight from Docker: `docker inspect <container> --format '{{json .Mounts}}'` and `docker inspect <container> --format '{{json .Config.Env}}'`.
- **Data folders:** by convention, Community Applications templates put each container's data under `/mnt/user/appdata/<container>/`, with a container-specific sub-folder - but check the **Edit** screen's path mappings, since some templates split config and media across separate shares.
- **Shares and the array:** the **Shares** tab lists every share, which disks (or cache pool) it lives on, and whether it's exported over SMB and/or NFS.
- **Your reverse proxy:** most Unraid setups run Nginx Proxy Manager or SWAG as another container - check its own config the same way as [Coming From Docker Compose: Take stock](./coming-from-docker-compose.md#take-stock).
- **DNS records:** whatever you pointed at these containers by hand, in your router or a DNS container.

## Map each app

The same three outcomes as [Coming From Docker Compose: Map each service](./coming-from-docker-compose.md#map-each-service) apply - Unraid's containers are Docker containers either way:

1. **It's in the [App Catalog](./catalog.md):** turn it on with one line, `apps.<name>.enable = true;`. Compare the template's `Repository` field (its image) against the catalog app's own page, the same way as [spotting a catalog app by its image](./coming-from-docker-compose.md#spotting-a-catalog-app-by-its-image).
2. **It isn't, but it's a template you'd rather keep running as is:** write a small `docker-compose.yml` from the template's **Edit** screen - its `Repository`, `Port`, `Path` and `Variable` fields map straight onto `image`, `ports`, `volumes` and `environment` - then run it with [`nixlab.composeApp`](./coming-from-docker-compose.md#compose-files-as-one-app). There's no compose file to start from on Unraid, so you're writing the one nixlab needs instead of copying one.
3. **Something you'd rather rewrite:** describe it as an app of your own ([Apps in Depth](./app-modules.md)).

**Secrets:** a template's `Variable` entries don't separate passwords from plain settings. Split them the way [Coming From Docker Compose: Secrets](./coming-from-docker-compose.md#secrets) does: plain values stay in `environment`/`env`, anything sensitive becomes a nixlab secret and a `secretEnv` entry.

## Move the data

Stop the container first, so nothing writes to it while you copy: toggle it off in the **Docker** tab, or `docker stop <container>`.

- **`/mnt/user/appdata/<container>/`** (or wherever the template's **Edit** screen points) is a plain folder: copy it straight in with `rsync`, the same way [Bringing Your Data](./importing-data.md) shows for any app, into the catalog app's declared data directory, or, for a `composeApp` running natively, `/var/lib/nixlab/<name>/<volume>/`. Then `chown` it to the app's user.
- **Databases** (a container's own Postgres/MySQL/MariaDB, or an app that keeps a SQLite file in its appdata folder) need the same care as [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data): dump a server database with the app's own tool before copying; a SQLite file just copies with the rest of the folder once the container is stopped.

## Unraid shares as NAS mounts

nixlab doesn't move an app's own data onto an outside NAS: that stays on the machine's disk (or Longhorn, on a cluster). What an existing SMB or NFS share can do today - including one on Unraid's array - is the same as for any outside NAS ([Bringing Your Data: an existing NAS](./importing-data.md#an-existing-nas-nfs-or-smb)):

- **Mount it for an app to read**, such as a media share for Jellyfin, with a module of your own:
  ```nix
  # extraNixosModules, e.g. ./modules/media.nix
  { fileSystems."/mnt/media" = { device = "//unraid/media"; fsType = "cifs"; }; }
  ```
  (or `fsType = "nfs"`, `device = "unraid:/mnt/user/media"`).
- **Use it as a backup target:** an `nfs://` [backup target](./backups.md) pointed at a share on Unraid works like any NAS target.

This needs no change on Unraid's side beyond exporting the share (its **Shares** tab, NFS or SMB security settings). It doesn't replace Unraid's array as a NAS - see [NAS](./nas.md) if you'd rather have nixlab run its own (ZFS) NAS instead, on its own disks.

## Proxy and DNS

Same as [Coming From Docker Compose: Proxy and DNS](./coming-from-docker-compose.md#proxy-and-dns): once an app is on nixlab, it gets its route, certificate and DNS record by itself. Delete the matching entry from your Unraid-side reverse proxy and any hand-added DNS record once the app works on nixlab.

## Cut-over and rollback

1. Bring the app up on nixlab at its own address while the Unraid container keeps answering its old one - nothing points at nixlab yet.
2. Check it with your data copied in: logs in, your files and settings are there.
3. Point DNS (or your router, or a hosts file) at nixlab's address instead.
4. Keep the Unraid container stopped, not removed, until nixlab has backed the app up at least once (`nixlab status` shows it). Rolling back is pointing DNS at Unraid's address again and starting the container.
5. Only then remove the container and its appdata folder. The array itself can keep running as a plain NAS for as long as you want - moving the apps off it doesn't require retiring it, see [above](#unraid-shares-as-nas-mounts).

## What isn't automatic yet

Nothing here reads a template and proposes the catalog match or secrets for you - that's `nixlab import compose`, [planned on the roadmap](./roadmap.md#moving-to-nixlab-from-elsewhere) as for Docker Compose; a hand-written compose file from a template is exactly what it would eventually generate for you. No date is set for it yet; this page is the way to match apps until then. Each app's data, once matched, moves with [`nixlab import data`](./importing-data.md).
