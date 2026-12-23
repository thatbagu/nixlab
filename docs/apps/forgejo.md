<!-- Generated from catalog/forgejo.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-forgejo"></a>
# Forgejo

Git hosting (Forgejo), with pull mirrors of other repositories if you list them.

[Homepage](https://forgejo.org).

```nix
apps.forgejo.enable = true;
```

## Getting started

1. `apps.forgejo.enable = true;` brings it up at `https://forgejo.<domain>`.
2. Sign in as `nixlab`, an admin it makes for itself; its password is in `/var/lib/forgejo/nixlab-admin-password`. Sign-ups are closed unless single sign-on is on, which lets VPN users in.
3. List repositories to mirror in `apps.forgejo.mirrors`: it creates and keeps them in sync hourly, owned by `nixlab`.

## Its own settings

| Setting | Type | Default | Description |
|---|---|---|---|
| [`mirrors`](../options/apps.html#apps.forgejo.mirrors) | list of string | `[]` | Repositories to keep mirrored, as clone URLs. They're owned by the account "nixlab", whose password is `nixlab secrets get forgejo_admin_account_password`. |

## Settings every app has

| Setting | For Forgejo |
|---|---|
| [`runtime`](../options/apps.html#apps.<name>.runtime) | native, kubernetes |
| [`exposure`](../options/apps.html#apps.<name>.exposure) | default `"lan"` |
| [`auth`](../options/apps.html#apps.<name>.auth) | off by default |
| [`sso`](../options/apps.html#apps.<name>.sso) | on by default |
| [`allowFrom`](../options/apps.html#apps.<name>.allowFrom) | none by default |
| [`calls`](../options/apps.html#apps.<name>.calls) | none by default |
| [`vpnGroups`](../options/apps.html#apps.<name>.vpnGroups) | every VPN user by default |

## Its data

| Volume | Size | Backed up |
|---|---|---|
| `var-lib-forgejo` | `10Gi` | yes |
