# Restore a backup

`nixlab restore` replaces an app's current data with a backup's. **Always
confirm with the user before running it** - it's one of the commands that
deletes/replaces data (see the safety list below); it asks you to confirm
too, unless `--yes` is added.

Full reference, including the volume- and storage-class-level commands run
on a node: [Backups & Restore](https://nixlab.sh/docs/backups.md).

## One app

```bash
nixlab restore jellyfin                               # its latest backup
nixlab restore --as-of 2026-11-10T08:00:00Z jellyfin   # the last before that time
```

It stops whatever uses the volume (pausing Argo CD/Flux so they don't
restart it mid-restore), replaces the volume's contents - **files written
since the backup are deleted** - and starts everything again.

## A database

```bash
nixlab restore --db myapp/myapp-db   # a nixlab.database, from its latest dump
```

For an app with a database dump built in (e.g. Nextcloud), restore the app
first, then its database the same way; see its own settings page for the
exact steps.

## Everything, into a new cluster

After a rebuilt master or a brand-new cluster, every app starts empty, so
its first backups are *of those empty volumes* - restore as of a time
**before** that:

```bash
nixlab restore --all --as-of 2026-11-19T06:38:41Z
```

## Moving a volume to another storage class

After `storage.enable` changes (the `VolumeStorageClassChanged` alert names
which app):

```bash
nixlab restore --storage-class longhorn myapp
```

Needs that app's per-app backups to be on already (they carry the data
across); backs it up, deletes the old volume, recreates it on the new
class, restores into it.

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
