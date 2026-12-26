# Coming From CasaOS, Umbrel, YunoHost or Runtipi

This page is for you if your homelab runs on an app platform with its own store: CasaOS, Umbrel, YunoHost or Runtipi. You'll end with each app either turned on from the catalog or running as its own app, its data moved over, and the old platform still running until you switch.

> **See also:** [Moving to nixlab](./moving-to-nixlab.md) for the shape of a move in general, and [Coming From Docker Compose](./coming-from-docker-compose.md) for the catalog-vs-`composeApp` mapping, secrets, databases and cut-over steps this page builds on.

CasaOS, Umbrel and Runtipi run every app as a Docker container, installed from their own app store, with Compose underneath - so they carry over the same way as Docker Compose. YunoHost is different: its apps are plain Linux packages, each its own systemd service, with no Docker involved. Its own take-stock and data sections are below.

## Take stock

### CasaOS

- **Apps:** the **App Store -> My Apps** screen, or `docker ps -a` over SSH.
- **Each app's compose file:** CasaOS writes one per app, generated from its App Store listing - `docker inspect <container> --format '{{json .Mounts}}'` and `--format '{{json .Config.Env}}'` read its volumes and environment straight from Docker, the same as [Coming From Docker Compose: Take stock](./coming-from-docker-compose.md#take-stock).
- **Data folders:** CasaOS apps bind-mount their data under `/DATA/AppData/<AppID>/...`, one sub-folder per app - [CasaOS-AppStore's own compose files](https://github.com/IceWhaleTech/CasaOS-AppStore/blob/main/Apps/Jellyfin/docker-compose.yml) show the pattern (Jellyfin's config: `/DATA/AppData/$AppID/config`). Media and other large libraries are usually a separate bind mount under `/DATA/<name>/`, not AppData.
- **Your reverse proxy:** most CasaOS setups route through its own built-in reverse proxy (App Store -> port mapping) rather than a separate NPM/Traefik container; check its port mappings per app the same way.

### Umbrel

- **Apps:** the **App Store -> Installed** list in the web UI, or `docker ps -a` over SSH.
- **Each app's compose file:** `~/umbrel/app-data/<app-id>/docker-compose.yml` (umbrelOS: `/home/umbrel/umbrel/app-data/<app-id>/docker-compose.yml`) - written out per app by Umbrel itself, [overwritten on every update](https://community.umbrel.com/t/i-wish-to-make-changes-to-apps-installed-from-umbrel-store-where-are-their-docker-compose-files-located/13724), so don't rely on manual edits surviving.
- **Data folders:** `~/umbrel/app-data/<app-id>/data/` - a sub-folder named `data` next to the compose file, for every app.
- **Your reverse proxy:** Umbrel's own; apps get a `.local` address and a port, no separate proxy container to check.

### Runtipi

