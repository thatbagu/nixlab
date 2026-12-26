# Import data from Docker or another platform

`nixlab import data <app> <source>` moves an app's existing data (from
Docker, another server, or a backup) into the same app on nixlab, reading
only the app's own catalog entry: which images it recognizes and where
their data maps onto the app's own volumes. Full reference:
[Bringing Your Data](https://nixlab.sh/docs/importing-data.md).

**Dry run by default**: it only prints each volume's source, target, size
and owner, and the database and `after` steps - nothing changes. `--apply`
does it for real.

## Before you start

1. **Turn the app on** first (`apps.jellyfin.enable = true;` in
   `vars.nix`, pushed and deployed): there has to be somewhere for the
   data to land. See [Add a catalog app](add-catalog-app.md).
2. **Check the version** matches, or is one nixlab's version can upgrade
   from - the app's own settings page
   (`https://nixlab.sh/docs/apps/<name>.md`) says which, under "Moving
   your data in".

## `<source>`

- **A folder**: local (`/path/to/old/jellyfin`), or over SSH
  (`user@host:/path`).
- **A Docker named volume**: `docker:<volume>`, or `docker:<volume>@host`
  on another machine over SSH (`docker volume inspect <volume>` to find
  its name).
- **An archive**: `.tar`, `.tar.gz`, `.tar.zst` or `.zip`, local or over
  SSH.
- **A restic snapshot**: the literal `restic`, with `--restic-repo <repo>`
  and `--restic-snapshot <id>` (default `latest`).

## Doing it

```bash
# 1. See what it would do - always run this first:
nixlab import data jellyfin docker:jellyfin_config@192.168.1.50

# 2. Only once the plan above looks right, and the user has confirmed it:
nixlab import data jellyfin docker:jellyfin_config@192.168.1.50 --apply

# An app with a database: give its dump too (its own settings page says
# the exact format its load path expects).
nixlab import data nextcloud /mnt/old-server/nextcloud --db-dump ./nextcloud.dump --apply
```

`--image <name>` picks which of the app's recognized image layouts the
source matches; without it, nixlab guesses from what's actually there and
refuses, listing the candidates, if it's ambiguous.

Natively, the app is stopped, each volume's data replaced and given back
its owner, then started again. On Kubernetes, it's scaled to 0, each
volume's claim filled through a short-lived helper pod, then scaled back
up. Either way this **replaces** whatever the app already had in that
volume.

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
