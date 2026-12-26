---
name: nixlab
description: Recipes for operating a nixlab (https://nixlab.sh) homelab from its repo - a self-hosting platform built on NixOS and k3s, configured in vars.nix/apps/catalog/. Use this when working in a nixlab lab repo, or when asked to add or write an app, switch an app's runtime, import data from Docker or another platform, debug a failing app, restore a backup, or add a node to a nixlab lab.
---

# nixlab

Recipes for the everyday nixlab tasks a coding agent gets asked to do in a lab
repo (the repo made by `nixlab start` / `nix flake init -t` / `sh nixlab.sh
new`: `vars.nix`, `apps/`, `catalog/`, `hosts/<hostname>/`, `secrets.yaml`).

**Read the repo's own `AGENTS.md` first** (and `CLAUDE.md`, which points to
it): it has the full layout, the edit -> check -> commit -> push workflow,
and the complete "never without asking" list. This skill only adds
task-specific how-to; it doesn't repeat that file.

In your lab's repo, `nix develop` (or direnv) puts `nixlab` on your `PATH`;
without Nix, `sh nixlab.sh <command>` runs the same commands. The full
command reference: <https://nixlab.sh/docs/cli.md>.

## Recipes

Load the one recipe the task needs; each is self-contained.

| Task | Recipe |
|---|---|
| Turn on a catalog app (Jellyfin, Vaultwarden, ...) | [recipes/add-catalog-app.md](recipes/add-catalog-app.md) |
| Write your own app (an image, a Compose file, a Helm chart) | [recipes/write-your-own-app.md](recipes/write-your-own-app.md) |
| Move an app between Kubernetes and native, with its data | [recipes/switch-runtime.md](recipes/switch-runtime.md) |
| Bring an app's existing data in from Docker or another platform | [recipes/import-data.md](recipes/import-data.md) |
| An app is broken: find out why | [recipes/debug-app.md](recipes/debug-app.md) |
| Restore an app (or everything) from backups | [recipes/restore-backup.md](recipes/restore-backup.md) |
| Add a machine to the lab | [recipes/add-node.md](recipes/add-node.md) |

## Never without asking first

Every recipe above ends with this same rule; it's here once more because
it's the one thing this skill must never let slip. These commands change or
destroy real machines or data. Explain what will happen and wait for
explicit confirmation before running any of them:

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
