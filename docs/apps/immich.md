<!-- Generated from catalog/immich.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-immich"></a>
# Immich

Back up and browse your photos and videos, with face recognition and search. The account "nixlab" (email admin@immich.local) is made at its first start: its password is `nixlab secrets get immich_admin_account_password`.

[Homepage](https://immich.app). Tier: **popular** ([what that means](../catalog-entries.html#catalog-tiers)).

```nix
apps.immich.enable = true;
```

## Getting started

1. `apps.immich.enable = true;` brings it up at `https://immich.<domain>`.
2. Sign in as `nixlab` (email `admin@immich.local`): get its password with `nixlab secrets get immich_admin_account_password`. With single sign-on, use its OIDC login instead.
3. Add your photos and videos from its own apps, or upload them through its web client: nixlab doesn't import a library itself, only runs it.

- Its Kubernetes side is a NixOS image by default; the official chart is opt-in (`apps.immich.kubernetesSide = "chart";`), because switching to or from it doesn't carry its database yet (catalog/handover/immich.nix).

## Its own settings

| Setting | Type | Default | Description |
|---|---|---|---|
| [`kubernetesSide`](../options/apps.html#apps.immich.kubernetesSide) | one of "nixosImage", "chart" | `"nixosImage"` | Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official immich-app/immich-charts chart, opt-in: its database can't be carried to or from native yet, docs/catalog-entries.md). Changing this setting while Immich runs on Kubernetes isn't a runtime switch: go through native. |
| [`librarySize`](../options/apps.html#apps.immich.librarySize) | string | `"100Gi"` | The size of its library (photos and videos) on Kubernetes. |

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
| [`host`](../options/apps.html#apps.<name>.host) | null or string | `null` (this app: `"immich.<domain>"`) | Where it's reached (default &lt;name&gt;.&lt;domain&gt;). |
| [`isolation`](../options/apps.html#apps.<name>.isolation) | null or boolean | `null` (this app: `true`) | On Kubernetes: false lets every pod in the cluster connect to the app's namespace (no isolation), for an app that something unusual must reach. Default: isolated (networkPolicies.enable). |
| [`keepOldData`](../options/apps.html#apps.<name>.keepOldData) | null or boolean | `null` (this app: `true`) | When its runtime changes, keep the data on the side it left (and, when it comes back, set it aside in .nixlab-retired-&lt;id&gt;/ next to the data it gets). false: the side it left deletes it once the other side has taken it over. Default: true. |
| [`native`](../options/apps.html#apps.<name>.native) | attribute set of anything | `{ }` | Your NixOS settings for the app, over its entry's native side (e.g. services.vaultwarden.config.SMTP_HOST): when it runs natively, and on Kubernetes in its NixOS image (apps.&lt;name&gt;.nixosImage). Warned about when it runs on a Kubernetes side of its own (a chart or an image), where it doesn't apply. |
| [`nixosImage`](../options/apps.html#apps.<name>.nixosImage) | boolean | `false` | For an app without a Kubernetes deployment of its own (no chart or image: the catalog's Runs column says "NixOS image"): allow it on Kubernetes as a NixOS image, its NixOS configuration booted under systemd in a pod (built on your nodes, its data at the same paths as natively). Without it such an app can't run on Kubernetes: set runtime = "native", or this. Ignored (warned about) for an app with a Kubernetes side of its own. |
| [`node`](../options/apps.html#apps.<name>.node) | null or string | `null` | The node it runs on, by hostname (default: natively, the first master; on Kubernetes, wherever it's scheduled). |
| [`runtime`](../options/apps.html#apps.<name>.runtime) | null or one of "native", "kubernetes" | `native, kubernetes` | How it runs: "kubernetes" (a pod, with failover and replicated storage) or "native" (its NixOS module on a node). Default: kubernetes when the lab runs k3s (kubernetes.enable), else native. |
| [`sso`](../options/apps.html#apps.<name>.sso) | null or boolean | `null` (this app: `true`) | Single sign-on for the app, for those with an SSO column in the catalog (docs: SSO): its OIDC client registered with the selected provider (sso.provider) and its login set up. Default: on with sso.enable, on Kubernetes. false: off. |
| [`vpnGroups`](../options/apps.html#apps.<name>.vpnGroups) | null or (list of string) | `null` | With exposure = "vpn": only the users of these VPN groups (wireguardUsers.&lt;name&gt;.group) get in, everyone else gets 403. Default: every VPN user. |

## Its data

| Volume | Size | Backed up |
|---|---|---|
| `var-cache-immich` | `10Gi` | no |
| `var-lib-immich` | `100Gi` | yes |
| `var-lib-postgresql` | `10Gi` | yes |

## Moving your data in

nixlab recognizes these images' own layout:

| Image | Volume | Path |
|---|---|---|
| `ghcr.io/immich-app/immich-server` | `var-lib-immich` | `/data` |
