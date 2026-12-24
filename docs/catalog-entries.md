# Writing a Catalog Entry

This page is for adding an app to the catalog, yours or nixlab's own. You'll end with one file that turns the app on, the same way for everyone.

A [catalog](./catalog.md) [app](./glossary.md#app) is one file of data: what the app is, how it runs [natively](./glossary.md#native) (its NixOS module), how it runs on Kubernetes (its official [image](./glossary.md#image) or upstream Helm [chart](./glossary.md#chart)), and where its data lives on each side. nixlab does the rest: the route and certificate, who can reach it, the login, [single sign-on](./glossary.md#sso), the volumes and their backups, the status page.

nixlab's own entries are in `catalog/` in nixlab. Yours go in your repo's `catalog/`, one `<name>.nix` each, in the same format. `mkFlake` picks the directory up automatically, or you can give it yourself: `mkFlake { src = ./.; extraCatalog = ./catalog; }` (a directory, or an attrset of entries).

Your entries are first-class: turned on the same way (`apps.<name>.enable = true`), typed the same way, and an entry of yours **wins over nixlab's of the same name**, so you can also replace one of nixlab's. Files starting with `_` are skipped, like in `apps/`. An entry can also be a directory, `catalog/<name>/default.nix`, with files of its own next to it (helpers it imports).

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
