# Volumes and Data

This page is for an entry's data: where each volume lives on each side, and what happens when an app can't carry some of its data between runtimes. For moving a running app between runtimes, see [Switching Runtimes](./catalog-entries-switching.md).

## Volumes: the data on both sides

`volumes.<name> = { size; native; kubernetes ? native; backup ? true; }` says where each volume lives on each side, for an app whose files are the same either way. It's how the lab carries an app's data when you change its runtime (see [Switching an app between Kubernetes and native](./catalog-entries-switching.md#switching-an-app-between-kubernetes-and-native)), and what its backup repository is named after (`<ns>-<app>-<name>`, shared by both runtimes). An entry with only one side only needs that side's path.

**A volume only one side has** (one-sided): `kubernetes = null` says it's native only, e.g. a local database's files where the Kubernetes side keeps its database elsewhere.

A switch never snapshots a one-sided volume, and the other side has nothing of it to restore (on Kubernetes no claim is made for it). Natively it's still the app's data: stamped when handed over, set aside when the app comes back, like the rest.

Its content goes across through the app's `hooks` instead. `retire.before` puts it (a dump) into a volume both sides have; `takeover.before` takes it from there on the other side. Without those two hooks, the build refuses it, unless you say its data isn't carried (`move.enable = false`, or `fresh = true`); it refuses a `convert` naming a one-sided volume the same way. Nextcloud's chart switch is one ([Nextcloud](./nextcloud.md#switching-its-runtime)).

For an app whose data differs between the two sides (a different database, a different layout), say it can't be carried: `move = { enable = false; reason = "..."; };`, or only by some switches, `move."native->chart"` (see [Switches](./catalog-entries-switching.md#switches-move)). Or write how it's carried: a `convert` or `hooks` (see [Hooks and conversions](./catalog-entries-switching.md#hooks-and-conversions)).

Overrides go in `catalog/handover/<name>.nix` (an app of your own: `handover/<name>.nix` next to your entries, or `apps.<name>.handover` in `vars.nix`):

- `claims.<name>` (a chart's own name for the claim)
- `volumes.<name>.subPath`/`owner`/`exclude`
- `convert` (a dump/load step between the two, or `handover.sqlite`/`handover.postgres`)
- `hooks` (your own steps at fixed points of a switch)
- `move`

An entry of your own still written with `native.state`, `stateMap` or `noBackup` (from before v0.35.0) is refused, naming what to write instead. `nixlab doctor --fix` rewrites it for you when it's one literal volume, and otherwise says what to change by hand.
