<!-- Generated from catalog/uptime-kuma.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-uptime-kuma"></a>
# Uptime Kuma

Watch your sites and services, with notifications when one goes down. Its account "admin" is made at its first start: its password is `nixlab secrets get uptime_kuma_admin_account_password` (change it in its settings after, if you like).

[Homepage](https://github.com/louislam/uptime-kuma).

```nix
apps.uptime-kuma.enable = true;
```

## Getting started

1. `apps.uptime-kuma.enable = true;` brings it up at `https://uptime-kuma.<domain>`.
2. Sign in as `admin`, made at its first start: get its password with `nixlab secrets get uptime_kuma_admin_account_password` (change it in its settings after, if you like), then add what you want watched.

## Settings every app has

| Setting | For Uptime Kuma |
|---|---|
| [`runtime`](../options/apps.html#apps.<name>.runtime) | native, kubernetes |
| [`exposure`](../options/apps.html#apps.<name>.exposure) | default `"lan"` |
| [`auth`](../options/apps.html#apps.<name>.auth) | off by default |
| [`allowFrom`](../options/apps.html#apps.<name>.allowFrom) | none by default |
| [`calls`](../options/apps.html#apps.<name>.calls) | none by default |
| [`vpnGroups`](../options/apps.html#apps.<name>.vpnGroups) | every VPN user by default |

## Its data

| Volume | Size | Backed up |
|---|---|---|
| `app-data` | `2Gi` | yes |
