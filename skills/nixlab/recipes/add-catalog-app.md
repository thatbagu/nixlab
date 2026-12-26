# Add a catalog app

For a popular self-hosted app nixlab already knows (Jellyfin, Vaultwarden,
Immich, ...): the [App Catalog](https://nixlab.sh/docs/catalog.md) lists
every one.

1. **Find its name and defaults.** Each app has its own settings page at
   `https://nixlab.sh/docs/apps/<name>.md`, e.g.
   <https://nixlab.sh/docs/apps/jellyfin.md>: its default `host`,
   `exposure`, which volumes it keeps, and (for `nixlab import data`) the
   images it recognizes for bringing existing data in.
2. **Turn it on**, in `vars.nix`:
   ```nix
   apps.jellyfin.enable = true;
   ```
3. **Adjust it, if needed** - still in `vars.nix`, on the same
   `apps.<name>.*` attribute (every app has `exposure`, `host`, `runtime`,
   `auth`, and more; see the app's own settings page, or
   [Adding Apps: who can reach an app](https://nixlab.sh/docs/adding-charts.md#who-can-reach-an-app-exposure)
   for `exposure`):
   ```nix
   apps.jellyfin.exposure = "vpn"; # default is usually "lan"
   ```
4. **Check it**: `nixlab render` (builds the manifests into `./result`)
   and/or `nix flake check` - the same check CI runs on every push.
5. **Commit, then push.**
6. **After CI passes**, `nixlab status` (or `nixlab status --offline` for
   just the addresses, no SSH) shows it `Synced` and `Healthy`, at
   `https://<name>.<domain>` (or the `host` you set).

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
