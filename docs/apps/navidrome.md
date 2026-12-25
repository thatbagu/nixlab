<!-- Generated from catalog/navidrome.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-navidrome"></a>
# Navidrome

Stream your music library, with the Subsonic API: any Subsonic-compatible app plays it. Make your own account from its own UI on first visit: its first account is its admin.

[Homepage](https://www.navidrome.org). Tier: **popular** ([what that means](../catalog-entries.html#catalog-tiers)).

```nix
apps.navidrome.enable = true;
```

## Getting started

1. `apps.navidrome.enable = true;` brings it up at `https://navidrome.<domain>`.
2. Make your own account from its own UI on first visit: its first account is its admin. nixlab doesn't make one for you.
3. Add your music as a library, pointed at a folder of your own: nixlab doesn't import one itself, only runs it.
4. Any Subsonic-compatible app (its own apps, or a third party's) plays your library: point it at `https://navidrome.<domain>` with your Navidrome account.

- Its library folder isn't wired up here (the same as Jellyfin's): point it at one yourself, e.g. a path bind-mounted in through `apps.navidrome.kubernetes.extraMounts` / `.native`.
- No single sign-on: see the note next to `meta` in catalog/navidrome.nix for why.

## Settings every app has

| Setting | Type | Default | Description |
|---|---|---|---|
| [`allowFrom`](../options/apps.html#apps.<name>.allowFrom) | null or (list of string) | `null` | On Kubernetes: the apps (or namespaces) whose pods may connect to this app, besides the gateway, the VPN, the status page and monitoring (apps are isolated from each other: networkPolicies). An unknown name is an error. Default: none. |
| [`auth`](../options/apps.html#apps.<name>.auth) | boolean | `false` | A login page in front of the app (vars.nix auth: only people in auth.allowedEmails get in), on Kubernetes or natively. For apps with a login of their own, and not for apps reached by other clients than a browser (e.g. Forgejo: git over HTTPS couldn't get through). |
| [`calls`](../options/apps.html#apps.<name>.calls) | null or (list of string) | `null` | On Kubernetes: the apps this app connects to; each of them lets it in (as if it named this app in its allowFrom), so the dependency is written once, here. An unknown name is an error. Default: none. |
| [`enable`](../options/apps.html#apps.<name>.enable) | boolean | `false` | Run this catalog app. |
| [`exposure`](../options/apps.html#apps.<name>.exposure) | null or one of "public", "lan", "vpn", "none" | `"lan"` | Who can reach it: "public" (anyone; a public DNS record with Cloudflare), "lan" (your LAN and the VPN, by client address), "vpn" (only VPN users, through the VPN: needs vpn.enable), "none" (no route). Default: the catalog entry's (most are "lan"), or "public" for a host under one of edge.domains. |
| [`fresh`](../options/apps.html#apps.<name>.fresh) | null or boolean | `null` (this app: `false`) | Switching its runtime doesn't carry its data: each side starts with what it has (its data on the other side stays). Needed to switch an entry whose data can't be carried (move.enable = false); quiets the warning for an app without per-app backups. Default: false (with per-app backups to S3, the side it leaves hands its data over and the side it reaches takes it before the app starts: docs, Switching an app between Kubernetes and native). |
| [`handover`](../options/apps.html#apps.<name>.handover) | null or (attribute set of anything) | `null` | What its data needs when its runtime changes, over its entry's (the catalog's catalog/handover/&lt;name&gt;.nix): volumes.&lt;volume&gt;.subPath / owner / exclude ({ native; kubernetes; } for the first two), convert, move = { enable = false; reason; }, a chart's claims.&lt;volume&gt;. Docs: Switching an app between Kubernetes and native. |
| [`host`](../options/apps.html#apps.<name>.host) | null or string | `null` (this app: `"navidrome.<domain>"`) | Where it's reached (default &lt;name&gt;.&lt;domain&gt;). |
| [`isolation`](../options/apps.html#apps.<name>.isolation) | null or boolean | `null` (this app: `true`) | On Kubernetes: false lets every pod in the cluster connect to the app's namespace (no isolation), for an app that something unusual must reach. Default: isolated (networkPolicies.enable). |
| [`keepOldData`](../options/apps.html#apps.<name>.keepOldData) | null or boolean | `null` (this app: `true`) | When its runtime changes, keep the data on the side it left (and, when it comes back, set it aside in .nixlab-retired-&lt;id&gt;/ next to the data it gets). false: the side it left deletes it once the other side has taken it over. Default: true. |
| [`kubernetes`](../options/apps.html#apps.<name>.kubernetes) | attribute set of anything | `{ }` | Your settings for the app's Kubernetes side of its own (the catalog's Runs column), over its entry's: Helm values for a chart; for an image, nixlab.webApp arguments (env, args, resources, ...). Merged, lists replaced. Warned about when it runs natively, or has no Kubernetes side of its own, where it doesn't apply. |
| [`native`](../options/apps.html#apps.<name>.native) | attribute set of anything | `{ }` | Your NixOS settings for the app, over its entry's native side (e.g. services.vaultwarden.config.SMTP_HOST): when it runs natively, and on Kubernetes in its NixOS image (apps.&lt;name&gt;.nixosImage). Warned about when it runs on a Kubernetes side of its own (a chart or an image), where it doesn't apply. |
| [`node`](../options/apps.html#apps.<name>.node) | null or string | `null` | The node it runs on, by hostname (default: natively, the first master; on Kubernetes, wherever it's scheduled). |
| [`runtime`](../options/apps.html#apps.<name>.runtime) | null or one of "native", "kubernetes" | `native, kubernetes` | How it runs: "kubernetes" (a pod, with failover and replicated storage) or "native" (its NixOS module on a node). Default: kubernetes when the lab runs k3s (kubernetes.enable), else native. |
| [`vpnGroups`](../options/apps.html#apps.<name>.vpnGroups) | null or (list of string) | `null` | With exposure = "vpn": only the users of these VPN groups (wireguardUsers.&lt;name&gt;.group) get in, everyone else gets 403. Default: every VPN user. |

## Its data

| Volume | Size | Backed up |
|---|---|---|
| `data` | `1Gi` | yes |

## Moving your data in

nixlab recognizes these images' own layout:

| Image | Volume | Path |
|---|---|---|
| `docker.io/deluan/navidrome` | `data` | `/data` |
| `lscr.io/linuxserver/navidrome` | `data` | `/config` |
