# Writing a catalog entry

A [catalog](./catalog.md) app is one file of data: what the app is, how it runs natively (its NixOS module), how it runs on Kubernetes (its official image or upstream Helm chart), and where its data lives on each side. nixlab does the rest: the route and certificate, who can reach it, the login, single sign-on, the volumes and their backups, the status page.

nixlab's own entries are in `catalog/` in nixlab. Yours go in your repo's `catalog/`, one `<name>.nix` each, in the same format: `mkFlake` picks the directory up (or give it yourself: `mkFlake { src = ./.; extraCatalog = ./catalog; }`; a directory, or an attrset of entries). Your entries are first-class: turned on the same way (`apps.<name>.enable = true`), typed the same way, and an entry of yours **wins over nixlab's of the same name**, so you can also replace one of nixlab's. Files starting with `_` are skipped, like in `apps/`. An entry can also be a directory, `catalog/<name>/default.nix`, with files of its own next to it (helpers it imports).

## The minimal entry

```nix
# catalog/whoami.nix
{
  native = {
    port = 8080;
    state."/var/lib/whoami" = "1Gi";
    nixos = app: { systemd.services.whoami.environment.WHOAMI_NAME = "nixlab"; };
  };
  kubernetes = app: {
    image = "docker.io/traefik/whoami:v1.11.0";
    env.WHOAMI_NAME = "nixlab";
  };
  stateMap."/var/lib/whoami" = "/data";
}
```

Everything else is optional. Either side alone works too: an entry with only `native` runs natively, and on Kubernetes only as a fallback its users opt into per app (`apps.<name>.nixosImage = true`: its NixOS configuration booted under systemd in a pod, a *NixOS image*; the Runs column says `NixOS image`); an entry with only `kubernetes` runs only there. A NixOS image gets a new tag when the entry's file changes, or any file in its directory.

A NixOS image runs real systemd without privileges, so a unit can't use what needs a mount namespace (`DynamicUser`, `TemporaryFileSystem`, `BindPaths` onto another path, `RootDirectory`/`RootImage`, `MountImages`, extensions): the build refuses it, naming the unit and the setting, and `catalog-nixos-images` checks nixlab's entries. If the NixOS module uses one, give it a static user on Kubernetes in `native.extra` (as `catalog/uptime-kuma.nix` does: `app.runtime` says where it runs). Prefer a real `kubernetes` side when the app has an official image or chart: then the opt-in isn't needed (and is ignored, with a warning).

## The format

