# Bringing Your Data

`nixlab import data <app> <source>` moves an app's existing data (from Docker, another server, or a backup) into the same app on nixlab, reading only the app's own [catalog entry](./catalog.md): the images nixlab already recognizes (its own, plus popular alternatives like linuxserver.io's or hotio's, where one exists), where each one's data maps onto the app's own volumes, and, for an app with a database, how it's carried along. No app is special-cased: every app's own page under [App Catalog](./catalog.md) has a generated "Moving your data in" section from the same contract, in case you'd rather check by hand first.

Dry run by default: it prints each volume's source path, target, size and owner, and the database and `after` steps, without changing anything. `--apply` does it.

## Before you start

- **Turn the app on** in `vars.nix` (`apps.jellyfin.enable = true;`) and deploy, so there's somewhere for the data to go.
- **Match the app's version**, or an older one it can upgrade from: the command checks this itself when it can (below), but its own catalog page under [App Catalog](./catalog.md) says which version nixlab runs too.
- Not sure? Try it on a copy first, in a VM ([Before you install](./getting-started.md#before-you-install)): a dry run never changes anything, so it's also safe to just run it and see.

## `<source>`

- **A folder**: local (`/path/to/your/old/jellyfin`), or over SSH (`user@host:/path`, as `scp`/`rsync` take it).
- **A Docker named volume**: `docker:<volume>` (local), or `docker:<volume>@host` when it's on another machine, reached over SSH; find your volume's name with `docker volume inspect <volume>` if you don't already know it.
- **An archive**: `.tar`, `.tar.gz`, `.tar.zst` or `.zip`, local or over SSH; extracted first.
- **A restic snapshot**: the source literal `restic`, with `--restic-repo <repo>` and `--restic-snapshot <id>` (default: `latest`); its password as usual, `RESTIC_PASSWORD` or `RESTIC_PASSWORD_FILE`.

## `--image <name>`

Which of the app's recognized images `<source>` is laid out like (its own page under [App Catalog](./catalog.md) lists them): without it, the app's own pinned image, or, when it recognizes more than one, whichever one's paths are the only ones actually found in `<source>`. Ambiguous or no match: it refuses and lists the candidates, so you can say `--image` yourself.

## Examples

```sh
# What would happen, from a Docker volume on another machine:
nixlab import data jellyfin docker:jellyfin_config@192.168.1.50

# Doing it, from a plain folder:
nixlab import data jellyfin /mnt/old-server/jellyfin --apply

# An app with a database: give its dump too (see its own catalog page for
# the exact format nixlab's load path expects).
nixlab import data nextcloud /mnt/old-server/nextcloud --db-dump ./nextcloud.dump --apply
```

Natively, the app is stopped, each volume's data replaced and given back whatever owner it already had, then started again. On Kubernetes, it's scaled to 0, each volume's claim filled through a short-lived helper pod, then scaled back up. Either way, the entry's own `after` step (if it has one, e.g. Nextcloud's file rescan) runs once it's back up.

A database goes through the app's own existing load path (the same one `nixlab restore --db` uses): give `--db-dump <file>`, a dump made the way the app's own catalog page describes. Without one, only the files move; refused outright if the app has no database of its own to carry over (`--db-dump` on an app whose data is files only).

## What isn't automatic yet

Matching a Docker Compose file's services to catalog apps for you (`nixlab import compose`), and secrets, DNS and reverse-proxy importers, are [planned on the roadmap](./roadmap.md#moving-to-nixlab-from-elsewhere); until then, see the per-platform "Moving to nixlab" guides.

## Doing it by hand instead

When the command doesn't fit (a layout it doesn't recognize, a runtime it doesn't cover yet, or you'd just rather see every step): the same move, manually.

1. **Find the app's data folder.** Each catalog entry declares where its data lives on the machine. For example, Jellyfin's is `/var/lib/jellyfin`. That's what survives reboots (it's kept in `/persist`).
2. **Stop it** on the machine: `sudo systemctl stop jellyfin`.
3. **Copy your data in**, replacing what it created, and give it to the app's user:
   ```sh
   sudo rsync -a /path/to/your/old/jellyfin/ /var/lib/jellyfin/
   sudo chown -R jellyfin:jellyfin /var/lib/jellyfin
   ```
   Docker volumes are folders too: find yours with `docker volume inspect <volume>`, or use the path you mounted. Check the old app's layout against the new folder; some apps keep their config and data in separate places.
4. **Start it again:** `sudo systemctl start jellyfin`, and check it in the browser.

Apps with a database (Nextcloud, Immich, Paperless and others) need their database too, not just files. Export it with the app's own tools on the old side (for example `pg_dump`), and import it on nixlab before starting the app. Each app's own documentation describes its backup and restore. Its page here says which database it uses.

With Kubernetes, import while the app runs natively (`apps.<name>.runtime = "native"`), then switch it to Kubernetes: with [per-app backups](./backups.md#per-app-backups) on, its data moves along.

## Media on a separate disk

nixlab leaves extra disks alone when it installs. To use one, such as a USB disk full of movies, mount it with a module of your own and give the app access:

```nix
# extraNixosModules, e.g. ./modules/media.nix
{ fileSystems."/mnt/media" = { device = "/dev/disk/by-label/media"; fsType = "ext4"; }; }
```

Then point the app at it: natively, add the folder in the app's own settings (Jellyfin: add a library at `/mnt/media`); on Kubernetes, add it with `apps.<name>.kubernetes.extraMounts`. To turn spare disks into a nixlab-managed NAS instead (this erases them), see [NAS](./nas.md).

## An existing NAS (NFS or SMB)

Today, an outside NAS can be used for **backups** (an `nfs://` [backup target](./backups.md)) and, mounted the same way as above (`fsType = "nfs"` or `"cifs"`), for **media** an app reads. It can't hold an app's own data volumes: those stay on the machine's disk (or Longhorn on a cluster).
