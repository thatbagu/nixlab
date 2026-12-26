# Writing an Entry

This page is for writing a catalog entry's data: what the app is, how it runs on each side, and what it's called. See [Volumes and Data](./catalog-entries-volumes.md) for splitting data between the two sides, and [Testing an Entry](./catalog-entries-testing.md) for checking it works.

## Start with `nix run .#new`

In nixlab's repository, `nix run .#new -- catalog-app <name>` (kebab-case) writes `catalog/<name>.nix` with every part below filled in, a stub for its image in `pins/default.nix`, its changie fragment (`.changes/unreleased/`), and its place in the `vm-catalog-1` test.

Each decision it leaves to you is a `# TODO(new): <field>: ...` line. An image stub or a `"TODO"` in `meta` counts too. Until none is left, the build refuses the entry, naming each one: `catalog/<name>.nix: fill in port, meta.description, ...`.

Decide, delete the line, put the image in `pins/default.nix` by tag and digest, then run `nix run .#fix`.

## The minimal entry

```nix
# catalog/whoami.nix
{
  native = {
    port = 8080;
    nixos = app: { systemd.services.whoami.environment.WHOAMI_NAME = "nixlab"; };
  };
  kubernetes = app: {
    image = "docker.io/traefik/whoami:v1.11.0";
    env.WHOAMI_NAME = "nixlab";
  };
  volumes.data = {
    size = "1Gi";
    native = "/var/lib/whoami";
    kubernetes = "/data";
  };
}
```

Everything else is optional. Either side alone works too:

- an entry with only `native` runs natively, and on Kubernetes only as a fallback its users opt into per app (`apps.<name>.nixosImage = true`). It boots the entry's NixOS configuration under systemd, in a pod — a *[NixOS image](./glossary.md#nixos-image)*. The Runs column on the catalog page then says `NixOS image`.
- an entry with only `kubernetes` runs only there.

A NixOS image gets a new tag whenever the entry's file changes, or any file in its directory.

A NixOS image runs real systemd without privileges, so a unit can't use anything that needs a mount namespace: `DynamicUser`, `TemporaryFileSystem`, `BindPaths` onto another path, `RootDirectory`/`RootImage`, `MountImages`, extensions. The build refuses it, naming the unit and the setting, and `catalog-nixos-images` checks nixlab's own entries this way.

If the NixOS module uses one of these, give it a static user on Kubernetes instead, in `native.extra` (`app.runtime` says where it runs). Prefer a real `kubernetes` side when the app has an official image or chart: then the opt-in isn't needed, and is ignored with a warning if set anyway.

## The format

