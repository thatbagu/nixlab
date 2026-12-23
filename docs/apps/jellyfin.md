<!-- Generated from catalog/jellyfin.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-jellyfin"></a>
# Jellyfin

Stream your movies, shows and music to any device. Its account "admin" is made at its first start: its password is `nixlab secrets get jellyfin_admin_account_password` (change it in its settings after, if you like).

[Homepage](https://jellyfin.org).

```nix
apps.jellyfin.enable = true;
```

## Getting started

1. `apps.jellyfin.enable = true;` brings it up at `https://jellyfin.<domain>`.
2. Add your libraries from its own setup wizard on first visit: nixlab doesn't configure Jellyfin itself, only runs it.

## Settings every app has

| Setting | For Jellyfin |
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
| `cache` | `2Gi` | no |
| `var-lib-jellyfin` | `10Gi` | yes |
