<!-- Generated from catalog/ by catalog/_page.nix: don't edit by hand.
     Regenerate: nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md -->
# App Catalog

Popular self-hosted apps, each turned on with one line in `vars.nix`:

```nix
apps.jellyfin.enable = true;
```

Each app is then at `https://<name>.<domain>` through the gateway (or the `host` you give it), with its data kept and backed up like any app. How it runs follows your lab:

- **With Kubernetes** (`kubernetes.enable`, the default): as a pod, with failover and replicated storage.
- **Without Kubernetes:** natively, as a NixOS service on your first master (or the `node` you give it).

An app with a Kubernetes side of its own (`chart` or `image` in the Runs column) runs its upstream Helm chart or official image there, with the same defaults as its NixOS form. One without (`NixOS image` in the Runs column) runs on Kubernetes only if you allow it, as a fallback: `apps.<name>.nixosImage = true` runs its NixOS configuration, booted under systemd, in a pod ([NixOS images](#nixos-images)). Otherwise, in a lab with Kubernetes, turning it on is an error until you pick: `runtime = "native"`, or `nixosImage = true`.

`apps.<name>.runtime` picks the other one for an app (e.g. a native Jellyfin on the node with the GPU, in a Kubernetes lab). An app that runs only natively runs natively next to k3s by itself (no failover: `nixlab status` notes it); one that runs only on Kubernetes needs `kubernetes.enable`.

Every app here is tested: it comes up, answers over HTTPS through the gateway, and again after a restart (`vm-catalog-*`).

| Setting | What it does |
|---|---|
| `apps.<name>.enable` | Run it. |
| `apps.<name>.host` | Where it's reached (default `<name>.<domain>`). |
| `apps.<name>.runtime` | `"kubernetes"` or `"native"` (default: kubernetes when the lab runs k3s). |
| `apps.<name>.node` | The node it runs on, by hostname (natively: default the first master; on Kubernetes: pins it). |
| `apps.<name>.native` | Your NixOS settings for it, over the entry's: natively, and in its NixOS image on Kubernetes. |
| `apps.<name>.nixosImage` | For an app without a Kubernetes side of its own (`NixOS image` in the Runs column): `true` allows it on Kubernetes as a NixOS image. Ignored (with a warning) for one that has one. |
| `apps.<name>.kubernetes` | For an app with a Kubernetes side of its own (`chart` or `image` in the Runs column): your Helm values, or `nixlab.webApp` arguments (`env`, `args`, ...), over the entry's. |
| `apps.<name>.exposure` | Who can reach it: `"public"` (anyone), `"lan"` (your LAN and the VPN), `"vpn"` (only VPN users, through the VPN: needs `vpn.enable`) or `"none"` (no route). Default: the app's own (the "Reached by" column below), or `"public"` for a host under one of `edge.domains`. See [Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure). |
| `apps.<name>.vpnGroups` | With `exposure = "vpn"`: only these VPN groups' users (`[ "family" ]`); default every VPN user. |
| `apps.<name>.auth` | `true`: a login page in front ([vars.nix `auth`](./adding-charts.md#requiring-a-login)), on Kubernetes. For apps without a login of their own, reached only from a browser. |
| `apps.<name>.sso` | For the apps with "yes" in the SSO column: with [single sign-on](./sso.md) (`sso.enable`), on Kubernetes, the app signs VPN users in through it, set up by nixlab (its client registered with Dex, its secret generated). On by default there; `false` turns it off. |

### Changing anything else

Each runtime has its own overrides, in its own words, over the entry's values (which are defaults), so you set only what you want different:

- `apps.<name>.native`: NixOS settings, merged into the app's NixOS service: natively on its node, or in its NixOS image on Kubernetes (`kubernetes (NixOS image)` in the Runs column).
- `apps.<name>.kubernetes`: for an app with a Kubernetes side of its own (`kubernetes (chart)` or `kubernetes (image)`): Helm values over the entry's for a chart, `nixlab.webApp` arguments (`env`, `args`, `resources`, ...) for an image.

```nix
apps.vaultwarden = {
  enable = true;
  # Natively (its NixOS module):
  native.services.vaultwarden.config = { SMTP_HOST = "smtp.example.com"; SMTP_FROM = "vault@example.com"; };
  # On Kubernetes (its image's environment):
  kubernetes.env = { SMTP_HOST = "smtp.example.com"; SMTP_FROM = "vault@example.com"; };
};
```

An override for the side an app doesn't run on is kept (it applies once you switch) and warned about at build time. The NixOS options are the app's module's (search them at [search.nixos.org/options](https://search.nixos.org/options)). For anything beyond settings: natively, a NixOS module of your own in `flake.nix` (`extraNixosModules`); for the Kubernetes objects, an app module of your own in `apps/` (it can set `applications.<name>`).

### Entries of your own

An app nixlab doesn't have, or your own take on one it has: a file in your repo's `catalog/` (mkFlake picks the directory up: `extraCatalog`), in the same format as nixlab's, wins over nixlab's entry of the same name. See [Writing a catalog entry](./catalog-entries.md).

### NixOS images

An app without a Kubernetes side of its own can still run on Kubernetes, if you allow it (`apps.<name>.nixosImage = true`): its NixOS configuration (the entry's, with your `apps.<name>.native`) becomes a container image whose entrypoint is systemd, built on your nodes (no registry), with its data at the same paths as natively. So every unit runs as it does natively: its timers, restarts, ordering, credentials and sandboxing (what systemd can apply in a container). `nixlab status`, `nixlab status --offline` and the Deployment's label `nixlab.dev/kind: nixos-image` say which apps run this way.

**The nodes switch by themselves when you turn on or change an app with a NixOS image.** Each node builds the image when it switches to your configuration (it's never pulled: it's in no registry), but your apps' render reaches the cluster within minutes of a push, before the nodes' nightly upgrade, so the new pod first waits in `ErrImageNeverPull`. Within a few minutes the node it's on notices, switches to `main` by itself, and the pod starts (nightly mode with Kubernetes: `autoUpgrade.imageSwitch`, on by default; no reboot, and not while the rollout is held). That switch brings all of `main` to that node, not only the image: other changes you pushed reach it then rather than at night. `nix run .#upgrade` does it at once, on every node. A change that rebuilds the image (the entry's, your `apps.<name>.native`, a new nixlab or nixpkgs) goes the same way; with `autoUpgrade.mode = "continuous"` the nodes switch to every commit anyway. Until the node has it, `nixlab status` says `catalog image <app>:<tag> ... is not on its node yet`; if it still hasn't after 15 minutes (the switch failed, or `imageSwitch = false`), the alert `NixlabCatalogImageMissing` fires. See [Updates](./updates.md#a-missing-catalog-image-switches-the-node).

To see what its units do: `nixlab logs <app>` (`-f` to follow): its pod's console, the journal of the whole system.

The pod gets no privileges: the default capabilities, no privilege escalation, the RuntimeDefault seccomp profile. What systemd needs beyond a plain container is a writable cgroup of its own (only its own: a private cgroup namespace, which can't raise its limits): a containerd runtime on every Kubernetes node gives it, `nixlab-systemd`, picked by the RuntimeClass of the same name. The pod has a terminal (the journal: `kubectl logs`), `/run` and `/tmp` of its own, and a minute to stop its units; its health path restarts it when the app stops answering.

Without the privilege to make mount namespaces, systemd can't apply these unit settings, and an app using one is refused at build time, naming the unit and the setting (override it in `apps.<name>.native`, or run the app natively): `DynamicUser`, `TemporaryFileSystem`, `BindPaths`, `BindReadOnlyPaths`, `RootDirectory`, `RootImage`, `MountImages`, `ExtensionImages`, `ExtensionDirectories` (`BindPaths` and `BindReadOnlyPaths` binding a path onto another). Sandboxing that needs one (`ProtectSystem`, `PrivateTmp`, ...) is skipped by systemd, the pod's own isolation holding instead; `PrivateUsers` is turned off.


## Development

| App | What it is | Runs | Reached by | SSO | nixlab's settings for it |
|---|---|---|---|---|---|
| [Forgejo](#app-forgejo) | Git hosting (Forgejo), with pull mirrors of other repositories if you list them. | native, kubernetes (chart) | lan | yes | `mirrors` (list of string, default `[]`): Repositories to keep mirrored, as clone URLs. They're owned by the account "nixlab", whose password is `nixlab secrets get forgejo_admin_account_password`. |

## Files

| App | What it is | Runs | Reached by | SSO | nixlab's settings for it |
|---|---|---|---|---|---|
| [Nextcloud](#app-nextcloud) | Files, calendar and contacts (Nextcloud), with its PostgreSQL and Redis inside the app. The account "admin" is for emergencies (single sign-on signs VPN users in): its password is `nixlab secrets get nextcloud_admin_account_password`. See [nextcloud](./nextcloud.md). | native, kubernetes (NixOS image) | vpn | yes | `dataSize` (string, default `"50Gi"`): The size of its files' volume on Kubernetes.<br>`kubernetesSide` (one of "nixosImage", "chart", default `"nixosImage"`): Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official nextcloud/helm chart, opt-in: not proven enough yet to be the default). A runtime switch between the native side and the chart carries its data: its files converted between the two layouts, its database as a dump (docs/nextcloud.md). Changing this setting while Nextcloud runs on Kubernetes isn't a runtime switch: go through native. |

## Media

| App | What it is | Runs | Reached by | SSO | nixlab's settings for it |
|---|---|---|---|---|---|
| [Jellyfin](#app-jellyfin) | Stream your movies, shows and music to any device. Its account "admin" is made at its first start: its password is `nixlab secrets get jellyfin_admin_account_password` (change it in its settings after, if you like). | native, kubernetes (image) | lan |  |  |

## Monitoring

| App | What it is | Runs | Reached by | SSO | nixlab's settings for it |
|---|---|---|---|---|---|
| [Uptime Kuma](#app-uptime-kuma) | Watch your sites and services, with notifications when one goes down. Its account "admin" is made at its first start: its password is `nixlab secrets get uptime_kuma_admin_account_password` (change it in its settings after, if you like). | native, kubernetes (image) | lan |  |  |

## Privacy

| App | What it is | Runs | Reached by | SSO | nixlab's settings for it |
|---|---|---|---|---|---|
| [Signal Proxy](#app-signal-proxy) | A Signal TLS proxy at signal.&lt;domain&gt;, for people where Signal is blocked (needs Cloudflare). | kubernetes | public |  |  |
| [Telegram Proxy](#app-telegram-proxy) | A Telegram proxy on port 443, disguised as HTTPS, for people where Telegram is blocked. | kubernetes | public |  |  |

## Security

| App | What it is | Runs | Reached by | SSO | nixlab's settings for it |
|---|---|---|---|---|---|
| [Vaultwarden](#app-vaultwarden) | Password manager, compatible with the Bitwarden apps. | native, kubernetes (image) | vpn | yes |  |


## Apps

One section per app, each with its own settings (if it has any), the settings every app has (with this one's own values) and its data.

<a id="app-forgejo"></a>
### Forgejo

Git hosting (Forgejo), with pull mirrors of other repositories if you list them.

[Homepage](https://forgejo.org).

```nix
apps.forgejo.enable = true;
```

**Its own settings**

| Setting | Type | Default | Description |
|---|---|---|---|
| [`mirrors`](options/apps.html#apps.forgejo.mirrors) | list of string | `[]` | Repositories to keep mirrored, as clone URLs. They're owned by the account "nixlab", whose password is `nixlab secrets get forgejo_admin_account_password`. |

**Settings every app has**

| Setting | For Forgejo |
|---|---|
| [`runtime`](options/apps.html#apps.forgejo.runtime) | native, kubernetes |
| [`exposure`](options/apps.html#apps.forgejo.exposure) | default `"lan"` |
| [`auth`](options/apps.html#apps.forgejo.auth) | off by default |
| [`sso`](options/apps.html#apps.forgejo.sso) | on by default |
| [`allowFrom`](options/apps.html#apps.forgejo.allowFrom) | none by default |
| [`calls`](options/apps.html#apps.forgejo.calls) | none by default |
| [`vpnGroups`](options/apps.html#apps.forgejo.vpnGroups) | every VPN user by default |

**Its data**

| Volume | Size | Backed up |
|---|---|---|
| `var-lib-forgejo` | `10Gi` | yes |

<a id="app-jellyfin"></a>
### Jellyfin

Stream your movies, shows and music to any device. Its account "admin" is made at its first start: its password is `nixlab secrets get jellyfin_admin_account_password` (change it in its settings after, if you like).

[Homepage](https://jellyfin.org).

```nix
apps.jellyfin.enable = true;
```

**Settings every app has**

| Setting | For Jellyfin |
|---|---|
| [`runtime`](options/apps.html#apps.jellyfin.runtime) | native, kubernetes |
| [`exposure`](options/apps.html#apps.jellyfin.exposure) | default `"lan"` |
| [`auth`](options/apps.html#apps.jellyfin.auth) | off by default |
| [`allowFrom`](options/apps.html#apps.jellyfin.allowFrom) | none by default |
| [`calls`](options/apps.html#apps.jellyfin.calls) | none by default |
| [`vpnGroups`](options/apps.html#apps.jellyfin.vpnGroups) | every VPN user by default |

**Its data**

| Volume | Size | Backed up |
|---|---|---|
| `cache` | `2Gi` | no |
| `var-lib-jellyfin` | `10Gi` | yes |

<a id="app-nextcloud"></a>
### Nextcloud

Files, calendar and contacts (Nextcloud), with its PostgreSQL and Redis inside the app. The account "admin" is for emergencies (single sign-on signs VPN users in): its password is `nixlab secrets get nextcloud_admin_account_password`.

[Homepage](https://nextcloud.com) · [Guide](./nextcloud.md).

```nix
apps.nextcloud.enable = true;
```

**Its own settings**

| Setting | Type | Default | Description |
|---|---|---|---|
| [`dataSize`](options/apps.html#apps.nextcloud.dataSize) | string | `"50Gi"` | The size of its files' volume on Kubernetes. |
| [`kubernetesSide`](options/apps.html#apps.nextcloud.kubernetesSide) | one of "nixosImage", "chart" | `"nixosImage"` | Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official nextcloud/helm chart, opt-in: not proven enough yet to be the default). A runtime switch between the native side and the chart carries its data: its files converted between the two layouts, its database as a dump (docs/nextcloud.md). Changing this setting while Nextcloud runs on Kubernetes isn't a runtime switch: go through native. |

**Settings every app has**

| Setting | For Nextcloud |
|---|---|
| [`runtime`](options/apps.html#apps.nextcloud.runtime) | native, kubernetes |
| [`exposure`](options/apps.html#apps.nextcloud.exposure) | default `"vpn"` |
| [`auth`](options/apps.html#apps.nextcloud.auth) | off by default |
| [`sso`](options/apps.html#apps.nextcloud.sso) | on by default |
| [`allowFrom`](options/apps.html#apps.nextcloud.allowFrom) | none by default |
| [`calls`](options/apps.html#apps.nextcloud.calls) | none by default |
| [`vpnGroups`](options/apps.html#apps.nextcloud.vpnGroups) | every VPN user by default |

**Its data**

| Volume | Size | Backed up |
|---|---|---|
| `var-lib-nextcloud` | `50Gi` | yes |
| `var-lib-nextcloud-dumps` | `10Gi` | yes |
| `var-lib-postgresql` | `10Gi` | no |

<a id="app-signal-proxy"></a>
### Signal Proxy

A Signal TLS proxy at signal.&lt;domain&gt;, for people where Signal is blocked (needs Cloudflare).

[Homepage](https://github.com/signalapp/Signal-TLS-Proxy).

```nix
apps.signal-proxy.enable = true;
```

**Settings every app has**

| Setting | For Signal Proxy |
|---|---|
| [`runtime`](options/apps.html#apps.signal-proxy.runtime) | kubernetes |
| [`exposure`](options/apps.html#apps.signal-proxy.exposure) | default `"public"` |
| [`auth`](options/apps.html#apps.signal-proxy.auth) | off by default |
| [`allowFrom`](options/apps.html#apps.signal-proxy.allowFrom) | none by default |
| [`calls`](options/apps.html#apps.signal-proxy.calls) | none by default |
| [`vpnGroups`](options/apps.html#apps.signal-proxy.vpnGroups) | every VPN user by default |

<a id="app-telegram-proxy"></a>
### Telegram Proxy

A Telegram proxy on port 443, disguised as HTTPS, for people where Telegram is blocked.

[Homepage](https://github.com/9seconds/mtg).

```nix
apps.telegram-proxy.enable = true;
```

**Settings every app has**

| Setting | For Telegram Proxy |
|---|---|
| [`runtime`](options/apps.html#apps.telegram-proxy.runtime) | kubernetes |
| [`exposure`](options/apps.html#apps.telegram-proxy.exposure) | default `"public"` |
| [`auth`](options/apps.html#apps.telegram-proxy.auth) | off by default |
| [`allowFrom`](options/apps.html#apps.telegram-proxy.allowFrom) | none by default |
| [`calls`](options/apps.html#apps.telegram-proxy.calls) | none by default |
| [`vpnGroups`](options/apps.html#apps.telegram-proxy.vpnGroups) | every VPN user by default |

<a id="app-uptime-kuma"></a>
### Uptime Kuma

Watch your sites and services, with notifications when one goes down. Its account "admin" is made at its first start: its password is `nixlab secrets get uptime_kuma_admin_account_password` (change it in its settings after, if you like).

[Homepage](https://github.com/louislam/uptime-kuma).

```nix
apps.uptime-kuma.enable = true;
```

**Settings every app has**

| Setting | For Uptime Kuma |
|---|---|
| [`runtime`](options/apps.html#apps.uptime-kuma.runtime) | native, kubernetes |
| [`exposure`](options/apps.html#apps.uptime-kuma.exposure) | default `"lan"` |
| [`auth`](options/apps.html#apps.uptime-kuma.auth) | off by default |
| [`allowFrom`](options/apps.html#apps.uptime-kuma.allowFrom) | none by default |
| [`calls`](options/apps.html#apps.uptime-kuma.calls) | none by default |
| [`vpnGroups`](options/apps.html#apps.uptime-kuma.vpnGroups) | every VPN user by default |

**Its data**

| Volume | Size | Backed up |
|---|---|---|
| `app-data` | `2Gi` | yes |

<a id="app-vaultwarden"></a>
### Vaultwarden

Password manager, compatible with the Bitwarden apps.

[Homepage](https://github.com/dani-garcia/vaultwarden).

```nix
apps.vaultwarden.enable = true;
```

**Settings every app has**

| Setting | For Vaultwarden |
|---|---|
| [`runtime`](options/apps.html#apps.vaultwarden.runtime) | native, kubernetes |
| [`exposure`](options/apps.html#apps.vaultwarden.exposure) | default `"vpn"` |
| [`auth`](options/apps.html#apps.vaultwarden.auth) | off by default |
| [`sso`](options/apps.html#apps.vaultwarden.sso) | on by default |
| [`allowFrom`](options/apps.html#apps.vaultwarden.allowFrom) | none by default |
| [`calls`](options/apps.html#apps.vaultwarden.calls) | none by default |
| [`vpnGroups`](options/apps.html#apps.vaultwarden.vpnGroups) | every VPN user by default |

**Its data**

| Volume | Size | Backed up |
|---|---|---|
| `data` | `1Gi` | yes |

## Getting started

For an entry without one, the table above and its settings are all there is.

### forgejo

1. `apps.forgejo.enable = true;` brings it up at `https://forgejo.<domain>`.
2. Sign in as `nixlab`, an admin it makes for itself; its password is in `/var/lib/forgejo/nixlab-admin-password`. Sign-ups are closed unless single sign-on is on, which lets VPN users in.
3. List repositories to mirror in `apps.forgejo.mirrors`: it creates and keeps them in sync hourly, owned by `nixlab`.

### jellyfin

1. `apps.jellyfin.enable = true;` brings it up at `https://jellyfin.<domain>`.
2. Add your libraries from its own setup wizard on first visit: nixlab doesn't configure Jellyfin itself, only runs it.

### nextcloud

1. `apps.nextcloud.enable = true;` brings it up at `https://nextcloud.<domain>`, reachable only through the VPN by default (`exposure = "vpn"`).
2. Sign in as `admin`, for emergencies: get its password with `nixlab secrets get nextcloud_admin_account_password`. With single sign-on, VPN users sign in with "Log in with VPN" instead.

- See [nextcloud](./nextcloud.md) for its backups and moving from another instance.

### signal-proxy

1. `apps.signal-proxy.enable = true;` needs Cloudflare (`cloudflare.enable`) for its certificate.
2. It's public by nature, a proxy for people elsewhere where Signal is blocked: give them `signal.<domain>` as a TLS proxy in the Signal app's settings.

### telegram-proxy

1. `apps.telegram-proxy.enable = true;` shares port 443 with the gateway, behind the edge proxy, with no native counterpart.
2. Share `telegram.<domain>:443` with the secret `"ee" + <nixlab secrets get telegram_proxy_secret> + hex("www.google.com")`, for people where Telegram is blocked.

### uptime-kuma

1. `apps.uptime-kuma.enable = true;` brings it up at `https://uptime-kuma.<domain>`.
2. Sign in as `admin`, made at its first start: get its password with `nixlab secrets get uptime_kuma_admin_account_password` (change it in its settings after, if you like), then add what you want watched.

### vaultwarden

1. `apps.vaultwarden.enable = true;` brings it up at `https://vaultwarden.<domain>`, reachable only through the VPN by default (`exposure = "vpn"`).
2. Point the Bitwarden apps at it as a self-hosted server. With single sign-on, VPN users sign in through it.

## Data and switching

Each app's data is its volumes: on Kubernetes each one is the claim `<app>-<volume>` nixlab makes (a chart is given it through one of its values), natively a path on its node; both sides back it up into the same restic repository, `<namespace>-<app>-<volume>`. When an app's `runtime` changes, its data goes along ([Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)): the side it leaves hands each volume over, the side it reaches restores it before the app starts. What an app needs beyond that is in its entry's `catalog/handover/<name>.nix` (the Overrides column), and `apps.<name>.handover` adds yours.

| App | Volume | Natively | On Kubernetes | Overrides | Moves |
|---|---|---|---|---|---|
| forgejo | `var-lib-forgejo` (10Gi) | `/var/lib/forgejo` | `/data` | claims: `var-lib-forgejo` → `persistence.claimName`; `var-lib-forgejo` owned by `1000:1000` on Kubernetes | yes |
| jellyfin | `cache` (2Gi, not backed up) | `/var/cache/jellyfin` | `/cache` |  | yes |
|  | `var-lib-jellyfin` (10Gi) | `/var/lib/jellyfin` | `/config` |  |  |
| nextcloud | `var-lib-nextcloud` (50Gi) | `/var/lib/nextcloud` | `/var/lib/nextcloud` | claims: `var-lib-nextcloud` → `persistence.existingClaim`; `var-lib-nextcloud` owned by `nextcloud:nextcloud` natively; `var-lib-nextcloud` leaves out `config/override.config.php`; converted (`var-lib-nextcloud`) | yes |
|  | `var-lib-nextcloud-dumps` (10Gi) | `/var/lib/nextcloud-dumps` | `/var/lib/nextcloud-dumps` |  |  |
|  | `var-lib-postgresql` (10Gi, not backed up) | `/var/lib/postgresql` | `/var/lib/postgresql` |  |  |
| uptime-kuma | `app-data` (2Gi) | `/var/lib/uptime-kuma` | `/app/data` |  | yes |
| vaultwarden | `data` (1Gi) | `/var/lib/vaultwarden` | `/data` |  | yes |
