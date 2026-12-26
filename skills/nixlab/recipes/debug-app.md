# Debug a failing app

## Start here

```bash
nixlab status               # every node, the apps, certificates, backups, volumes
nixlab status --offline     # just your apps' addresses and routes, from the repo, no SSH
nixlab logs <app>            # its logs wherever it runs (-f to follow, --since 1h)
nixlab doctor                 # checks the repo, keys, secrets, and the machines - changes nothing
```

None of these change anything; run them freely. `nixlab doctor --fix` goes
further (and commits/pushes a fix) - see the safety list below before
running that.

## Common causes

From [Troubleshooting](https://nixlab.sh/docs/troubleshooting.md) (the full
table has more):

| Symptom | What it usually is |
|---|---|
| Argo CD app `OutOfSync` or `Degraded` | `kubectl -n argocd get applications`, then the status message in the Argo CD UI says why. It retries by itself for an hour. |
| Argo CD gave up (`ArgoAppSyncFailed`) | `kubectl -n argocd get application <app> -o jsonpath='{.status.operationState.message}'`. Fix it and push - a new commit syncs again. |
| App waits for its data after a runtime switch (`NixlabHandoverWaiting`) | It hasn't been handed over yet, or S3 can't be read. See [Switch an app's runtime](switch-runtime.md). |
| Native app down (`NixlabNativeAppDown`) | On its node: `systemctl status podman-<app>` (or its NixOS service name) and `journalctl -u` the same. It's down while its node is. |
| `apps.<name>`: no such catalog app | A typo - the error lists the names that exist. |
| `"x" isn't a nixlab setting` | A typo, or a setting a release renamed - `nixlab doctor` names it, `nixlab doctor --fix` rewrites the plain renames. |
| CI says a secret is missing | Run the `nixlab secrets set` command it prints (a value from elsewhere), or `nixlab secrets sync` (one only your key can add), then commit and push. |
| `AppBackupOutOfSync` / `BackupNotRecent` | The target (S3, NFS) wasn't reachable for a scheduled backup; it catches up on its own, or `nixlab backup <app>` now. |

For a problem with the lab's config itself rather than one app, `nix flake
check` (or CI) names the setting and what to do; `nixlab doctor` covers
everything else (keys, secrets, the machines).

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
