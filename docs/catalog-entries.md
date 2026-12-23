# Writing a catalog entry

A [catalog](./catalog.md) [app](./glossary.md#app) is one file of data: what the app is, how it runs [natively](./glossary.md#native) (its NixOS module), how it runs on Kubernetes (its official [image](./glossary.md#image) or upstream Helm [chart](./glossary.md#chart)), and where its data lives on each side. nixlab does the rest: the route and certificate, who can reach it, the login, [single sign-on](./glossary.md#sso), the volumes and their backups, the status page.

nixlab's own entries are in `catalog/` in nixlab. Yours go in your repo's `catalog/`, one `<name>.nix` each, in the same format: `mkFlake` picks the directory up (or give it yourself: `mkFlake { src = ./.; extraCatalog = ./catalog; }`; a directory, or an attrset of entries). Your entries are first-class: turned on the same way (`apps.<name>.enable = true`), typed the same way, and an entry of yours **wins over nixlab's of the same name**, so you can also replace one of nixlab's. Files starting with `_` are skipped, like in `apps/`. An entry can also be a directory, `catalog/<name>/default.nix`, with files of its own next to it (helpers it imports).

## Start with `nix run .#new`

In nixlab's repository, `nix run .#new -- catalog-app <name>` (kebab-case) writes `catalog/<name>.nix` with every part below, a stub for its image in `pins/default.nix`, its line in the CHANGELOG and its place in the `vm-catalog-1` test. Each decision left to you is a `# TODO(new): <field>: ...` line, and an image stub or a `"TODO"` in `meta` counts too: until none is left, the build refuses the entry, naming each one (`catalog/<name>.nix: fill in port, meta.description, ...`). Decide, delete the line, put the image in `pins/default.nix` by tag and digest, then `nix run .#fix`.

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

Everything else is optional. Either side alone works too: an entry with only `native` runs natively, and on Kubernetes only as a fallback its users opt into per app (`apps.<name>.nixosImage = true`: its NixOS configuration booted under systemd in a pod, a *[NixOS image](./glossary.md#nixos-image)*; the Runs column says `NixOS image`); an entry with only `kubernetes` runs only there. A NixOS image gets a new tag when the entry's file changes, or any file in its directory.

A NixOS image runs real systemd without privileges, so a unit can't use what needs a mount namespace (`DynamicUser`, `TemporaryFileSystem`, `BindPaths` onto another path, `RootDirectory`/`RootImage`, `MountImages`, extensions): the build refuses it, naming the unit and the setting, and `catalog-nixos-images` checks nixlab's entries. If the NixOS module uses one, give it a static user on Kubernetes in `native.extra` (`app.runtime` says where it runs). Prefer a real `kubernetes` side when the app has an official image or chart: then the opt-in isn't needed (and is ignored, with a warning).

## The format

| Attribute | What it is |
|---|---|
| `meta` | `category`, `description`, `homepage`, `health` (a path that answers when the app is up: the status page and tests use it), `exposure` (who reaches it by default: `"lan"`, `"vpn"`, ...), `sso.redirectPaths` (it can sign in through [single sign-on](./sso.md)), `guide` (an extra page in the docs, beyond its own generated `docs/apps/<name>.md`), `title` (its display name, e.g. `"Uptime Kuma"`; default its name), `icon` (its name in `pins/default.nix` `icons.names`, an icon of [homarr-labs/dashboard-icons](https://github.com/homarr-labs/dashboard-icons); default none, its initial instead). |
| `settings` | nixlab's own settings for the app, as module options (below). |
| `secrets` | The app's own secrets, generated like the platform's: `{ <secret>.<key> = { generate = 24; }; }` (below). |
| `native` | `port`, `nixos = app: { ... }` (its NixOS settings), `unit` (its main systemd service, without `.service`, when its module has none named like the app or with its volumes: what its backup stops, its env goes to and `nixlab logs` shows; a test checks each entry's exists), `extra = app: { pkgs, ... }: { ... }` (a module of its own, for what needs `pkgs` or `config`). |
| `kubernetes` | `app: { image = ...; ... }` or `app: { chart = ...; values = ...; ... }` (below). |
| `volumes` | Its data, one volume each: `volumes.<name> = { size; native; kubernetes ? native; backup ? true; }` (below). An app with only one side only needs that side's path. |
| `move` | For data that isn't the same files on both sides (below). |
| `parity` | The defaults both sides must agree on (below). |
| `version` | Which side's version is the source of truth, `follows = "nixpkgs"` (the default) or `"image"`, kept in step by `nix run .#fix` (below). Optional. |

An entry can also be a function `{ lib, ... }: { ... }`, for `lib.mkOption` and the like. It gets what it asks for of `lib` and `images` (the pinned images, `images.<name>`), so `{ lib, images, ... }:` works too.

`app` is the app's settings with their defaults filled in: `host`, `node`, `runtime`, `proxies` (where its requests come from: the gateway's addresses, for an app that trusts `X-Forwarded-For` from them), `sso` (with single sign-on: `issuer`, `clientId`, `secretFile`, `caFile`, and on a [Kubernetes side](./glossary.md#kubernetes-side) also `secretName` and `secretKey`, the client secret's Secret), `secretFiles` (with `secrets`: each key's file, `app.secretFiles.<secret>.<key>`), and the entry's own `settings`.

### Its display name and icon

Without `meta.title` or `meta.icon`, the catalog page and the website's Apps page show an entry by its name, with its initial for an icon. `meta.title` gives it a real display name, e.g. `title = "Uptime Kuma";` for `uptime-kuma`. `meta.icon` gives it a real icon: name one of `pins/default.nix`'s `icons.names`, an SVG of [homarr-labs/dashboard-icons](https://github.com/homarr-labs/dashboard-icons) (Apache-2.0). Add the name there if it isn't pinned yet, then `nix run .#fix` (it writes the icon's hash into `pins/lock.json`).

### The Kubernetes side

**An image** maps onto `nixlab.webApp`: `image` plus any of its arguments (`port`, default the native one; `env`, `secretEnv`, `secrets`, `args`, `command`, `resources`, `runAsUser`, `container`, ...). Its volumes are its `volumes`, each mounted at its `kubernetes` path (default its `native` one) and backed up unless its `backup` is `false`. nixlab's `catalog/vaultwarden.nix` is one: its official image (pinned in `pins/default.nix`) as an unprivileged user, with the settings its NixOS form has, and its parity. So is `catalog/uptime-kuma.nix`, which also makes the app's admin account at its first start, the same way on both sides (natively before its unit starts, on Kubernetes in an init container).

**A chart** maps onto `nixlab.chartApp`: `chart` is a pin in `pins/default.nix` (`"<repo>/<chart>"`, nixlab's or yours: see [Adding Helm charts](./adding-charts.md)) or the pin itself (`{ repo; chart; version; chartHash; }`), with `values`, `service` and `port` (the chart's Service the route goes to, default `<name>` and 80), `secrets` and `extraResources`. Its `volumes` (`size`, `kubernetes`, no `native`) are claims nixlab makes and backs up, each given to the chart through `claims.<name>` in `catalog/handover/<name>.nix`.

What the platform owns isn't the entry's to say: `host`, `exposure`, `vpnGroups`, `auth`, `node`, the health path, the volumes and backups. nixlab applies them from the app's settings and `meta`, the same for every entry (setting one of them in `apps.<name>.kubernetes` is refused, with the setting to use instead). With single sign-on, an image gets its client secret mounted at `app.sso.secretFile` (and, with the internal CA, a CA bundle that trusts Dex at `app.sso.caFile`); a chart reads it from the Secret `app.sso.secretName`.

### Secrets

A password or key the app needs is declared, not made by a unit at its first start, so its users read it with `nixlab secrets get` and it's kept in your repository, encrypted, with the [lab](./glossary.md#lab)'s other secrets:

```nix
secrets.admin-account.password.generate = 24; # 24 random bytes, as hex
native.nixos = app: {
  services.nextcloud.config.adminpassFile = app.secretFiles.admin-account.password;
};
```

Each `<secret>` is the Kubernetes Secret `<app>-<secret>` in the app's namespace, in a file of its own (`secrets/k8s/<app>/<app>-<secret>.yaml`), so the [render](./glossary.md#render) workflow generates it on the next push to `main` (or `nixlab secrets sync` now). Each key is a value named `<app>_<secret>_<key>` (`-` as `_`: `nextcloud_admin_account_password`), for `nixlab secrets get`, `set` and `list`. Instead of `{ generate = <bytes>; }` a key can name a value you set yourself (`"myapp_api_token"`: `nixlab secrets sync` asks for it).

The NixOS form reads each key from a file, `app.secretFiles.<secret>.<key>`, wherever it runs: on Kubernetes the Secret is mounted in its pod at `/nixlab/secrets/<secret>/` (a NixOS image's, or an image's), natively it's sops-nix's copy on its [node](./glossary.md#node), `/run/secrets/nixlab-<app>-<secret>-<key>`. Either way the file is root's only: read it with systemd's `LoadCredential` (as nixpkgs' modules do for their `*File` options), or as root. A new value restarts the pod, or natively the app's main unit (`native.unit`). A chart reads the Secret `<app>-<secret>` itself.

### Equivalent defaults

Both sides start from the same behaviour, set by the entry: the NixOS module's and the chart's or image's own defaults aren't relied on where they matter. Above all the security ones: sign-ups off, admin pages closed, listening only where the gateway reaches it.

### Overrides: each runtime in its own words

Users change an app per [runtime](./glossary.md#runtime), in that side's own vocabulary, over the entry's values:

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

### Versions: which side follows which

An entry with both a NixOS form and an image runs the same release on both: a database a newer release migrated may not open in an older one, so a runtime switch would be one-way. Its `version` says which side is the source of truth, and `nix run .#fix` moves the other one, in CI on every Renovate branch (the weekly `flake.lock` update among them), so nobody edits a version or a hash by hand:

```nix
# nixpkgs' package decides: its version is the image's tag.
version = {
  follows = "nixpkgs"; # the default
  package = "forgejo-lts"; # its nixpkgs attribute (default: the entry's name)
  tagSuffix = "-rootless"; # the tag is tagPrefix + version + tagSuffix
};
```

With `follows = "nixpkgs"`, fix sets the image's tag (`pins/default.nix`, `images.<image>`, default the entry's name) to the package's version, with its digest, whenever nixpkgs moves; Renovate never bumps that image's version (the rule is generated into `renovate.json5` with the update groups), only its digest. Pick it when nixpkgs' package is current enough, or when nixpkgs can't build the newer release (Vaultwarden: a newer rustc).

```nix
# The image decides: the native package is overridden to its tag's version.
version = {
  follows = "image";
  tagSuffix = "-slim";
  sources.uptime-kuma = {
    owner = "louislam"; # its GitHub repository, at tag tagPrefix + version
    repo = "uptime-kuma";
    npm = true; # also: cargo = true; nuget = true (.NET, one source at most)
  };
  override = { pkgs, version, sources }:
    pkgs.uptime-kuma.overrideAttrs (_: {
      inherit version;
      inherit (sources.uptime-kuma) src npmDeps;
    });
};
native.extra = app: { pkgs, ... }: {
  services.uptime-kuma.package = app.nativePackage pkgs;
};
```

With `follows = "image"`, Renovate bumps the image's tag (a new patch or minor version merges by itself once every check passes on the commit with fix's hashes, a rule generated like the one above; a new major waits for you), and fix computes everything the native package needs at that version: each source's `src` hash, its `npmDeps` and `cargoDeps` (`fetchNpmDeps`, `fetchCargoVendor`), and its .NET dependencies (from the package's own `fetch-deps`), all into `pins/lock.json` (`native.<app>`, its .NET dependencies at `native.<app>.nuget.<source>`: every lock lives there). `override` gets them as `sources.<source>.{src, npmDeps, cargoDeps, nugetDeps}` and returns the package at `version`; the NixOS form gets it as `app.nativePackage pkgs`. Pick it when nixpkgs lags behind the app's releases. A builder that reads a dependency before `mkDerivation` (`buildDotnetModule`'s `nugetDeps`) is overridden through it instead of `overrideAttrs`: `catalog/jellyfin.nix` is one.

`parity` should still compare the version on both sides (`inherit (config.services.<app>.package) version;` natively, the image's tag on Kubernetes): `catalog-parity` checks they're equal, and `catalog-versions` checks fix has nothing left to do (an image behind nixpkgs, hashes missing for the image's version), naming `nix run .#fix`. An entry without a NixOS form, or without parity, has no version to follow: leave `version` out.

### volumes: the data on both sides

`volumes.<name> = { size; native; kubernetes ? native; backup ? true; }` says where each volume lives on each side, for an app whose files are the same either way: it's how the lab carries an app's data when you change its runtime ([below](#switching-an-app-between-kubernetes-and-native)), and what its backup repository is named after (`<ns>-<app>-<name>`, shared by both runtimes). An entry with only one side only needs that side's path.

**A volume only one side has** (one-sided): `kubernetes = null` says it's native only, e.g. a local database's files where the Kubernetes side keeps its database elsewhere. A switch never snapshots it, and the other side has nothing of it to restore (on Kubernetes no claim is made for it); natively it's still the app's data (stamped when handed over, set aside when the app comes back, like the rest). Its content goes across through the app's `hooks` instead: `retire.before` puts it (a dump) into a volume both sides have, `takeover.before` takes it from there on the other side. Without those two hooks, the build refuses it (or say its data isn't carried: `move.enable = false`, or `fresh = true`), as it does a `convert` naming it. Nextcloud's chart switch is one ([Nextcloud](./nextcloud.md#switching-its-runtime)).

For an app whose data differs between the two (a different database, a different layout), say it can't be carried: `move = { enable = false; reason = "..."; };` (or only by some switches: `move."native->chart"`, [below](#switches-move)), or write how it's carried: a `convert` or `hooks` ([below](#hooks-and-conversions)). Overrides - `claims.<name>` (a chart's own name for the claim), `volumes.<name>.subPath`/`owner`/`exclude`, `convert` (a dump/load step between the two, or `handover.sqlite`/`handover.postgres`), `hooks` (your own steps at fixed points of a switch), `move` - go in `catalog/handover/<name>.nix` (an app of your own: `handover/<name>.nix` next to your entries, or `apps.<name>.handover` in `vars.nix`).

An entry of your own still written with `native.state`, `stateMap` or `noBackup` (from before v0.35.0) is refused, naming what to write instead; `nixlab doctor --fix` rewrites it for you when it's one literal volume, and otherwise says what to change by hand.

## Switching an app between Kubernetes and native

Change `apps.<name>.runtime` (or your `nixlab.app`'s `runtime`) and push: the lab converges, and the app's data follows. There's no command to run.

**What's needed:** per-app backups to S3 (`backups.apps.enable`, with an S3 target or off-site target: [Backups](./backups.md#per-app-backups)), which is how the data goes across, and Kubernetes. For your own `nixlab.app`, a `node` too (where its native side is), and an `image` (so it can run on Kubernetes). A catalog app is handed over when it can run either way in your lab: an entry with a Kubernetes side of its own, or one allowed as a NixOS image (`nixosImage = true`). Without per-app backups, the build warns that switching such an app's runtime won't carry its data (`fresh = true` says that's fine).

**What happens.** Both runtimes keep an app's data in the same restic repositories, one per state path, named after its volume on Kubernetes ([layout](./backups.md#the-repositories-layout)). The build can't know an app's history, so each side always has its step, which acts only when it has something to do:

1. **The side it leaves hands its data over** while it still has it: on Kubernetes, a Job in the app's namespace (`<app>-handover-<hash>`) mounts the volumes the app left (they're kept), waits two minutes for the app's last pod to stop, and takes a final snapshot of each; natively, a unit on the app's former node (`nixlab-handover-retire-<app>`, at once and every 15 minutes) does the same with its data in `/persist` (with `stateOn = "nas"`: the NAS node, from its pool). Then it writes the app's marker, `<namespace>-<app>.handover` next to the repositories, naming the snapshots, and stamps each path `.nixlab-retired`, so it's handed over once.
2. **The side it reaches takes it over** before the app starts: on Kubernetes, the init container `nixlab-handover` in the app's pod (VolSync's image: restic); natively, `nixlab-handover-<app>`, a unit the app's own unit requires. With the marker waiting for it, it restores each snapshot into the app's paths (natively at their `volumes.<name>.native` paths: a `DynamicUser`'s under `/var/lib/private`, given back to the service), and marks the marker taken. When its paths are empty and the data may be elsewhere (the marker points to the other side, there are backups but no marker, or S3 can't be read to tell), it waits for step 1, looking again every 15 seconds, and **never starts the app empty**: after 30 minutes it holds, saying why (`NixlabHandoverWaiting`, with the reason), and goes on looking, less often (natively the unit fails and systemd starts it again, a minute later, then up to every 15 minutes; on Kubernetes the init container waits on). Once the data comes, it restores it and the app starts. To start it empty anyway, set `fresh = true`, or put data in its paths.
3. A side that starts with data of its own, or a new app, writes the marker once to say the data lives there, so the other side knows to wait for it. (A new app is one whose repositories restic says don't exist; any other error reading them, such as S3 refusing the keys or not answering, counts as "can't read", and it waits as above.) If the marker can't be written, the app starts anyway, its data being there, but the run counts as failed (`NixlabHandoverStuck` natively, if it isn't fixed), and its next run writes it.

**Nothing is restored over data.** The takeover restores only into empty paths, or retired ones (their old data from before is set aside in `.nixlab-retired-<id>/` in the same path). If a path has data of its own while a [handover](./glossary.md#handover) waits for it, or its data is older than a handover the other side took, that's a **conflict**: the app doesn't start (natively its unit fails; on Kubernetes the pod's init container fails), nothing is overwritten, and `NixlabHandoverConflict` fires. Resolve it by choosing a side:
- keep the data the app has on the side it now runs on: delete the other side's copy (its volume, or its directory in `/persist`), and delete the marker repository (`restic`'s `<target>/volsync/<namespace>-<app>.handover`, from the bucket); or set `fresh = true`;
- keep the other side's: empty the app's paths on this side (stop it first), then restart it (`systemctl restart nixlab-handover-<app>`, or delete the pod): it takes the handover.

**A step that fails** (S3 down, a restore error) is tried again: natively by systemd, 30 seconds to a minute later, then less often; on Kubernetes, the retire Job up to 6 times (no run past 6 hours), and the takeover's init container as the pod restarts it. A failing takeover doesn't start the app. `NixlabHandoverStuck` fires for a step that keeps failing. A retire Job is deleted a day after it finished, and run again by the [GitOps](./glossary.md#gitops) controller (a done one does nothing; a failed one tries again).

**Old data stays.** The side the app left keeps its copy, stamped, unless `apps.<name>.keepOldData = false` (`keepOldData = false;` on a `nixlab.app`): then that side deletes it once the other has taken it over (the Job waits up to two hours; the node's unit checks every 15 minutes). Its volumes on Kubernetes are kept either way (as every volume is when its app goes).

**Data on the NAS** (`stateOn = "nas"`, your `nixlab.app`s natively): moving between nodes needs nothing, as before (only the mount moves). Kubernetes keeps state on its own volumes, so a runtime switch copies it like any app's: keep `stateOn = "nas"` while the app runs on Kubernetes (it's ignored there but says where its native data is), and the NAS node hands it over from its pool.

**Entries that can't be carried** (`move.enable = false`, or one switch's `move."<from>-><to>".enable = false`: [Switches](#switches-move)): running one on the side it doesn't run on by default is refused, naming the app, the switch and its reason, unless you set `apps.<name>.fresh = true`: it starts afresh there (its data on the other side stays). `fresh = true` turns the handover off for any app.

**Watching it:** `nixlab status` lists handovers in progress (a node's takeover or retire step that isn't simply done, a takeover waiting in a pod, a retire Job not done). Natively, `/run/nixlab/handover/<app>.<step>` says what each step last did, and with monitoring on the nodes write `nixlab_handover_waiting` (with its `reason`), `nixlab_handover_conflict` and `nixlab_handover_failed`. On Kubernetes, `kubectl -n <app> logs <pod> -c nixlab-handover` and `kubectl -n <app> logs job/<app>-handover-<hash>`.

**Not covered yet:** moving a native app between nodes without the NAS (its data stays on the old node), entries from a Helm chart (their volumes are the chart's), and `migrate` steps.

### Switches (`move`)

A switch is a pair of an app's forms, `"<from>-><to>"`: `native` (a NixOS module, or your `nixlab.app`'s image under Podman) and one of its Kubernetes forms, `image`, `chart` or `nixos-image` (its NixOS configuration as an image). An entry with an image or a chart and a NixOS form can make `native->image` (or `native->chart`), `native->nixos-image`, and each one back; your `nixlab.app` makes `native->image` and `image->native`. A change between two Kubernetes forms (Nextcloud's `kubernetesSide`) isn't a runtime switch: its data isn't handed over.

Every switch carries the data unless the overrides say otherwise:

```nix
# catalog/handover/<name>.nix: native <-> its chart isn't carried;
# native <-> its NixOS image is (the same layout on both sides).
move."native->chart" = { enable = false; reason = "a different layout on the chart's side"; };
move."chart->native" = { enable = false; reason = "a different layout on the chart's side"; };
```

`move = { enable = false; reason; }` is the shorthand for every switch; a switch's own entry wins over it. A refused switch is a build error naming the app, the switch and its reason (for a catalog app: when you run it on the side it doesn't by default, or ask for its opt-in Kubernetes side; for your `nixlab.app`: whenever it runs), unless `fresh = true`: it starts afresh there, its data on the other side staying. A name in `move` that isn't one of the app's switches is refused, with the list of those it has.

### Hooks and conversions

Two ways to write what a switch does beyond restoring the same files, the same for a [catalog entry](./glossary.md#catalog-entry) (`catalog/handover/<name>.nix`, `apps.<name>.handover`) and your `nixlab.app` (its `handover`):

**`convert`**: data that isn't the same files on both sides, in some volumes (`volumes = [ "<volume>" ]`). The side it leaves runs `dump` in each one's directory (the app stopped), into `.nixlab-convert/`, which its snapshot carries in place of `exclude`; the side it reaches runs `load` there after the restore, before the app starts. `packages = pkgs: [ ... ]` are on `PATH` natively; on Kubernetes they run in `image` (with `/bin/sh`). `handover.sqlite { volume; files; }` and `handover.postgres { volume; }` are ready-made ones. One direction, or one switch, can have its own `dump`, `load` and `exclude` over the shared ones: `convert.toKubernetes`/`convert.toNative`, or `convert."native->chart"` (a switch's wins over its direction's; with none of them, that way has no conversion).

**`hooks`**: your own shell at five fixed points of every switch that hands data over:

| Hook | Runs on | When |
|---|---|---|
| `retire.running` | the side it leaves | **while the app is still up there**, before anything stops it (see below: this is the only one of the five that is) |
| `retire.before` | the side it leaves | when it has data to hand over, before a conversion's dump and the snapshots (the app is already stopped there: the switch removed it) |
| `retire.after` | the side it leaves | after the snapshots, the marker and the `.nixlab-retired` stamps (before `keepOldData = false` deletes anything) |
| `takeover.before` | the side it reaches | after the restore (and a conversion's load), the files given to their owner, before the app starts |
| `takeover.after` | the side it reaches | after the app starts (natively, a unit after the app's; on Kubernetes, a Job after its workload: with Argo CD in a later sync wave, once it's healthy; with Flux or without GitOps, next to it, so wait for the app in the hook) |

Each is a string of shell (POSIX `sh`, run under `set -eu`), the same on both sides, or `{ native = "..."; kubernetes = "..."; }` for each side's own (a side left out has none). Natively one can also be a script (`pkgs.writeShellScript ...`, as `native`: its store path isn't in a Kubernetes container). It gets:

| Variable | |
|---|---|
| `APP` | the app's name |
| `SIDE` | where it runs: `native` or `kubernetes` |
| `HOOK` | `retire.running`, `retire.before`, `retire.after`, `takeover.before` or `takeover.after` |
| `DIRECTION` | `toKubernetes` or `toNative` |
| `FROM`, `TO` | the switch's forms: `native`, `image`, `chart`, `nixos-image` (branch on them for one switch's own steps) |
| `HANDOVER_ID` | the handover's id (`<time>-<side it left>`; empty in `retire.before` and `retire.running`, before there is one) |
| `VOLUMES` | its volumes' names, space-separated (empty for `retire.running` on Kubernetes: see below) |
| `VOLUME_<NAME>` | each volume's data directory on this side (its name in capitals, other characters `_`: `var-lib-nextcloud` is `VOLUME_VAR_LIB_NEXTCLOUD`; none for `retire.running` on Kubernetes) |

The working directory is `/`: use the `VOLUME_*` paths.

**`retire.running` is different**: the other four only ever run once the switch has already taken the app down on the side it leaves (natively, the unit that would run them is gone with it; on Kubernetes, the app's workload is pruned before the retire Job's wave runs). `retire.running` exists to act on the app *while it's still serving*, e.g. to turn on its own maintenance mode or flush something it would rather not lose, before anything stops it:

- **Natively**, it's the `ExecStop` of a companion unit next to the app's own (`nixlab-handover-running-<app>`), ordered `After=` the app's unit: systemd stops units in the reverse of their start order (`man systemd.unit`), so starting after the app means stopping before it. It runs on every stop of the app's unit for as long as that companion exists (which is for as long as this generation runs the app natively) - a genuine runtime switch, but also a plain `systemctl restart` or a reboot: nothing here can tell those apart before the new generation is in place, since switch-to-configuration stops units using the generation that's being left, which knows nothing of what's coming. Read your own app's state (or `$HANDOVER_ID`/the marker, if you need to) if you only want to act on a real handover.
- **On Kubernetes**, it's a Job of its own, in the sync wave ahead of everything else in the app (the same one the takeover's claims use): Argo CD waits for it to be healthy before the next wave prunes the app's workload (the same ordering the retire Job's own wave already depends on: `pruneLast = false`, "Hooks and conversions" above). Because the app's pod hasn't been pruned yet, it still has the claims mounted (`ReadWriteOnce`): this hook's container mounts none of them, and gets no `VOLUME_*`. Reach the app over its own Service (e.g. its health endpoint, or its own maintenance-mode API) if it needs to touch live state.

Either way it runs once per generation (no `.nixlab-hook-<hook>` pending marker: natively the companion unit itself gives it "once"; on Kubernetes the Job is kept once done, like the takeover's, and never runs again) and, unlike the other four, nothing retries it once it's run: there's nothing left to retry it against (the app is already gone natively; the Job stays Complete on Kubernetes). A failure still shows (`nixlab_handover_failed`, `NixlabHandoverStuck`, the Kubernetes Job's own pod retries up to its `backoffLimit`) and never blocks the rest of the handover (the data still moves). So it must still be idempotent, same as the rest.

**Where it runs.** Natively, as root, in the handover's own unit (`nixlab-handover-<app>`, `nixlab-handover-retire-<app>`, `nixlab-handover-running-<app>`; `takeover.after` in `nixlab-handover-after-<app>`), with `bash`, coreutils, restic and `hooks.packages = pkgs: [ ... ]` on `PATH` (the app's own commands are at their full path, e.g. `/run/current-system/sw/bin/nextcloud-occ`). On Kubernetes, as root, in a container of its own (`nixlab-hook-<hook>`: `nixlab-hook-retire-before`, ...) in the handover's Jobs, with the volumes at `/nixlab-handover/<claim>` (the `VOLUME_*` paths, `retire.running` excepted), the `nixlab-handover` Secret's keys (S3, restic's password) and `hooks.envFrom`'s (e.g. `[ { secretRef.name = "<app>-db"; } ]`, a database's password; `secretRef.optional = true` for one that's there only on some switches) in its environment; the image is `hooks.image`, else VolSync's (a shell and restic, little more): give your own for your tools (with `/bin/sh` and coreutils).

**When one fails**, the switch fails the same way a failing restore does: the step is tried again (natively by systemd; on Kubernetes the Job retries the pod; `retire.running` excepted, above), `NixlabHandoverStuck` (or, for a `takeover.before` on Kubernetes, `NixlabHandoverConflict`) fires, and a failing `retire.before` or `takeover.before` hook keeps the app from starting on the new side (the data isn't handed over, or not taken over, until it succeeds; `retire.after` and `takeover.after` run once it is, so theirs alert and are retried without holding the app). Runs resume: a hook that hasn't succeeded is pending (a `.nixlab-hook-<hook>` file in each volume, removed once it has run) and runs again on the next try, as `retire.before` does while the data isn't handed over yet. So **a hook must be idempotent**: running it twice does no harm.

```nix
# catalog/handover/<name>.nix (or a nixlab.app's handover): the app's
# own repair after it lands on either side, a marker for its own logs.
{ lib, ... }:
{
  hooks = {
    takeover.before = ''
      echo "$FROM -> $TO ($HANDOVER_ID)" >> "$VOLUME_DATA/.switched"
    '';
    takeover.after = {
      native = "/run/current-system/sw/bin/myapp-ctl repair";
      kubernetes = "myapp-ctl --data $VOLUME_DATA repair";
    };
    image = "docker.io/example/myapp-tools:1.2.3";
  };
}
```

Names it doesn't know (`hooks.retire.beforee`, a `convert.toKubernets`) are refused, with the ones it has.

## Docs for your entry

The catalog page's summary is `meta.description`; everything else is derived (its settings, its runtimes, its data). The rest of its prose - an `intro`, `notes` (a list), `firstSteps` (a list: what to do once it's enabled), `upgrade` (a list of `{ since; text; }`) and `data` (a note on its data, beyond the generated table) - goes in a sibling file, `catalog/docs/<name>.nix` (yours: `<your catalog>/docs/<name>.nix`), never in the entry itself (it's hashed into its NixOS image's tag):

```nix
# catalog/docs/whoami.nix
{
  firstSteps = [
    "`apps.whoami.enable = true;` brings it up at `https://whoami.<domain>`."
  ];
}
```

The catalog loader merges it into the entry's `meta.docs`. `nix run .#new -- catalog-app <name>` writes a stub for you, with its own `# TODO(new):` line. Every entry gets its own page automatically, `docs/apps/<name>.md` (`catalog/_apps-page.nix`); this prose is its "Getting started" section, for every entry that has any.

## Testing an entry

nixlab's own tests show the whole path with a test-only entry (`tests/catalog/whoami.nix`, read through `extraCatalog`): its setting reaching both sides, both overrides, the warning, `volumes`, an entry overriding one of nixlab's by name, and its parity. For an entry in nixlab, also add it to a `vm-catalog-*` test (it comes up, answers over HTTPS through the gateway, and again after a restart), then regenerate the docs: `nix run .#fix` (`docs/catalog.md` and the entry's own `docs/apps/<name>.md`).
