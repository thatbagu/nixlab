# Bringing Your Data

You can move an app's existing data (from Docker, another server, or a backup) into the same app on nixlab. There's no automatic importer yet: it's a copy, done once per app. This page shows how.

Each app's own page under [App Catalog](./catalog.md) has a generated "Moving your data in" section: the images nixlab already recognizes (its own, plus popular alternatives like linuxserver.io's or hotio's, where one exists), where each one's data lives, and, for an app with a database, how it's carried along. Check that section before copying anything in: it says the exact path your old data needs to land at, on the app's own page.

## Before you start

- **Match the app's version.** Copy data from the same version nixlab runs, or an older one the app can upgrade from. The app's page under [App Catalog](./catalog.md) shows which version that is.
- **Find the app's data folder.** Each catalog entry declares where its data lives on the machine. For example, Jellyfin's is `/var/lib/jellyfin`. That's what survives reboots (it's kept in `/persist`).
- **Run the app without Kubernetes for the import.** On one machine with `kubernetes.enable = false`, it's a plain folder you can copy into. With Kubernetes, import while the app runs natively (`apps.<name>.runtime = "native"`), then switch it to Kubernetes: with [per-app backups](./backups.md#per-app-backups) on, its data moves along.

## Steps

1. **Turn the app on** in `vars.nix` (`apps.jellyfin.enable = true;`), deploy, and open it once, so it creates its folders.
2. **Stop it** on the machine: `sudo systemctl stop jellyfin`.
3. **Copy your data in**, replacing what it created, and give it to the app's user:
   ```sh
   sudo rsync -a /path/to/your/old/jellyfin/ /var/lib/jellyfin/
   sudo chown -R jellyfin:jellyfin /var/lib/jellyfin
   ```
   Docker volumes are folders too: find yours with `docker volume inspect <volume>`, or use the path you mounted. Check the old app's layout against the new folder; some apps keep their config and data in separate places.
4. **Start it again:** `sudo systemctl start jellyfin`, and check it in the browser.

Apps with a database (Nextcloud, Immich, Paperless and others) need their database too, not just files. Export it with the app's own tools on the old side (for example `pg_dump`), and import it on nixlab before starting the app. Each app's own documentation describes its backup and restore. Its page here says which database it uses.

Not sure? Try it on a copy first, in a VM ([Before you install](./getting-started.md#before-you-install)).

## Media on a separate disk

nixlab leaves extra disks alone when it installs. To use one, such as a USB disk full of movies, mount it with a module of your own and give the app access:

```nix
# extraNixosModules, e.g. ./modules/media.nix
{ fileSystems."/mnt/media" = { device = "/dev/disk/by-label/media"; fsType = "ext4"; }; }
```

Then point the app at it: natively, add the folder in the app's own settings (Jellyfin: add a library at `/mnt/media`); on Kubernetes, add it with `apps.<name>.kubernetes.extraMounts`. To turn spare disks into a nixlab-managed NAS instead (this erases them), see [NAS](./nas.md).

## An existing NAS (NFS or SMB)

Today, an outside NAS can be used for **backups** (an `nfs://` [backup target](./backups.md)) and, mounted the same way as above (`fsType = "nfs"` or `"cifs"`), for **media** an app reads. It can't hold an app's own data volumes: those stay on the machine's disk (or Longhorn on a cluster).
