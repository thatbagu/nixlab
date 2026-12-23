<!-- Generated from catalog/nextcloud.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-nextcloud"></a>
# Nextcloud

Files, calendar and contacts (Nextcloud), with its PostgreSQL and Redis inside the app. The account "admin" is for emergencies (single sign-on signs VPN users in): its password is `nixlab secrets get nextcloud_admin_account_password`.

[Homepage](https://nextcloud.com).

```nix
apps.nextcloud.enable = true;
```

## Getting started

1. `apps.nextcloud.enable = true;` brings it up at `https://nextcloud.<domain>`, reachable only through the VPN by default (`exposure = "vpn"`).
2. Sign in as `admin`, for emergencies: get its password with `nixlab secrets get nextcloud_admin_account_password`. With single sign-on, VPN users sign in with "Log in with VPN" instead.

- See [nextcloud](./nextcloud.md) for its backups and moving from another instance.

## Its own settings

| Setting | Type | Default | Description |
|---|---|---|---|
| [`dataSize`](../options/apps.html#apps.nextcloud.dataSize) | string | `"50Gi"` | The size of its files' volume on Kubernetes. |
| [`kubernetesSide`](../options/apps.html#apps.nextcloud.kubernetesSide) | one of "nixosImage", "chart" | `"nixosImage"` | Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official nextcloud/helm chart, opt-in: not proven enough yet to be the default). A runtime switch between the native side and the chart carries its data: its files converted between the two layouts, its database as a dump (docs/nextcloud.md). Changing this setting while Nextcloud runs on Kubernetes isn't a runtime switch: go through native. |

## Settings every app has

| Setting | For Nextcloud |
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
| `var-lib-nextcloud` | `50Gi` | yes |
| `var-lib-nextcloud-dumps` | `10Gi` | yes |
| `var-lib-postgresql` | `10Gi` | no |

## More

See [the Nextcloud guide](../nextcloud.md) for more.
