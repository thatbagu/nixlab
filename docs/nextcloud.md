# Nextcloud

Files, calendar and contacts, from the [App Catalog](./catalog.md):

```nix
# vars.nix
apps.nextcloud.enable = true;
```

It's nixpkgs' Nextcloud module (`services.nextcloud`, Nextcloud 33), with its own PostgreSQL and Redis inside the [app](./glossary.md#app): on Kubernetes the whole of it runs in one pod, booted under systemd (a [NixOS image](./glossary.md#nixos-image): allow it with `apps.nextcloud.nixosImage = true`, or set `runtime = "native"`), without Kubernetes [natively](./glossary.md#native) on your first master. It's at `https://nextcloud.<domain>`.

## Who reaches it

Only your VPN users, through the VPN (`exposure = "vpn"`, the default): the VPN's Caddy serves `nextcloud.<domain>` on the VPN server's address, Pi-hole resolves it there, and nothing public answers for it. That needs the VPN (`vpn.enable`). To keep it to some VPN groups, or to open it to your LAN:

```nix
apps.nextcloud = {
  enable = true;
  nixosImage = true;
  vpnGroups = [ "family" ]; # only these groups' users
  # exposure = "lan";       # or: your LAN and the VPN, through the gateway
};
```

Without Kubernetes, VPN-only apps need nixlab's native VPN; otherwise use `exposure = "lan"`.

## Signing in

The admin account is `admin`, for emergencies; its password is a generated secret, like the platform's (the Secret `nextcloud-admin-account`, made by your next push to `main`, or now by `nixlab secrets sync`):

```bash
nixlab secrets get nextcloud_admin_account_password
```

At every start Nextcloud's admin password is set to it if it isn't (an install from before, which made its own; a dump restored), so that's always the one. To change it: `nixlab secrets set nextcloud_admin_account_password`, then push; it applies when the app restarts (on Kubernetes its pod restarts by itself; natively, when the [node](./glossary.md#node) switches).

### Single sign-on

With [`sso.enable`](./sso.md) (on Kubernetes), Nextcloud gets [user_oidc](https://github.com/nextcloud/user_oidc) and a [provider](./glossary.md#provider) named `VPN` against Dex, set up (or updated) at every start: its login page has "Log in with VPN", which signs VPN users in without a password. A VPN user's first login makes their account:

- Its user id is a hash of the provider and their VPN user name (user_oidc's `unique-uid`), shown with their name. It's never an existing account's id, so no VPN user can sign in as `admin` (or any local account) by being named like it.
- The admin account keeps its password login (Nextcloud's login page still has the form).

`apps.nextcloud.sso = false` leaves it out.

## Settings

| Setting | What it does |
|---|---|
| `apps.nextcloud.dataSize` | The size of its files' volume on Kubernetes (default `"50Gi"`). The database and its dumps get 10Gi each. |
| `apps.nextcloud.native` | Any `services.nextcloud` setting, over the catalog's: apps, `maxUploadSize`, mail, `settings.*` (config.php), the package. |

For example, more apps from nixpkgs:

```nix
apps.nextcloud.native.services.nextcloud = {
  extraApps = { inherit (pkgs.nextcloud33Packages.apps) calendar contacts; };
  maxUploadSize = "16G";
};
```

(`apps.nextcloud.native` is data in `vars.nix`: for `pkgs`, set it from a NixOS module of your own, `extraNixosModules`, or an app module.)

What the catalog sets: `hostName`, HTTPS links (`overwriteprotocol`, `overwrite.cli.url`), the database (`database.createLocally`, PostgreSQL over its socket), Redis (`configureRedis`), the admin account, the proxies it trusts for the client's address (`trusted_proxies`: the pod network on Kubernetes; natively this node, the pod network and your nodes' addresses), its port (8380) and a maintenance window from 01:00 UTC.

**Upgrades** follow nixpkgs, one major version at a time (Nextcloud can't skip one): the catalog pins the version, and moves it on with nixpkgs.

## Managing it

Nextcloud is configured by nixlab, not by hand: what you'd do with its command line (`occ`) has a declarative way.

- **Settings, apps, mail:** `apps.nextcloud.native` (above), applied at every start.
- **Users:** [single sign-on](./glossary.md#sso) makes VPN users' accounts at their first login; `admin` is for emergencies (`nixlab secrets get nextcloud_admin_account_password`).
- **Is it up:** `nixlab status`.
- **What it says:** `nixlab logs nextcloud` (`-f` to follow); natively `nixlab logs nextcloud <unit>` for one of its units (`nextcloud-setup`, `nextcloud-cron`).
- **Back to a dump of its database:** `nixlab restore --db nextcloud` (below).

## Backups and restoring

Its state is three paths (on Kubernetes, three volumes): `/var/lib/nextcloud` (the files and config), `/var/lib/postgresql` (the live database) and `/var/lib/nextcloud-dumps`. The database is dumped every hour (`pg_dump`, the latest kept, with the database's id next to it), and [per-app backups](./backups.md#per-app-backups) back up the files and the dumps, not the live database: a copy of it taken while it runs isn't consistent.

**Restoring is by itself** in the common cases. At every start, before Nextcloud, the app checks its database: if it's empty (its volume lost), or isn't the one the dumps are of (a new cluster, the files and dumps restored into it: `nixlab restore-all`, or `nixlab reinstall --new-cluster`), it's replaced by the dump. So restore the files and the dumps, and Nextcloud comes back with them.

**Going back to a dump on purpose** (e.g. after a bad app upgrade, the database still there):

```bash
nixlab restore --db nextcloud                                   # its latest dump
nixlab restore --db --as-of 2026-12-01T03:00:00Z nextcloud      # the dump as it was then
```

With `--as-of`, the dumps are restored to that time first. At its next start (it restarts right away), the database is replaced by the dump, then Nextcloud runs its repair and gives its data a new fingerprint, so sync clients re-check their files instead of deleting newer local copies. On Kubernetes or natively alike.

Nextcloud's own [backup guide](https://docs.nextcloud.com/server/latest/admin_manual/maintenance/backup.html) applies too.

## Switching its runtime

Changing `apps.nextcloud.runtime` carries its data across, like any app's ([Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native): per-app backups to S3 needed), both ways and whichever [Kubernetes side](./glossary.md#kubernetes-side) it has:

- **Native and its NixOS image** (the default Kubernetes side) have the same layout: its three volumes go as they are.
- **Native and the [chart](./glossary.md#chart)** (`apps.nextcloud.kubernetesSide = "chart"`) don't: the chart has one volume (`html/`, `config/`, `data/`, `custom_apps/`, ... as its subPaths) and its database in a PostgreSQL of its own next to it. So the switch converts:
  - **its files**: moved into the side it reaches's layout (apps from the app store between `store-apps/` and `custom_apps/`; on the chart the [image](./glossary.md#image)'s own Nextcloud in `html/`, the same release, so it starts on your data without installing over it);
  - **its configuration**: `config.php` keeps what's yours (its instance id, secret, your settings) and drops what each side sets for itself (the database, the data directory, trusted domains and proxies, caches, apps' paths, logging); the side it reaches sets those from its own settings (natively the NixOS module; on the chart its environment, read by a `nixlab-chart.config.php` next to it, and the chart's own config files);
  - **its database**: dumped where it leaves (natively the dump Nextcloud's last stop took, as it stopped: `/var/lib/nextcloud-dumps/stopped` says it's that one; on the chart, `pg_dump` of its database) and loaded where it arrives, carried in the files' volume (`.nixlab-db/`), so it's in the app's own backups too. Natively the database's and its dumps' volumes are native only: the chart has none of them. While Nextcloud runs natively, the chart's database isn't served (no pod): only its volume stays, at rest, for the switch back, whose retire step starts a server of its own on it for the dump. Loading the chart's dump (PostgreSQL 17's `pg_dump`) into an older native PostgreSQL leaves out only the session settings that release added (`transaction_timeout`), and runs in one transaction that stops at the first error: all of it or none, and Nextcloud doesn't start on a partial database.

  If Nextcloud didn't stop cleanly natively (no `stopped` mark), the switch to the chart holds, saying so: run it natively again and switch once it stopped, or create `/var/lib/nextcloud-dumps/stopped` to hand over its latest (hourly) dump as it is.
- **After every switch**, before it serves anyone, Nextcloud runs its own steps on the side it reached: maintenance mode off, a new data fingerprint (sync clients re-check their files rather than delete newer local copies), its files rescanned (its file cache is the database's, which may be older than the files: an hourly dump, a crash), and its repair. Natively and in its NixOS image `nextcloud-restored` does it; on the chart its `ops` sidecar.

Changing `kubernetesSide` while Nextcloud runs on Kubernetes isn't a [runtime](./glossary.md#runtime) switch: nothing converts it, and each side refuses the other's layout, saying so. Go through native: `runtime = "native"`, then back with the new side.

## From the built-in Nextcloud

nixlab's earlier built-in Nextcloud (`nextcloud.enable`, the Helm chart, header login with `nextcloudUser`) is gone. The catalog's is a new install, with no migration tool:

1. On the old one, back up your files (and calendars and contacts) with Nextcloud's own tools: the desktop client's sync folder, or WebDAV for files; Calendar and Contacts export `.ics` and `.vcf`.
2. Remove the built-in one's settings: `nextcloud = { ... }`, and replace your VPN users' `nextcloudUser` with `ssoUser` (the same value: one identity for a person's devices, now in every SSO app). The [render](./glossary.md#render) no longer refuses them: `nextcloud` only warns that it isn't a nixlab setting, and `nextcloudUser` is ignored, so check that you renamed it. Add `apps.nextcloud.enable = true` (and `sso.enable = true` for the login by VPN).
3. Push; once it's up, sign in (single sign-on, or the admin password above) and restore: upload the files (or let the desktop client sync them back), import the `.ics` and `.vcf` files.

The built-in one's volumes (`nextcloud-nextcloud`, `data-nextcloud-db-0` and `nextcloud-db-dumps`, in the namespace `nextcloud`, which the new one uses too) are kept when it goes: delete them once you've restored. Until then the app `nextcloud` shows OutOfSync in Argo CD (a volume it no longer renders, which it never deletes). What else upgrading from v0.33.0 needs on the cluster: [Upgrading from v0.33.0](./updates-basics.md#upgrading-from-v0330).
