<!-- Generated from catalog/home-assistant.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-home-assistant"></a>
# Home Assistant

Your smart home's dashboard and automations. Finish its own setup (the "owner" account, your home's location) from its web page on first visit: nixlab only runs it.

[Homepage](https://www.home-assistant.io). Tier: **popular** ([what that means](../catalog-entries.html#catalog-tiers)).

```nix
apps.home-assistant.enable = true;
```

## Getting started

1. `apps.home-assistant.enable = true;` brings it up at `https://home-assistant.<domain>`.
2. Finish its own setup wizard on first visit: its owner account, your home's name and location. nixlab doesn't configure Home Assistant itself, only runs it and trusts the gateway's address for it.
3. Add your devices and integrations from its own UI: nixlab doesn't set any up for you.

- Local device discovery (mDNS/SSDP, Bluetooth, a USB Zigbee/Z-Wave stick) wants the host's own network: natively it already has it; on Kubernetes it's an ordinary pod, so discovery is limited unless you give it the host's network and devices yourself (see `apps.home-assistant.kubernetes` in catalog/home-assistant.nix).
- A login in front of it (`apps.home-assistant.auth = true`) protects its web UI, but breaks its mobile Companion app: the app talks to its API directly, which a forward-auth login page can't answer.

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
| [`host`](../options/apps.html#apps.<name>.host) | null or string | `null` (this app: `"home-assistant.<domain>"`) | Where it's reached (default &lt;name&gt;.&lt;domain&gt;). |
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
| `var-lib-hass` | `5Gi` | yes |

## Moving your data in

nixlab recognizes these images' own layout:

| Image | Volume | Path |
|---|---|---|
| `ghcr.io/home-assistant/home-assistant` | `var-lib-hass` | `/config` |
| `docker.io/homeassistant/home-assistant` | `var-lib-hass` | `/config` |
