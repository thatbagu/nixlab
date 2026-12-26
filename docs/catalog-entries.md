# Writing a Catalog Entry

This page is for adding an app to the catalog, yours or nixlab's own. You'll end with one file that turns the app on, the same way for everyone.

A [catalog](./catalog.md) [app](./glossary.md#app) is one file of data: what the app is, how it runs [natively](./glossary.md#native) (its NixOS module), how it runs on Kubernetes (its official [image](./glossary.md#image) or upstream Helm [chart](./glossary.md#chart)), and where its data lives on each side. nixlab does the rest: the route and certificate, who can reach it, the login, [single sign-on](./glossary.md#sso), the volumes and their backups, the status page.

nixlab's own entries are in `catalog/` in nixlab. Yours go in your repo's `catalog/`, one `<name>.nix` each, in the same format. `mkFlake` picks the directory up automatically, or you can give it yourself: `mkFlake { src = ./.; extraCatalog = ./catalog; }` (a directory, or an attrset of entries).

Your entries are first-class: turned on the same way (`apps.<name>.enable = true`), typed the same way, and an entry of yours **wins over nixlab's of the same name**, so you can also replace one of nixlab's. Files starting with `_` are skipped, like in `apps/`. An entry can also be a directory, `catalog/<name>/default.nix`, with files of its own next to it (helpers it imports).

## Catalog tiers

Every entry has `meta.tier`, required: `"popular"` or `"standard"`. The checks each one needs are derived from the tier, not a list of app names:

- **popular**: full runtime switching - a NixOS form (`native`) and a real Kubernetes side of its own (`kubernetes`: an image or chart, not only a [NixOS image](./glossary.md#nixos-image) fallback), `parity` (the defaults they share), and its data carried between the two by default (`move`, or no override at all).
- **standard**: one recommended form - whichever side is better maintained upstream (a nixpkgs module, or the official image or chart). No switching is required, so there's nothing else to check beyond what every entry already needs (its NixOS module, or a Kubernetes-only `module`).

Both tiers get the same things beyond that: their own generated page (`docs/apps/<name>.md`), the generic catalog VM test (it comes up, answers through the gateway, and again after a restart), the same CI checks, and its own [import section](./catalog-entries-writing.md#the-import-section) (recognition, path mapping, its database and an after step), mostly derived.

`nix run .#new` writes a new entry as `tier = "standard"`: the safer default when you don't yet know whether an app needs switching. Your own entries (`extraCatalog`, above) default to `"standard"` too when you leave `meta.tier` out.

**Promotion.** A `"standard"` entry moves to `"popular"` once it meets the popular checks above (go write the Kubernetes side, the parity, the switching) *and* there's demand for it: open an [issue](https://github.com/nixlab-sh/nixlab/issues) or a [discussion](https://github.com/nixlab-sh/nixlab/discussions) saying people are asking for it, or linking the requests. Checks are never weakened to call an entry popular; an entry that doesn't meet them stays standard, however popular the app is.

**One maintainer.** nixlab has one maintainer today ([GOVERNANCE.md](https://github.com/nixlab-sh/nixlab/blob/main/GOVERNANCE.md)), which is honestly a risk for anyone who depends on it - but a smaller one than it looks: a lab is a pinned flake input, so it keeps working on its pinned release whatever happens to the project, and between plain NixOS and your own `restic` backups, you never lose your lab even if nixlab itself stalled. We'd still rather it didn't: nixlab wants more maintainers, and this guide, writing one catalog entry, is the natural first contribution. The path from there is review rights, then merge and release rights - said so in [GOVERNANCE.md](https://github.com/nixlab-sh/nixlab/blob/main/GOVERNANCE.md#continuity).

## Core provider tiers

The lab's own core services behind one interface - DNS (`dns.provider`), single sign-on (`sso.provider`), the gateway (`gateway.implementation`), GitOps (`gitops.engine`) and the pod network (`network.stack`) - have tiers too, the same idea as a catalog entry's `meta.tier` but a provider's own data (`tier` in its `contract.nix` or `meta.nix`, next to its `title`): required, `"core"` or `"standard"`.

- **core**: the layer's default - what a fresh lab gets without choosing. Exactly one provider per layer, checked by a test (`tests/unit/core-dns.nix`, `sso.nix`, `core-gateway.nix`, `gitops.nix`). The gateway has both a native side and a Kubernetes side (`kubernetes.enable`), so it has one core per runtime: Traefik on Kubernetes, Caddy natively.
- **standard**: every other provider - just as supported, not the default.

Today: Pi-hole (DNS), Authelia (SSO), Traefik and Caddy (the gateway), Argo CD (GitOps) and flannel (the pod network) are core; Blocky, AdGuard Home and Technitium DNS Server, Dex, Cilium's gateway, Flux and Cilium (the pod network) are standard.

A new provider defaults to `"standard"`: promoting one to core (replacing the layer's default) is a maintainer's call, not automatic - same reasoning as a catalog entry's tier, above.

Shown from this same data: the website's [Apps page](https://nixlab.sh/apps.html)'s "Built in" cards (`lib/build/catalog-site.nix`, `tools/ci/apps-page.py`'s Tier filter) and [Choosing the Core](./choices.md)'s provider tables, which lead with each layer's core provider.

This topic continues on five pages:

- [Writing an Entry](./catalog-entries-writing.md): the minimal entry, its format, its display name and icon, its Kubernetes side, secrets, settings and parity.
- [Volumes and Data](./catalog-entries-volumes.md): where an app's data lives on each side, and volumes only one side has.
- [Switching Runtimes](./catalog-entries-switching.md): moving an app between Kubernetes and native, `move`, `convert` and `hooks`.
- [Versions and Updates](./catalog-entries-versions.md): which side's version is the source of truth (`version.follows`), kept in step automatically.
- [Testing an Entry](./catalog-entries-testing.md): nixlab's own tests for a catalog entry, and the VM test for one of nixlab's own.

The sections below are redirects, kept so older links still land on the right page.

## Start with `nix run .#new`

`nix run .#new -- catalog-app <name>` writes a stub entry with every part filled in, or marked `# TODO(new):`. See [Start with `nix run .#new`](./catalog-entries-writing.md#start-with-nix-run-new).

## The Kubernetes side

An image maps onto `nixlab.webApp`; a chart maps onto `nixlab.chartApp`. See [The Kubernetes side](./catalog-entries-writing.md#the-kubernetes-side).

## Secrets

A password or key the app needs is declared in the entry, not made by a unit at its first start. See [Secrets](./catalog-entries-writing.md#secrets).

## volumes: the data on both sides

`volumes.<name> = { size; native; kubernetes ? native; backup ? true; }` says where each volume lives on each side. See [Volumes and Data](./catalog-entries-volumes.md#volumes-the-data-on-both-sides).

## Switching an app between Kubernetes and native

Changing `apps.<name>.runtime` and pushing moves an app's data along with it, with no command to run. See [Switching an app between Kubernetes and native](./catalog-entries-switching.md#switching-an-app-between-kubernetes-and-native).

## Switches (`move`)

A switch is a pair of an app's forms, `"<from>-><to>"`, and each one carries the app's data unless an override says otherwise. See [Switches](./catalog-entries-switching.md#switches-move).

## Hooks and conversions

Your own shell at fixed points of a switch, or a `dump`/`load` conversion for data that isn't the same files on both sides. See [Hooks and conversions](./catalog-entries-switching.md#hooks-and-conversions).