| Attribute | What it is |
|---|---|
| `meta` | `category`, `description`, `homepage`, `health` (a path that answers when the app is up: the status page and tests use it), `exposure` (who reaches it by default: `"lan"`, `"vpn"`, ...), `sso.redirectPaths` (it can sign in through [single sign-on](./sso.md)), `guide` (its page in the docs). |
| `settings` | nixlab's own settings for the app, as module options (below). |
| `native` | `port`, `state` (paths and sizes, or a function of `app`), `noBackup` (state paths kept but not backed up), `nixos = app: { ... }` (its NixOS settings), `extra = app: { pkgs, ... }: { ... }` (a module of its own, for what needs `pkgs` or `config`). |
| `kubernetes` | `app: { image = ...; ... }` or `app: { chart = ...; values = ...; ... }` (below). |
| `stateMap` | Where each native state path is on Kubernetes (the same path when it doesn't say). |
| `migrate` / `move` | For data that isn't the same files on both sides (below). |
| `parity` | The defaults both sides must agree on (below). |

An entry can also be a function `{ lib, ... }: { ... }`, for `lib.mkOption` and the like.

`app` is the app's settings with their defaults filled in: `host`, `node`, `runtime`, `proxies` (where its requests come from: the gateway's addresses, for an app that trusts `X-Forwarded-For` from them), `sso` (with single sign-on: `issuer`, `clientId`, `secretFile`, `caFile`, and on a Kubernetes side also `secretName` and `secretKey`, the client secret's Secret), and the entry's own `settings`.

### The Kubernetes side

**An image** maps onto `nixlab.webApp`: `image` plus any of its arguments (`port`, default the native one; `env`, `secretEnv`, `secrets`, `args`, `command`, `resources`, `runAsUser`, `container`, ...). Its volumes are its native `state`, at the paths `stateMap` gives (or say them with `state = { "/data" = "1Gi"; }`), backed up except `noBackup`.

**A chart** maps onto `nixlab.chartApp`: `chart` is a pin in `charts/` (`"<repo>/<chart>"`, nixlab's or yours: see [Adding Helm charts](./adding-charts.md)) or the pin itself (`{ repo; chart; version; chartHash; }`), with `values`, `service` and `port` (the chart's Service the route goes to, default `<name>` and 80), `backupClaims` (the claims it makes, for per-app backups), `secrets` and `extraResources`.

What the platform owns isn't the entry's to say: `host`, `exposure`, `vpnGroups`, `auth`, `node`, the health path, the volumes and backups. nixlab applies them from the app's settings and `meta`, the same for every entry (setting one of them in `apps.<name>.kubernetes` is refused, with the setting to use instead). With single sign-on, an image gets its client secret mounted at `app.sso.secretFile` (and, with the internal CA, a CA bundle that trusts Dex at `app.sso.caFile`); a chart reads it from the Secret `app.sso.secretName`.

### Equivalent defaults

Both sides start from the same behaviour, set by the entry: the NixOS module's and the chart's or image's own defaults aren't relied on where they matter. Above all the security ones: sign-ups off, admin pages closed, listening only where the gateway reaches it.

### Overrides: each runtime in its own words

Users change an app per runtime, in that side's own vocabulary, over the entry's values:

- `apps.<name>.native`: NixOS settings (natively, and in its NixOS image on Kubernetes), e.g. `apps.vaultwarden.native.services.vaultwarden.config.SIGNUPS_ALLOWED = true;`.
- `apps.<name>.kubernetes`: Helm values for a chart, `nixlab.webApp` arguments for an image, e.g. `apps.whoami.kubernetes.env.WHOAMI_NAME = "mine";`.

So an app knob that is just a module option or a chart value isn't a setting of the entry: it's a default in `native` and in `kubernetes`, overridden there. An override for the side an app doesn't run on is kept (it applies after a switch), and the build warns that it won't apply.

### Settings: keep the schema small

`settings` is only for what **nixlab** does for the app, the same on both sides: a feature nixlab implements on each (Forgejo's pull mirrors), or a size (Nextcloud's `dataSize`). Each is a typed option with an explicit default and a description:

```nix
{ lib, ... }:
{
  settings.mirrors = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Repositories to keep mirrored, as clone URLs.";
  };
  # native.nixos = app: ... app.mirrors ...;
}
```

They're `apps.<name>.<setting>` in `vars.nix`, type-checked (a typo or a wrong type is refused), listed in the [Settings Reference](./options/apps.md) and on the catalog page. Everything else goes through the overrides above.

### Parity

An entry with both sides says which defaults they share:

```nix
parity = {
  native = config: { inherit (config.systemd.services.whoami.environment) WHOAMI_NAME; };
  kubernetes = k: { inherit (k.args.env) WHOAMI_NAME; };
};
```

`config` is the NixOS configuration, `k` the Kubernetes side as nixlab maps it (`k.args`: the `nixlab.webApp` or `nixlab.chartApp` arguments, a chart's final `values` among them). The `catalog-parity` check evaluates both with the defaults and requires the two to be equal, and requires a `parity` of every entry with both sides. Put the security-relevant defaults in it.

### stateMap: the data on both sides

`stateMap` says where each native state path is on Kubernetes, for an app whose files are the same either way: it's how the lab carries an app's data when you change its runtime (coming in the next release). A path it doesn't list is at the same path. For an app whose data differs between the two (a different database, a different layout), give `migrate = { toKubernetes = "<shell>"; toNative = "<shell>"; }`, or say it can't be carried: `move = { enable = false; reason = "..."; };`.

## Testing an entry

nixlab's own tests show the whole path with a test-only entry (`tests/catalog/whoami.nix`, read through `extraCatalog`): its setting reaching both sides, both overrides, the warning, `stateMap`, an entry overriding one of nixlab's by name, and its parity. For an entry in nixlab, also add it to a `vm-catalog-*` test (it comes up, answers over HTTPS through the gateway, and again after a restart), then regenerate the catalog page: `nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md`.
