<!-- Generated from catalog/ by catalog/_page.nix: don't edit by hand.
     Regenerate: nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md -->
# App Catalog

Popular self-hosted apps, each turned on with one line in `vars.nix`. Pi-hole and the other ad-blocking DNS servers aren't here: every lab runs one as part of the core ([DNS provider](./choices.md#dns-provider-pi-hole-blocky-adguard-home-or-technitium-dns-server)).

## Built In

Every lab runs these already: a swappable provider of a core service (its own setting, and the alternatives), or a fixed platform service, turned on by its own switch. See [Choosing the Core](./choices.md) for the trade-offs.


### DNS

| Part | What it is | How it's chosen |
|---|---|---|
| [AdGuard Home](https://adguard.com/en/adguard-home/overview.html) | Network-wide DNS and ad blocking with a web UI and query log, declarative (every setting from the render). | dns.provider = "adguard"; Alternatives: Blocky, Pi-hole, Technitium DNS Server. |
| [Blocky](https://0xerr0r.github.io/blocky/) | A lightweight, stateless DNS proxy that blocks ads; no UI, no volume, every name from the render. | dns.provider = "blocky"; Alternatives: AdGuard Home, Pi-hole, Technitium DNS Server. |
| [Pi-hole](https://pi-hole.net/) | Network-wide DNS and ad blocking with a web UI and query log; the lab's default DNS server. | dns.provider = "pihole"; Alternatives: AdGuard Home, Blocky, Technitium DNS Server. |
| [Technitium DNS Server](https://technitium.com/dns/) | A DNS server with a web UI and query log, configured entirely through its own HTTP API. | dns.provider = "technitium"; Alternatives: AdGuard Home, Blocky, Pi-hole. |

### Gateway

| Part | What it is | How it's chosen |
|---|---|---|
| [Cilium](https://cilium.io/) | Serves the Kubernetes Gateway API with its own eBPF-based gateway instead of Traefik. | gateway.implementation = "cilium"; Alternatives: Traefik. |
| [Traefik](https://traefik.io/traefik/) | Serves the Kubernetes Gateway API: HTTPRoutes, certificates and the lan allow-list, as a middleware. | gateway.implementation = "traefik"; Alternatives: Cilium. |

### GitOps

| Part | What it is | How it's chosen |
|---|---|---|
| [Argo CD](https://argo-cd.readthedocs.io/) | Deploys everything from Git with a web UI: sync status, diffs, and a manual or automatic apply. | gitops.engine = "argocd"; Alternatives: Flux. |
| [Flux](https://fluxcd.io/) | Deploys everything from Git, lighter than Argo CD, with no web UI of its own. | gitops.engine = "flux"; Alternatives: Argo CD. |

### Network

| Part | What it is | How it's chosen |
|---|---|---|
| [Cilium](https://cilium.io/) | eBPF pod network: replaces kube-proxy, enforces network policy, and gives services their own addresses. | network.stack = "cilium"; Alternatives: flannel + MetalLB. |
| [flannel + MetalLB](https://github.com/flannel-io/flannel) | k3s' built-in pod network (VXLAN), with MetalLB giving services fixed LAN addresses. | network.stack = "flannel"; Alternatives: Cilium. |

### Platform

| Part | What it is | How it's chosen |
|---|---|---|
| [Per-app backups](https://volsync.readthedocs.io/) | Each app's own volumes, with restic, to S3: what carries data between runtimes. | Turned on with `backups.apps.enable`. |
| [Volume backups](https://rclone.org/) | Longhorn's volume backups, to S3 or NFS, nightly. | Turned on with `backups.enable`. |
| [Internal CA](https://cert-manager.io/docs/configuration/selfsigned/) | Downloads the internal CA's certificate, when it's in use. | Turned on with `certManager.caPage.enable`. Only without cloudflare.enable. |
| [cert-manager](https://cert-manager.io/) | Certificates for every route: Let's Encrypt (DNS-01), or the internal CA. | Turned on with `certManager.enable`. |
| [Dynamic DNS](https://www.cloudflare.com/) | Keeps Cloudflare's DNS records at your public IP, for public apps and the VPN's endpoint. | Turned on with `cloudflare.ddns.enable`. Needs cloudflare.enable too. |
| [Edge proxy](https://www.haproxy.org/) | The edge proxy: SNI routing in front of the gateway, by raw TCP. | Turned on with `edge.enable`. |
| [ExternalDNS](https://github.com/kubernetes-sigs/external-dns) | Publishes routed names to Pi-hole and Cloudflare at the address Kubernetes gives the gateway. | Turned on with `dns.enable`. Records go to Pi-hole with dns.provider = "pihole", and to Cloudflare with cloudflare.enable. |
| [Longhorn](https://longhorn.io/) | Replicated storage for every volume: a node dies, the volume is still there. | Turned on with `storage.enable`. |
| [MetalLB](https://metallb.io/) | Gives services (the gateway, Pi-hole, the VPN) a fixed LAN address, announced by L2. | Turned on with `metallb.enable`. |
| [Monitoring](https://grafana.com/) | Prometheus and Alertmanager on Kubernetes: the light flavor, or full (with Grafana). | Turned on with `monitoring.enable`. |
| [VPN](https://www.wireguard.com/) | WireGuard: your own VPN, per-user and per-group access, and single sign-on's Dex. | Turned on with `vpn.enable`. |

### Single sign-on

| Part | What it is | How it's chosen |
|---|---|---|
| [Authelia](https://www.authelia.com/) | Your own password and a second factor (TOTP or passkeys) for single sign-on, on Kubernetes or natively. | sso.provider = "authelia"; Alternatives: Dex, Kanidm. |
| [Dex](https://dexidp.io/) | Zero-click single sign-on over the VPN: vouches for a connected VPN user by address, no password of its own. | sso.provider = "dex"; Alternatives: Authelia, Kanidm. |
| [Kanidm](https://kanidm.com/) | Your own generated password, plus a passkey or TOTP as a credential of its own (not only a second factor), on Kubernetes or natively. | sso.provider = "kanidm"; Alternatives: Authelia, Dex. |


## Catalog Apps

Each is turned on like this:

```nix
apps.jellyfin.enable = true;
```

Each app is then at `https://<name>.<domain>` through the gateway (or the `host` you give it), with its data kept and backed up like any app. How it runs follows your lab:

- **With Kubernetes** (`kubernetes.enable`, the default): as a pod, with failover and replicated storage.
- **Without Kubernetes:** natively, as a NixOS service on your first master (or the `node` you give it).

An app with a Kubernetes side of its own (`chart` or `image` in the Runs column) runs its upstream Helm chart or official image there, with the same defaults as its NixOS form. One without (`NixOS image` in the Runs column) runs on Kubernetes only if you allow it, as a fallback: `apps.<name>.nixosImage = true` runs its NixOS configuration, booted under systemd, in a pod ([NixOS images](#nixos-images)). Otherwise, in a lab with Kubernetes, turning it on is an error until you pick: `runtime = "native"`, or `nixosImage = true`.

`apps.<name>.runtime` picks the other one for an app (e.g. a native Jellyfin on the node with the GPU, in a Kubernetes lab). An app that runs only natively runs natively next to k3s by itself (no failover: `nixlab status` notes it); one that runs only on Kubernetes needs `kubernetes.enable`.

Every app here is tested: it comes up, answers over HTTPS through the gateway, and again after a restart (`vm-catalog-*`).

The Tier column is each app's `meta.tier`: **popular** (full runtime switching - native and Kubernetes, carrying its data, both checked) or **standard** (one recommended form, no switching required). See [Writing a Catalog Entry](./catalog-entries.md#catalog-tiers) for what each requires and how a standard entry is promoted.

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

| App | What it is | Runs | Reached by | Tier | SSO | nixlab's settings for it |
|---|---|---|---|---|---|---|
| <a id="app-forgejo"></a>[Forgejo](./apps/forgejo.md) | Git hosting (Forgejo), with pull mirrors of other repositories if you list them. | native, kubernetes (chart) | lan | popular | yes | `mirrors` (list of string, default `[]`): Repositories to keep mirrored, as clone URLs. They're owned by the account "nixlab", whose password is `nixlab secrets get forgejo_admin_account_password`. |

## Files

| App | What it is | Runs | Reached by | Tier | SSO | nixlab's settings for it |
|---|---|---|---|---|---|---|
| <a id="app-nextcloud"></a>[Nextcloud](./apps/nextcloud.md) | Files, calendar and contacts (Nextcloud), with its PostgreSQL and Redis inside the app. The account "admin" is for emergencies (single sign-on signs VPN users in): its password is `nixlab secrets get nextcloud_admin_account_password`. See [nextcloud](./nextcloud.md). | native, kubernetes (NixOS image) | vpn | popular | yes | `dataSize` (string, default `"50Gi"`): The size of its files' volume on Kubernetes.<br>`kubernetesSide` (one of "nixosImage", "chart", default `"nixosImage"`): Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official nextcloud/helm chart, opt-in: not proven enough yet to be the default). A runtime switch between the native side and the chart carries its data: its files converted between the two layouts, its database as a dump (docs/nextcloud.md). Changing this setting while Nextcloud runs on Kubernetes isn't a runtime switch: go through native. |

## Home Automation

| App | What it is | Runs | Reached by | Tier | SSO | nixlab's settings for it |
|---|---|---|---|---|---|---|
| <a id="app-home-assistant"></a>[Home Assistant](./apps/home-assistant.md) | Your smart home's dashboard and automations. Finish its own setup (the "owner" account, your home's location) from its web page on first visit: nixlab only runs it. | native, kubernetes (image) | lan | popular |  |  |

## Media

| App | What it is | Runs | Reached by | Tier | SSO | nixlab's settings for it |
|---|---|---|---|---|---|---|
| <a id="app-audiobookshelf"></a>[Audiobookshelf](./apps/audiobookshelf.md) | Your audiobook and podcast server. Its account "root" is made at its first start: its password is `nixlab secrets get audiobookshelf_admin_account_password`. | native, kubernetes (image) | lan | popular | yes |  |
| <a id="app-immich"></a>[Immich](./apps/immich.md) | Back up and browse your photos and videos, with face recognition and search. The account "nixlab" (email admin@immich.local) is made at its first start: its password is `nixlab secrets get immich_admin_account_password`. | native, kubernetes (NixOS image) | lan | popular | yes | `kubernetesSide` (one of "nixosImage", "chart", default `"nixosImage"`): Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official immich-app/immich-charts chart, opt-in: its database can't be carried to or from native yet, docs/catalog-entries.md). Changing this setting while Immich runs on Kubernetes isn't a runtime switch: go through native.<br>`librarySize` (string, default `"100Gi"`): The size of its library (photos and videos) on Kubernetes. |
| <a id="app-jellyfin"></a>[Jellyfin](./apps/jellyfin.md) | Stream your movies, shows and music to any device. Its account "admin" is made at its first start: its password is `nixlab secrets get jellyfin_admin_account_password` (change it in its settings after, if you like). | native, kubernetes (image) | lan | popular |  |  |
| <a id="app-navidrome"></a>[Navidrome](./apps/navidrome.md) | Stream your music library, with the Subsonic API: any Subsonic-compatible app plays it. Make your own account from its own UI on first visit: its first account is its admin. | native, kubernetes (image) | lan | popular |  |  |

## Monitoring

| App | What it is | Runs | Reached by | Tier | SSO | nixlab's settings for it |
|---|---|---|---|---|---|---|
| <a id="app-uptime-kuma"></a>[Uptime Kuma](./apps/uptime-kuma.md) | Watch your sites and services, with notifications when one goes down. Its account "admin" is made at its first start: its password is `nixlab secrets get uptime_kuma_admin_account_password` (change it in its settings after, if you like). | native, kubernetes (image) | lan | popular |  |  |

## Privacy

| App | What it is | Runs | Reached by | Tier | SSO | nixlab's settings for it |
|---|---|---|---|---|---|---|
| <a id="app-signal-proxy"></a>[Signal Proxy](./apps/signal-proxy.md) | A Signal TLS proxy at signal.&lt;domain&gt;, for people where Signal is blocked (needs Cloudflare). | kubernetes | public | standard |  |  |
| <a id="app-telegram-proxy"></a>[Telegram Proxy](./apps/telegram-proxy.md) | A Telegram proxy on port 443, disguised as HTTPS, for people where Telegram is blocked. | kubernetes | public | standard |  |  |

## Security

| App | What it is | Runs | Reached by | Tier | SSO | nixlab's settings for it |
|---|---|---|---|---|---|---|
| <a id="app-vaultwarden"></a>[Vaultwarden](./apps/vaultwarden.md) | Password manager, compatible with the Bitwarden apps. | native, kubernetes (image) | vpn | popular | yes |  |


Each app has its own page, linked from the table above: how to turn it on, getting started, its own settings, the settings every app has (with its own values) and its data.

## Data and switching

Each app's data is its volumes: on Kubernetes each one is the claim `<app>-<volume>` nixlab makes (a chart is given it through one of its values), natively a path on its node; both sides back it up into the same restic repository, `<namespace>-<app>-<volume>`. When an app's `runtime` changes, its data goes along ([Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)): the side it leaves hands each volume over, the side it reaches restores it before the app starts. What an app needs beyond that is in its entry's `catalog/handover/<name>.nix` (the Overrides column), and `apps.<name>.handover` adds yours.

| App | Volume | Natively | On Kubernetes | Overrides | Moves |
|---|---|---|---|---|---|
| audiobookshelf | `data` (5Gi) | `/var/lib/audiobookshelf` | `/data` |  | yes |
| forgejo | `var-lib-forgejo` (10Gi) | `/var/lib/forgejo` | `/data` | claims: `var-lib-forgejo` → `persistence.claimName`; `var-lib-forgejo` owned by `1000:1000` on Kubernetes | yes |
| home-assistant | `var-lib-hass` (5Gi) | `/var/lib/hass` | `/config` | `var-lib-hass` owned by `0:0` on Kubernetes | yes |
| immich | `var-cache-immich` (10Gi, not backed up) | `/var/cache/immich` | `/var/cache/immich` | claims: `var-lib-immich` → `immich.persistence.library.existingClaim`; `var-lib-immich` owned by `10000:10000` on Kubernetes | yes |
|  | `var-lib-immich` (100Gi) | `/var/lib/immich` | `/var/lib/immich` |  |  |
|  | `var-lib-postgresql` (10Gi) | `/var/lib/postgresql` | `/var/lib/postgresql` |  |  |
| jellyfin | `cache` (2Gi, not backed up) | `/var/cache/jellyfin` | `/cache` |  | yes |
|  | `var-lib-jellyfin` (10Gi) | `/var/lib/jellyfin` | `/config` |  |  |
| navidrome | `data` (1Gi) | `/var/lib/navidrome` | `/data` |  | yes |
| nextcloud | `var-lib-nextcloud` (50Gi) | `/var/lib/nextcloud` | `/var/lib/nextcloud` | claims: `var-lib-nextcloud` → `persistence.existingClaim`; `var-lib-nextcloud` owned by `nextcloud:nextcloud` natively; `var-lib-nextcloud` leaves out `config/override.config.php`; converted (`var-lib-nextcloud`) | yes |
|  | `var-lib-nextcloud-dumps` (10Gi) | `/var/lib/nextcloud-dumps` | `/var/lib/nextcloud-dumps` |  |  |
|  | `var-lib-postgresql` (10Gi, not backed up) | `/var/lib/postgresql` | `/var/lib/postgresql` |  |  |
| uptime-kuma | `app-data` (2Gi) | `/var/lib/uptime-kuma` | `/app/data` |  | yes |
| vaultwarden | `data` (1Gi) | `/var/lib/vaultwarden` | `/data` |  | yes |