- **Apps:** the **App Store -> Installed** list in the web UI, or `docker ps -a` over SSH.
- **Each app's compose file:** `apps/<store-slug>/<app-id>/docker-compose.yml` under your Runtipi installation directory (the generated, running version is `docker-compose.generated.yml`, merged with any override in `user-config/<store-slug>/<app-id>/docker-compose.yml`) - see [Runtipi's folder structure](https://runtipi.io/docs/reference/folder-structure).
- **Data folders:** `app-data/<store-slug>/<app-id>/` under the same installation directory.
- **Your reverse proxy:** Runtipi runs its own Traefik; check `traefik/` under the installation directory if you've added routes by hand beyond what the app store manages.

### YunoHost

YunoHost installs each app as native Debian packages and a systemd service, not a container - there's no image, no Compose file, no named volume to inspect.

- **Apps:** `yunohost app list` (or the webadmin's **Applications** page) lists every installed app and its id.
- **Where it runs:** each app's packaging declares an install directory (default `/var/www/<app>`, the app's code and assets) and a data directory (default `/home/yunohost.app/<app>`, its user data - media, uploads, anything that grows). `yunohost app info <app>` shows the exact settings for that install, including both paths and the database it uses, if any.
- **Its systemd service:** usually `<app>.service` (sometimes qualified further) - `systemctl status <app>` and `journalctl -u <app>` work as on any Linux box.
- **DNS and domains:** `yunohost domain list` and `yunohost app map` show which app answers which domain - YunoHost is its own reverse proxy (nginx, configured for you) and certificate manager, so there's no separate NPM/Traefik/Caddy to check.

## Map each app

A platform's own app store isn't the App Catalog - each app ID maps to a nixlab catalog app by what the app actually is, not by name.

1. **It's in the [App Catalog](./catalog.md):** turn it on with one line, `apps.<name>.enable = true;`. The table below lists today's catalog apps against their app ID on each platform.
2. **It isn't, but it's a Docker app** (CasaOS, Umbrel, Runtipi): point `nixlab.composeApp` at the app's own `docker-compose.yml`, the same as [Coming From Docker Compose: Compose files as one app](./coming-from-docker-compose.md#compose-files-as-one-app) - these platforms' compose files are standard enough to run mostly as is; drop the platform's own labels/env conventions (`$AppID`, port-mapping UI fields) and anything [refused by name](./coming-from-docker-compose.md#compose-files-as-one-app).
3. **It isn't, and it's a YunoHost app:** there's no compose file to start from. Describe it as an app of your own ([Apps in Depth](./app-modules.md)), using the same image the YunoHost package installs from upstream (its `manifest.toml` names the source), or `nixlab new-app` with that image if one exists; otherwise it's a native Linux service, closer to [Coming From Proxmox](./coming-from-proxmox.md#map-each-app) than to Compose.
4. **Something you'd rather rewrite:** describe it as an app of your own either way.

**Secrets:** split each app's environment variables and settings the way [Coming From Docker Compose: Secrets](./coming-from-docker-compose.md#secrets) does - plain values stay with the rest of its configuration, anything sensitive becomes a nixlab secret and a `secretEnv` entry.

### App IDs in nixlab's catalog today

Checked against each platform's app store and [`catalog/*.nix`](https://github.com/nixlab-sh/nixlab/tree/main/catalog):

| nixlab catalog | CasaOS | Umbrel | Runtipi | YunoHost |
|---|---|---|---|---|
| Audiobookshelf | `Audiobookshelf` | `audiobookshelf` | `audiobookshelf` | `audiobookshelf` |
| Forgejo | - (not in the store) | `forgejo` | `forgejo` | `forgejo` |
| Home Assistant | `HomeAssistant` | `home-assistant` | `homeassistant` | `homeassistant` |
| Immich | `Immich` | `immich` | `immich` | `immich` |
| Jellyfin | `Jellyfin` | `jellyfin` | `jellyfin` | `jellyfin` |
| Navidrome | `Navidrome` | `navidrome` | `navidrome` | `navidrome` |
| Nextcloud | `Nextcloud` | `nextcloud` | `nextcloud` | `nextcloud` |
| Uptime Kuma | `UptimeKuma` | `uptime-kuma` | `uptime-kuma` | `uptime-kuma` |
| Vaultwarden | `Vaultwarden` | `vaultwarden` | `vaultwarden` | `vaultwarden` |

Signal Proxy and Telegram Proxy (nixlab's catalog) aren't packaged by any of these four stores - they're a narrow proxy function, not a self-contained app most stores carry. nixlab's Forgejo is a Gitea fork; CasaOS's store carries plain Gitea instead, a different project with its own data layout, so there's no direct app-ID match there - map it as a `composeApp` if you'd rather keep running Gitea, or move your repos into Forgejo if you're fine switching.

## Move the data

Stop the app first, so nothing writes to it while you copy.

### CasaOS, Umbrel, Runtipi

- Stop the container (its app store's own stop/uninstall button, or `docker stop <container>`).
- Its data folder (`/DATA/AppData/<AppID>/`, `~/umbrel/app-data/<app-id>/data/`, or `app-data/<store-slug>/<app-id>/` for Runtipi) is a plain folder: copy it in with `rsync`, the same way [Bringing Your Data](./importing-data.md) shows for any app, into the catalog app's declared data directory, or, for a `composeApp` running natively, `/var/lib/nixlab/<name>/<volume>/`. Then `chown` it to the app's user.
- **Databases** (a container's own Postgres/MySQL/MariaDB, or an app keeping SQLite in its data folder) need the same care as [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data): dump a server database with the app's own tool before stopping it; a SQLite file just copies with the rest of the folder once the container is stopped.

### YunoHost

- Stop its service: `systemctl stop <app>` (or `yunohost app` has no generic stop command across apps - the systemd unit is the reliable one).
- Copy its data directory (`/home/yunohost.app/<app>/` by default) in with `rsync`, into the catalog app's declared data directory or a `composeApp`'s native volume path, then `chown` it to match.
- **Databases:** most YunoHost apps with a database use the packaging's own backup hooks rather than a bare data folder for it - `yunohost app info <app>` shows which database it uses; dump it with the database's own tool (`mysqldump`, `pg_dump`) before copying, the same as [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data).

### YunoHost's own backup archives as a source

Working from a backup, instead of touching the live app, is often the easier path on YunoHost: `yunohost backup create --apps <app>` makes one, a `.tar` (or `.tar.gz`) under `/home/yunohost.backup/archives/`. List what it holds with `tar -tvf /home/yunohost.backup/archives/<name>.tar`, or restore it to the live system first (`yunohost backup restore <name> --apps <app>`, which needs the app not already installed), then copy its data out the same way as above. Delete the throwaway restore once you've copied what you need.

## Proxy and DNS

Same as [Coming From Docker Compose: Proxy and DNS](./coming-from-docker-compose.md#proxy-and-dns): once an app is on nixlab, it gets its route, certificate and DNS record by itself. Delete the matching entry from the old platform once the app works on nixlab - its built-in proxy (CasaOS, Umbrel, Runtipi), or, on YunoHost, the app and its domain mapping together (`yunohost app remove <app>`).

## Cut-over and rollback

1. Bring the app up on nixlab at its own address while the old platform keeps answering its old one - nothing points at nixlab yet.
2. Check it with your data copied in: logs in, your files and settings are there.
3. Point DNS (or your router, or a hosts file) at nixlab's address instead.
4. Keep the old container (or YunoHost app) stopped, not removed, until nixlab has backed the app up at least once (`nixlab status` shows it). Rolling back is pointing DNS at the old address again and starting it.
5. Only then remove the app from the old platform.

## What isn't automatic yet

Nothing here reads an installed app and proposes the catalog match or secrets for you - that's `nixlab import compose` (for the three Docker-based platforms), [planned on the roadmap](./roadmap.md#moving-to-nixlab-from-elsewhere) as for Docker Compose, no date set yet; this page is the way to match apps until then. Each app's data, once matched, moves with [`nixlab import data`](./importing-data.md).
