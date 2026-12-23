<!-- Generated from catalog/vaultwarden.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-vaultwarden"></a>
# Vaultwarden

Password manager, compatible with the Bitwarden apps.

[Homepage](https://github.com/dani-garcia/vaultwarden).

```nix
apps.vaultwarden.enable = true;
```

## Getting started

1. `apps.vaultwarden.enable = true;` brings it up at `https://vaultwarden.<domain>`, reachable only through the VPN by default (`exposure = "vpn"`).
2. Point the Bitwarden apps at it as a self-hosted server. With single sign-on, VPN users sign in through it.

## Settings every app has

| Setting | For Vaultwarden |
|---|---|
| [`runtime`](../options/apps.html#apps.<name>.runtime) | native, kubernetes |
| [`exposure`](../options/apps.html#apps.<name>.exposure) | default `"vpn"` |
| [`auth`](../options/apps.html#apps.<name>.auth) | off by default |
| [`sso`](../options/apps.html#apps.<name>.sso) | on by default |
| [`allowFrom`](../options/apps.html#apps.<name>.allowFrom) | none by default |
| [`calls`](../options/apps.html#apps.<name>.calls) | none by default |
| [`vpnGroups`](../options/apps.html#apps.<name>.vpnGroups) | every VPN user by default |

## Its data

| Volume | Size | Backed up |
|---|---|---|
| `data` | `1Gi` | yes |