| Attribute | What it is |
|---|---|
| `meta` | `category`, `description`, `homepage`, `health` (a path that answers when the app is up: the status page and tests use it), `exposure` (who reaches it by default: `"lan"`, `"vpn"`, ...), `tier` (`"popular"` or `"standard"`, required - see [Catalog tiers](./catalog-entries.md#catalog-tiers); `nix run .#new` writes `"standard"`), `sso.redirectPaths` (it can sign in through [single sign-on](./sso.md)), `guide` (an extra page in the docs, beyond its own generated `docs/apps/<name>.md`), `title` (its display name, e.g. `"Uptime Kuma"`; default its name), `icon` (its name in `pins/default.nix` `icons.names`, an icon of [homarr-labs/dashboard-icons](https://github.com/homarr-labs/dashboard-icons); default none, its initial instead). |
| `settings` | nixlab's own settings for the app, as module options (below). |
| `secrets` | the app's own secrets, generated like the platform's: `{ <secret>.<key> = { generate = 24; }; }` (below). |
| `native` | `port`, `nixos = app: { ... }` (its NixOS settings), `unit` (its main systemd service, without `.service`, when its module has none named like the app or with its volumes: what its backup stops, its env goes to and `nixlab logs` shows; a test checks each entry's exists), `extra = app: { pkgs, ... }: { ... }` (a module of its own, for what needs `pkgs` or `config`). |
| `kubernetes` | `app: { image = ...; ... }` or `app: { chart = ...; values = ...; ... }` (below). |
| `volumes` | its data, one volume each: `volumes.<name> = { size; native; kubernetes ? native; backup ? true; }` (see [Volumes and Data](./catalog-entries-volumes.md)). An app with only one side only needs that side's path. |
| `move` | for data that isn't the same files on both sides (see [Switching Runtimes](./catalog-entries-switching.md)). |
| `parity` | the defaults both sides must agree on (below). |
| `version` | which side's version is the source of truth: `follows = "nixpkgs"` (the default) or `"image"`, kept in step by `nix run .#fix` (see [Versions and Updates](./catalog-entries-versions.md)). Optional. |
| `import` | recognized alternative images, their own path mapping, its database and an after step: mostly derived (see [The import section](#the-import-section)). Optional. |

An entry can also be a function, `{ lib, ... }: { ... }`, for `lib.mkOption` and the like. It gets what it asks for of `lib` and `images` (the pinned images, `images.<name>`), so `{ lib, images, ... }:` works too.

`app` is the app's settings with their defaults filled in: `host`, `node`, `runtime`, `proxies` (where its requests come from: the gateway's addresses, for an app that trusts `X-Forwarded-For` from them), `sso` (with single sign-on: `issuer`, `clientId`, `secretFile`, `caFile`, and on a [Kubernetes side](./glossary.md#kubernetes-side) also `secretName` and `secretKey`, the client secret's Secret), `secretFiles` (with `secrets`: each key's file, `app.secretFiles.<secret>.<key>`), and the entry's own `settings`.

### Its display name and icon

Without `meta.title` or `meta.icon`, the catalog page and the website's Apps page show an entry by its name, with its initial for an icon.

`meta.title` gives it a real display name, e.g. `title = "Uptime Kuma";` for `uptime-kuma`.

`meta.icon` gives it a real icon: name one of `pins/default.nix`'s `icons.names`, an SVG of [homarr-labs/dashboard-icons](https://github.com/homarr-labs/dashboard-icons) (Apache-2.0). Add the name there if it isn't pinned yet, then run `nix run .#fix` (it writes the icon's hash into `pins/lock.json`).

### The Kubernetes side

**An image** maps onto `nixlab.webApp`: `image` plus any of its arguments (`port`, default the native one; `env`, `secretEnv`, `secrets`, `args`, `command`, `resources`, `runAsUser`, `container`, ...). Its volumes are its `volumes`, each mounted at its `kubernetes` path (default its `native` one) and backed up unless its `backup` is `false`.

nixlab's `catalog/vaultwarden.nix` is one: its official image (pinned in `pins/default.nix`) as an unprivileged user, with the settings its NixOS form has, and its parity. So is `catalog/uptime-kuma.nix`, which also makes the app's admin account at its first start, the same way on both sides (natively before its unit starts, on Kubernetes in an init container).

**A chart** maps onto `nixlab.chartApp`: `chart` is a pin in `pins/default.nix` (`"<repo>/<chart>"`, nixlab's or yours: see [Adding Apps](./adding-charts.md)) or the pin itself (`{ repo; chart; version; chartHash; }`), with `values`, `service` and `port` (the chart's Service the route goes to, default `<name>` and 80), `secrets` and `extraResources`. Its `volumes` (`size`, `kubernetes`, no `native`) are claims nixlab makes and backs up, each given to the chart through `claims.<name>` in `catalog/handover/<name>.nix`.

What the platform owns isn't the entry's to say: `host`, `exposure`, `vpnGroups`, `auth`, `node`, the health path, the volumes and backups. nixlab applies them from the app's settings and `meta`, the same for every entry; setting one of them in `apps.<name>.kubernetes` is refused, naming the setting to use instead.

With single sign-on, an image gets its client secret mounted at `app.sso.secretFile` (and, with the internal CA, a CA bundle that trusts Dex at `app.sso.caFile`). A chart reads it from the Secret `app.sso.secretName` instead.

### Secrets

A password or key the app needs is declared, not made by a unit at its first start, so its users read it with `nixlab secrets get` and it's kept in your repository, encrypted, with the [lab](./glossary.md#lab)'s other secrets:

```nix
secrets.admin-account.password.generate = 24; # 24 random bytes, as hex
native.nixos = app: {
  services.nextcloud.config.adminpassFile = app.secretFiles.admin-account.password;
};
```

Each `<secret>` is the Kubernetes Secret `<app>-<secret>` in the app's namespace, in a file of its own (`secrets/k8s/<app>/<app>-<secret>.yaml`), so the [render](./glossary.md#render) workflow generates it on the next push to `main` (or `nixlab secrets sync` now). Each key is a value named `<app>_<secret>_<key>` (`-` as `_`: `nextcloud_admin_account_password`), for `nixlab secrets get`, `set` and `list`. Instead of `{ generate = <bytes>; }`, a key can name a value you set yourself (`"myapp_api_token"`: `nixlab secrets sync` asks for it).

The NixOS form reads each key from a file, `app.secretFiles.<secret>.<key>`, wherever it runs: on Kubernetes the Secret is mounted in its pod at `/nixlab/secrets/<secret>/` (a NixOS image's, or an image's), natively it's sops-nix's copy on its [node](./glossary.md#node), `/run/secrets/nixlab-<app>-<secret>-<key>`. Either way the file is root's only: read it with systemd's `LoadCredential` (as nixpkgs' modules do for their `*File` options), or as root. A new value restarts the pod, or natively the app's main unit (`native.unit`). A chart reads the Secret `<app>-<secret>` itself.

### Equivalent defaults

Both sides start from the same behaviour, set by the entry: the NixOS module's and the chart's or image's own defaults aren't relied on where they matter. Above all the security ones: sign-ups off, admin pages closed, listening only where the gateway reaches it.

### Overrides: each runtime in its own words

Users change an app per [runtime](./glossary.md#runtime), in that side's own vocabulary, over the entry's values:

- `apps.<name>.native`: NixOS settings (natively, and in its NixOS image on Kubernetes), e.g. `apps.vaultwarden.native.services.vaultwarden.config.SIGNUPS_ALLOWED = true;`.
- `apps.<name>.kubernetes`: Helm values for a chart, `nixlab.webApp` arguments for an image, e.g. `apps.whoami.kubernetes.env.WHOAMI_NAME = "mine";`.

So an app knob that's just a module option or a chart value isn't a setting of the entry: it's a default in `native` and in `kubernetes`, overridden there. An override for the side an app doesn't run on is kept, because it applies after a switch, and the build warns that it won't apply yet.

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

They're `apps.<name>.<setting>` in `vars.nix`, type-checked: a typo or a wrong type is refused. They're listed in the [Settings Reference](./options/apps.md) and on the catalog page. Everything else goes through the overrides above.

### Parity

An entry with both sides says which defaults they share:

```nix
parity = {
  native = config: { inherit (config.systemd.services.whoami.environment) WHOAMI_NAME; };
  kubernetes = k: { inherit (k.args.env) WHOAMI_NAME; };
};
```

`config` is the NixOS configuration, `k` the Kubernetes side as nixlab maps it (`k.args`: the `nixlab.webApp` or `nixlab.chartApp` arguments, a chart's final `values` among them). The `catalog-parity` check evaluates both with the defaults and requires the two to be equal. It requires a `parity` of every entry with both sides. Put the security-relevant defaults in it.

`parity` should also compare the version on both sides: see [Versions and Updates](./catalog-entries-versions.md).

## The import section

Every entry gets an `import` section (docs/importing-data.md: "Bringing Your Data"), whichever [tier](./catalog-entries.md#catalog-tiers) it's in, mostly derived: the images it recognizes (its own pin, plus any alternatives), where each one's data maps onto its `volumes`, its database (when it has one) and an optional step to run once imported data is in place. `nix run .#fix` has nothing to do here: it's a check (`importErrors`, lib/catalog/import.nix), not a build output.

Most of it needs no `import` at all: an entry's own pinned image already recognizes itself, at the path mapping its `volumes` already declare. Add one only for what isn't derived:

```nix
import = {
  # Popular images besides the one nixlab pins (linuxserver.io, hotio,
  # ...), researched per app, only real, maintained ones. No tag:
  # recognition matches the repository, whatever tag the source has.
  alternatives = [ "lscr.io/linuxserver/@NAME@" ];
  # Where an alternative's own image lays a volume out, only where it
  # differs from the default mapping (every image's: the volume's own
  # `kubernetes` path); null leaves a volume out of that image's mapping
  # entirely (nothing there to import, e.g. a cache the image doesn't
  # split out on its own).
  paths."lscr.io/linuxserver/@NAME@" = {
    data = "/config";
  };
  # "sqlite" (a plain file in the volume, carried with it, no load step
  # of its own) or "postgres" (a server database: also needs
  # meta.dbRestore, its existing load path, with a dumpFile - the exact
  # name it loads from, which nixlab import data copies --db-dump to -
  # the entry contract requires both then). Left out: no database, its
  # data is files only.
  database = "sqlite";
  # A hook, run once imported data is in place and the app has started
  # (same shape as a handover hook: a string, or { native; kubernetes; }).
  after = "occ files:scan --all";
};
```

`nixlab import data <app> <source>` ([Bringing Your Data](./importing-data.md)) reads only this contract: no app special cases outside `catalog/*.nix`. A generated test per entry (a fixture laid out at a recognized image's own path, imported into the entry's own volume, then the entry's own module started on it) checks the contract itself, independent of the CLI.

## Docs for your entry

The catalog page's summary is `meta.description`; everything else is derived (its settings, its runtimes, its data). The rest of its prose goes in a sibling file, `catalog/docs/<name>.nix` (yours: `<your catalog>/docs/<name>.nix`), never in the entry itself, because the entry is hashed into its NixOS image's tag:

- `intro`
- `notes` (a list)
- `firstSteps` (a list: what to do once it's enabled)
- `upgrade` (a list of `{ since; text; }`)
- `data` (a note on its data, beyond the generated table)

```nix
# catalog/docs/whoami.nix
{
  firstSteps = [
    "`apps.whoami.enable = true;` brings it up at `https://whoami.<domain>`."
  ];
}
```

The catalog loader merges it into the entry's `meta.docs`. `nix run .#new -- catalog-app <name>` writes a stub for you, with its own `# TODO(new):` line. Every entry gets its own page automatically, `docs/apps/<name>.md` (`catalog/_apps-page.nix`); this prose is its "Getting started" section, for every entry that has any.
