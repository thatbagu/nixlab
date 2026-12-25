# Coming From Docker Compose

This page is for you if your homelab runs on Docker Compose, or a UI on top of it (Portainer, Dockge, Komodo). You'll end with each service either turned on from the catalog or running as its own app, its data moved over, and your old setup still running until you switch.

> **See also:** [Moving to nixlab](./moving-to-nixlab.md) for the shape of a move in general, and [Bringing Your Data](./importing-data.md) for the manual copy this page builds on.

## Take stock

List what you run before you touch anything:

- **Services:** `docker compose config --services` in each compose project (or your Portainer/Dockge/Komodo UI's list).
- **Volumes:** `docker compose config --volumes` tells you the names; `docker volume inspect <volume>` shows where a named volume actually lives on disk. Bind mounts are the `host/path:/container/path` lines in your compose file - you already know where those are.
- **`.env` secrets:** the values in `.env` files and any `env_file:` entries - passwords, API keys, tokens.
- **Your reverse proxy:** Nginx Proxy Manager's proxy hosts, Traefik labels (in the compose file itself, or its dynamic config), or a Caddyfile.
- **DNS records:** whatever you pointed at these services by hand, in your router or DNS server.

## Map each service

Each service becomes one of three things:

1. **It's in the [App Catalog](./catalog.md):** turn it on with one line, `apps.<name>.enable = true;`. See the catalog for the full, current list, and each app's own page (linked from there) for its details.
2. **It isn't, but you have a compose file for it:** run that file as is, as one app, with [`nixlab.composeApp`](#compose-files-as-one-app) below.
3. **Something you'd rather rewrite:** describe it as an app of your own ([Apps in Depth](./app-modules.md)), with `nixlab.webApp` or `nixlab new-app`.

### Spotting a catalog app by its image

nixlab has no automatic matcher yet (planned: `nixlab import compose`, see [What isn't automatic yet](#what-isnt-automatic-yet)). For now, check by hand: open the app's own page (linked from the [App Catalog](./catalog.md)) and compare your compose service's `image:` with its homepage. Most catalog apps run their own official image, so a familiar name (`vaultwarden/server`, `lscr.io/linuxserver/jellyfin`, ...) is a strong hint, even ignoring the tag. Not sure? Run it as its own app for now (below); you can move it to the catalog entry later once you've confirmed it's the same thing.

### Compose files as one app

`nixlab.composeApp` runs an existing `docker-compose.yml` as one [app](./glossary.md#app), on Kubernetes (one pod) or [natively](./glossary.md#native) under Podman:

```nix
# apps/myapp.nix
{ nixlab, ... }:

nixlab.composeApp {
  name = "myapp";
  file = ./myapp/docker-compose.yml;
}
```

What carries over, both runtimes: `image`, `ports`, named `volumes`, `environment` (including Compose-style interpolation, `${VAR}`, from the app's own `env` or a `.env` file next to the compose file), `entrypoint`, `command`, a numeric `user`, `working_dir`, `cap_add`/`cap_drop`, `extra_hosts`, `tmpfs`, `devices` (the routed service's only) and read-only volumes.

What isn't supported, each refused by name so you know what to change:

| Compose feature | Instead |
|---|---|
| A **bind mount** (`./data:/data`) | A named volume: data must live in a volume nixlab backs up. |
| An **anonymous volume** | Give it a name. |
| `build` (no `image`) | Push an image to a registry first; nixlab needs an image. |
| `env_file` | `environment` for plain values, `secretEnv` for secrets (next section). |
| `privileged`, `network_mode`, `pid`, `ipc`, `security_opt`, `sysctls`, `ulimits`, `volumes_from`, `shm_size`, Compose's own `secrets`/`configs` | See [Apps in Depth](./app-modules.md#nixlabcomposeapp) for what each becomes instead. |

On Kubernetes, every service in the file becomes a container in **one pod**. They reach each other by their Compose names, as in Compose. A named volume becomes a PersistentVolumeClaim, Kubernetes' name for a slice of storage, and two services can't listen on the same port. Natively, the services run together under Podman, and named volumes are plain directories, `/var/lib/nixlab/<name>/<volume>`. One service gets the route (`service`, or the only one with `ports`); the rest run alongside it. Full option list: [Apps in Depth](./app-modules.md#nixlabcomposeapp).

## Secrets

`.env` values and `env_file` aren't read into the container as they are (`env_file` is refused outright). Split them in two:

- **Plain configuration** (a URL, a username, a flag) stays in the compose file's `environment:`, or becomes an `env` value you pass to `nixlab.composeApp` for interpolation.
- **Secrets** (passwords, API keys, tokens) are dropped from the compose file entirely and set with nixlab's own secrets:

  ```nix
  # apps/myapp.nix
  { nixlab, ... }:

  nixlab.composeApp {
    name = "myapp";
    file = ./myapp/docker-compose.yml;
    secrets.myapp.api-key = "myapp_api_key"; # from elsewhere: nixlab secrets sync asks for it
    secretEnv.API_KEY = {
      secret = "myapp";
      key = "api-key";
    };
  }
  ```

  Then `nixlab secrets set myapp_api_key` (asked for, hidden) or `nixlab secrets sync` to be asked for everything missing at once. Commit and push; `secretEnv` puts the value straight into the container's environment, so it's never written into your repo or the compose file. See [Secrets](./secrets.md) for the rest of `secrets`/`secretEnv` (a generated password instead of one you set: `.generate = 32;`).

## Data

Stop the old container before copying anything, so nothing writes to it while you copy: `docker compose stop <service>` (or `down`, if you're done with it).

- **Bind mounts** are already a folder on disk: copy it straight in with `rsync`, the same way as [Bringing Your Data](./importing-data.md) shows for any app, then `chown` it to the app's user.
- **Named volumes** aren't a folder you can `rsync` directly - get the data out first:

  ```sh
  docker run --rm -v <volume>:/from -v "$PWD":/to alpine \
    sh -c 'cd /from && tar cf /to/<volume>.tar .'
  ```

  Then untar it where it belongs: into the catalog app's declared data directory ([Data and switching](./catalog.md#data-and-switching) lists each app's native path, e.g. Vaultwarden's `/var/lib/vaultwarden`), or, for a `composeApp` running natively, `/var/lib/nixlab/<name>/<volume>/`. On Kubernetes, there's no plain directory to untar into yet (that's the data importer on the [roadmap](#what-isnt-automatic-yet)): copy the tarball into a temporary pod that mounts the same claim, extract it there, then delete the pod.

- **Databases** need their own export, not a file copy. Dump it with the app's own tool on the old side (`pg_dump`, `mysqldump`, ...), matching nixlab's database version. Where that dump goes next depends on what runs the database on nixlab:
  - **A catalog app with its own dump and restore, today just Nextcloud.** `nixlab restore --db <app>` restores it from a dump on nixlab's side, once you've gotten yours there. See the app's own page and [Backups & Restore](./backups.md#nextclouds-database).
  - **Your own app, using `nixlab.database`.** `nixlab restore --db <namespace>/<name>` restores its newest dump. Put your dump on its `<name>-dumps` volume first, with a temporary pod as above, or restore it by hand with `pg_restore`, as [Backups & Restore](./backups.md#a-nixlabdatabase-from-a-dump) describes.
  - **A database that's just another service in your compose file,** its own container with a named volume. There's no nixlab-side restore for it yet. Load the dump the way you would on Docker: the image's own init scripts on an empty volume, or `pg_restore`/`mysql` against the running container.

## Proxy and DNS

Once an app is turned on (catalog, `composeApp` or your own), nixlab gives it, by itself:

- a certificate for `https://<name>.<domain>`
- a route through its gateway
- a DNS record through the DNS provider
- a login in front of it, if you turn one on (`apps.<name>.auth`)

You don't configure any of that per app. Delete, from your old setup, once the app works on nixlab:

- its entry in your old reverse proxy (the Nginx Proxy Manager proxy host, the Traefik labels or dynamic config, the Caddyfile block);
- any DNS record you added for it by hand.

## Cut-over and rollback

1. Bring the app up on nixlab at its own address (`https://<name>.<domain>`) while the old one keeps answering its old address. Nothing points at nixlab yet.
2. Check it with your data copied in: logs in, your files and settings are there.
3. Point your DNS (or router, or hosts file) at nixlab's address instead of the old one.
4. Keep the old container or VM around, stopped but not deleted, until nixlab has backed the app up at least once (`nixlab status` shows it). Switching back, if you need to, is just pointing DNS at the old address again.
5. Only then remove the old compose service and its data.

## A worked example

Say this is what you're running today, two unrelated services in one compose file, as many homelabs keep them, behind a reverse proxy at `vault.example.com` and `bookmarks.example.com`:

```yaml
# docker-compose.yml
services:
  vaultwarden:
    image: vaultwarden/server:1.32.1
    restart: unless-stopped
    ports:
      - "8080:80"
    environment:
      DOMAIN: "https://vault.example.com"
      SIGNUPS_ALLOWED: "false"
    volumes:
      - vw-data:/data

  linkding:
    image: sissbruecker/linkding:1.38.0
    restart: unless-stopped
    ports:
      - "9090:9090"
    environment:
      LD_SUPERUSER_NAME: admin
      LD_SUPERUSER_PASSWORD: ${LINKDING_PASSWORD}
    volumes:
      - ld-data:/etc/linkding/data

volumes:
  vw-data:
  ld-data:
```

with a `.env` next to it holding `LINKDING_PASSWORD`.

**Take stock:** two services, two named volumes, one secret (`LINKDING_PASSWORD`), two reverse-proxy hosts, two DNS records.

**Map:** `vaultwarden/server` is Vaultwarden's own image - it's in the [App Catalog](./catalog.md). `sissbruecker/linkding` isn't in the catalog: it becomes a `composeApp` of its own, in a trimmed-down compose file with just that service.

```nix
# vars.nix
{
  apps.vaultwarden.enable = true;
  # ...
}
```

```yaml
# apps/linkding/docker-compose.yml
services:
  linkding:
    image: sissbruecker/linkding:1.38.0
    ports:
      - "9090:9090"
    environment:
      LD_SUPERUSER_NAME: admin
    volumes:
      - ld-data:/etc/linkding/data
```

```nix
# apps/linkding.nix
{ nixlab, ... }:

nixlab.composeApp {
  name = "linkding";
  file = ./linkding/docker-compose.yml;
  runtime = "native";
  node = "mymaster";
  secrets.linkding.superuser-password = "linkding_superuser_password";
  secretEnv.LD_SUPERUSER_PASSWORD = {
    secret = "linkding";
    key = "superuser-password";
  };
}
```

**Secrets:** `LINKDING_PASSWORD` is dropped from the compose file; `nixlab secrets set linkding_superuser_password` asks for the old value once, hidden.

**Data:** stop both old containers. Vaultwarden's data folder copies straight in, per [Bringing Your Data](./importing-data.md). `ld-data` is a named volume: `docker run --rm -v ld-data:/from -v "$PWD":/to alpine sh -c 'cd /from && tar cf /to/ld-data.tar .'`, then untar it into `/var/lib/nixlab/linkding/ld-data/` on `mymaster` (running natively, per `runtime = "native"` above) and `chown` it to match.

**Switch over:**

1. `nixlab render` to preview both (`./result/vaultwarden`, `./result/linkding`), then push.
2. Check `https://vaultwarden.<domain>` and `https://linkding.<domain>` work, with your old data.
3. Point `vault.example.com` and `bookmarks.example.com` at nixlab, or just start using the new addresses.
4. Delete the old NPM/Traefik/Caddy entries and compose stack once a backup has run.

## What isn't automatic yet

Everything above is a manual, one-time copy: there's no detector yet that reads a whole compose file and proposes the catalog matches, data moves and secrets for you. That's `nixlab import compose`, planned on the [roadmap](./roadmap.md#moving-to-nixlab-from-elsewhere), alongside a general data importer and secrets/DNS/proxy importers. No date is set for it yet; this page is the way until then.
