<!-- Generated from catalog/ by catalog/page.nix: don't edit by hand.
     Regenerate: nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md -->
# App Catalog

Popular self-hosted apps, each turned on with one line in `vars.nix`:

```nix
apps.jellyfin.enable = true;
```

Each app is then at `https://<name>.<domain>` through the gateway (or the `host` you give it), with its data kept and backed up like any app. How it runs follows your lab:

- **With Kubernetes** (`kubernetes.enable`, the default): as a pod, with failover and replicated storage.
- **Without Kubernetes:** natively, as a NixOS service on your first master (or the `node` you give it).

Either way it's the same NixOS configuration: on Kubernetes, nixlab turns the app's NixOS service into a container image (built on your nodes, from the same package and settings; no registry), with its data at the same paths. So the same version runs both ways, your settings apply to both, and switching an app is moving its data (`nixlab move-app`). It updates with nixpkgs.

`apps.<name>.runtime` picks the other one for an app (e.g. a native Jellyfin on the node with the GPU, in a Kubernetes lab). An app that runs only natively runs natively next to k3s by itself (no failover: `nixlab status` notes it); one that runs only on Kubernetes needs `kubernetes.enable`.

Every app here is tested: it comes up, answers over HTTPS through the gateway, and again after a restart (`vm-catalog-*`).

| Setting | What it does |
|---|---|
| `apps.<name>.enable` | Run it. |
| `apps.<name>.host` | Where it's reached (default `<name>.<domain>`). |
| `apps.<name>.runtime` | `"kubernetes"` or `"native"` (default: kubernetes when the lab runs k3s). |
| `apps.<name>.node` | The node it runs on, by hostname (natively: default the first master; on Kubernetes: pins it). |
| `apps.<name>.nixos` | Any NixOS setting for its service, over the catalog's (below), either way it runs. |
| `apps.<name>.exposure` | Who can reach it: `"public"` (anyone), `"lan"` (your LAN and the VPN) or `"none"` (no route). Default: the app's own (the "Reached by" column below), or `"public"` for a host under one of `edge.domains`. See [Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure). |
| `apps.<name>.auth` | `true`: a login page in front ([vars.nix `auth`](./adding-charts.md#requiring-a-login)), on Kubernetes. For apps without a login of their own, reached only from a browser. |

### Changing anything else

`apps.<name>.nixos` is merged into the app's NixOS service (natively on its node, or into its image on Kubernetes), and wins over the catalog's values (which are defaults), so you set only what you want different:

```nix
apps.vaultwarden = {
  enable = true;
  nixos.services.vaultwarden.config = { SMTP_HOST = "smtp.example.com"; SMTP_FROM = "vault@example.com"; };
};
```

The options are the app's NixOS module's (search them at [search.nixos.org/options](https://search.nixos.org/options)). For anything beyond settings: natively, a NixOS module of your own in `flake.nix` (`extraNixosModules`); for the Kubernetes objects, an app module of your own in `apps/` (it can set `applications.<name>`).


## Development

| App | What it is | Runs | Reached by | Its own settings |
|---|---|---|---|---|
| [forgejo](https://forgejo.org) | Git hosting (Forgejo), with pull mirrors of other repositories if you list them. | native, kubernetes | lan | `mirrors`: Repositories to keep mirrored, as clone URLs (default [ ]: none), e.g. [ "https://github.com/thatbagu/nixlab" ]. They're owned by the account "nixlab", whose password is in /var/lib/forgejo/nixlab-admin-password., `signups`: Let new accounts sign up (default false: the nixlab account, an admin, makes them). |

## Media

| App | What it is | Runs | Reached by | Its own settings |
|---|---|---|---|---|
| [jellyfin](https://jellyfin.org) | Stream your movies, shows and music to any device. | native, kubernetes | lan |  |

## Monitoring

| App | What it is | Runs | Reached by | Its own settings |
|---|---|---|---|---|
| [uptime-kuma](https://github.com/louislam/uptime-kuma) | Watch your sites and services, with notifications when one goes down. | native, kubernetes | lan |  |

## Privacy

| App | What it is | Runs | Reached by | Its own settings |
|---|---|---|---|---|
| [signal-proxy](https://github.com/signalapp/Signal-TLS-Proxy) | A Signal TLS proxy at signal.&lt;domain&gt;, for people where Signal is blocked (needs Cloudflare). | kubernetes | public |  |
| [telegram-proxy](https://github.com/9seconds/mtg) | A Telegram proxy on port 443, disguised as HTTPS, for people where Telegram is blocked. | kubernetes | public |  |

## Security

| App | What it is | Runs | Reached by | Its own settings |
|---|---|---|---|---|
| [vaultwarden](https://github.com/dani-garcia/vaultwarden) | Password manager, compatible with the Bitwarden apps. | native, kubernetes | lan | `signups`: Let new accounts sign up (default false: anyone who finds the page could otherwise make one). For your first account, set it true, push, sign up, then remove it. |
