# Switch an app's runtime, with its data

Moving an app between Kubernetes and native (`apps.<name>.runtime`, or a
`nixlab.app`'s own `runtime`) carries its data along automatically - there
is no command to run for the move itself, only the setting change. Full
story, every edge case: [Switching Runtimes](https://nixlab.sh/docs/catalog-entries-switching.md);
the short version here.

## Before you touch it

**Per-app backups must be on**, or the data isn't carried:

```nix
# vars.nix
backups.apps.enable = true; # with backups.target (and backups.s3Endpoint) set
```

Without it, `nix flake check` / `nixlab render` warns that switching that
app's runtime won't carry its data. If you (or the user) are fine starting
that side empty, that's what `apps.<name>.fresh = true` says - **ask
first**, it's a data-loss setting (see the safety list below).

For your own `nixlab.app` (not a catalog app), the native side also needs
`node` set, and an `image` (so it can run on Kubernetes too). Some catalog
entries don't support every switch (`move.enable = false` on one
direction): the build error says which, and why, if you try it anyway.

## Making the switch

1. Change the setting, in `vars.nix`:
   ```nix
   apps.jellyfin.runtime = "native"; # or "kubernetes"
   ```
2. `nixlab render` / `nix flake check`, commit, push.
3. After it deploys: the side it leaves hands its data over (a final
   snapshot), and the side it reaches restores it before the app starts -
   automatic, usually a few minutes.

## Watching it

- `nixlab status` lists handovers still in progress.
- Natively: `journalctl -u nixlab-handover-<app>` (the takeover, the side
  it's moving to) or `-u nixlab-handover-retire-<app>` (the side it left).
- On Kubernetes: `kubectl -n <app> logs <pod> -c nixlab-handover`, and
  `kubectl -n <app> logs job/<app>-handover-<hash>` for the retiring side.
- The app won't start empty: if its new side finds no data yet, it waits
  (`NixlabHandoverWaiting`) and keeps checking, rather than losing anything.

**A conflict** (data already exists on the side taking over, or it's older
than what's being handed over) stops the app from starting rather than
overwriting anything (`NixlabHandoverConflict`). Resolving it means picking
a side's data to keep and clearing the other's - **always confirm with the
user which copy to keep before deleting either one**. Details:
[Switching Runtimes: Nothing is restored over data](https://nixlab.sh/docs/catalog-entries-switching.md#switching-an-app-between-kubernetes-and-native).

## Never without asking first

These change or destroy real machines or data. Explain what will happen and
wait for explicit confirmation before running any of them:

- **Commands that wipe a disk or a machine:** `nixlab install`,
  `nixlab add-node`, `nixlab replace-node`, `nixlab remove-node`,
  `nixlab reinstall`.
- **Commands that delete or replace data/volumes:** `nixlab restore`,
  `nixlab import data` (especially with `--apply`).
- **Setting `fresh = true`** on an app (`apps.<name>.fresh`): its data is
  *not* carried over on its next runtime switch.
- **`nixlab rekey`**: replaces the age key that decrypts `secrets.yaml`.
- **Printing or committing secret values**: never run `nixlab secrets get`
  and paste the output anywhere, and never put a decrypted secret in a
  commit, a comment, or your own output.
- **Any `--force` flag** (e.g. `nixlab secrets set --force`,
  `nixlab import data --force`, `nixlab upgrade --force`): it skips a
  safety check on purpose.

Safe to run freely: `nixlab render`, `nix flake check`, `nixlab status`,
`nixlab doctor` (without `--fix`), `nixlab logs`.
