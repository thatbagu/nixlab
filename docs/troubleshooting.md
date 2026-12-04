# Troubleshooting

What goes wrong in practice, and what to run. Each entry is something that happened on a real cluster.

## Your configuration

| Symptom | What to do |
|---|---|
| `nix flake check` or CI fails with a message about `vars.nix` | nixlab checks your settings before anything deploys, and the message names the setting and what to do. `nixlab doctor` checks the rest (keys, secrets, the machines). |
| A warning: `"x" isn't a nixlab setting` | A typo, or a setting that moved: the [Settings Reference](./options/index.md) lists every one. `nixlab doctor` names settings a release renamed or removed, and `nixlab doctor --fix` rewrites the plain renames in `vars.nix` (e.g. `apps.<name>.nixos` to `native`, `nextcloudUser` to `ssoUser`), and says what to do about the rest. Settings of your own go in `extraVarsModules` ([Customizing](./customizing.md#settings-of-your-own-extravarsmodules)). |
| `nixlab doctor` finds problems | `nixlab doctor --fix` makes the fixes it knows itself (the leak guard, missing keys and secrets, generated Secrets, renamed settings), says what it changed, and commits and pushes it. Behind the keys and secrets is `nixlab init`, which repairs a repo's keys and secrets: it creates only what's missing. |
| `apps.<name>`: no such catalog app, or a misspelled app in `overrides` | The error lists the names that exist. Catalog apps are on the [App Catalog](./catalog.md) page; `nixlab render` shows nixlab's apps, one directory each. |
| CI says a secret is missing | A value from elsewhere: run the `nixlab secrets set` it prints, commit and push. A generated one: it's made on your next push to `main`, unless the message says only your key can add it: then `nixlab secrets sync`, commit and push. |

## A node

| Symptom | What to do |
|---|---|
| An encrypted node doesn't come back after a reboot (no SSH on port 22) | Its TPM didn't unlock the disk, typically after a firmware or BIOS update. `nixlab unlock <node>` gives it the passphrase and enrolls the TPM again. See [Encryption at rest](./encryption.md#unlocking-a-node-remotely). |
| `nixlab install` hangs after "kexec", and the machine needs a power cycle | Some Intel mini PCs (N100 and others) hang in kexec. Boot them from a NixOS USB stick instead, or reinstall them with `nixlab reinstall`. See [Difficult Hardware](./hardware-quirks.md#machines-where-kexec-doesnt-work-intel-mini-pcs). |
| A node is off | `nixlab wake <node>`, with `wakeOnLan` set for it. `status`, `upgrade`, `logs`, `remove-node` and `promote` wake it themselves when it doesn't answer. |
| A node needs a clean reinstall | `nixlab reinstall <node>`. It works over SSH, encrypted or not, and Longhorn forgets the node's old disk afterwards. |
| The nightly upgrade failed (the `NixlabUpgradeFailed` alert) | On that node: `journalctl -u nixos-upgrade` (with continuous deploys: `journalctl -u comin`). `nixlab status` shows each node's last deploy. The node keeps running its previous system until the next successful one. |
| A node didn't upgrade (`NixlabUpgradeHeld`, `NixlabUpgradeSkipped`) | `journalctl -u nixos-upgrade` on it says which node it waited for. Held: a node before it failed; fix that one, or `nixlab upgrade --force`. See [Updates](./updates.md#one-node-at-a-time-for-real). |

## Apps

| Symptom | What to do |
|---|---|
| An Argo CD app is OutOfSync or Degraded (`ArgoAppOutOfSync`, `ArgoAppDegraded`) | `kubectl -n argocd get applications` shows which one; its status message in the Argo CD UI says why. Argo CD keeps retrying failed syncs by itself. |
| A Flux app isn't Ready (`FluxNotReady`) | `flux get kustomizations` on the master shows which one and why; `flux reconcile kustomization <app> --with-source` retries at once (Flux retries by itself every 2 minutes). |
| The `longhorn` app is OutOfSync | That's expected after a change to it: Longhorn is manual-sync, so a push can't touch storage unattended. Press **Sync** on it. |
| A native app is down (`NixlabNativeAppDown`) | On its node: `systemctl status podman-<app>` (an image) or its own service (a NixOS module, e.g. `vaultwarden`), and `journalctl -u` the same. A native app is down while its node is; `runtime = "kubernetes"` lets it fail over to another node. |
| Old pods in `Error` or `Completed` next to running ones | They're left over from a node restart. Masters delete them hourly. |
| A volume is Degraded in Longhorn after a node came back | Longhorn rebuilds the missing replica by itself. After a *reinstall*, `reinstall` already made it forget the node's old disk. |

## Backups

| Symptom | What to do |
|---|---|
| `AppBackupOutOfSync` or `BackupNotRecent` | A scheduled backup was missed, often because the target (R2, S3, NFS) wasn't reachable. The next run catches up on its own once it is; `nixlab backup <app>` runs one now. |
| A volume's backup fails with "repository is already locked" | An interrupted restore left its lock behind. Restores made with nixlab ≥ 0.24.2 clean this up automatically. For an older one, set the ReplicationSource's `spec.restic.unlock` to any new value, then run `nixlab backup <app>`. |
| The backup target keeps growing after a rebuild or a removed app | Longhorn keeps backups of deleted volumes for good. On a master: `sudo nixlab longhorn-prune-backups` (asks first; keeps ones newer than 7 days). |
| Lost an app's data | `nixlab restore <app>`. To restore everything as it was at one moment: `nixlab restore --all --as-of <time>`. See [Backups](./backups.md#restoring-one-app). |
| Lost the whole cluster, or rebuilding it on purpose | `nixlab reinstall <master> --new-cluster`: it backs up, reinstalls, lets the workers join and restores every volume. See [Backups](./backups.md#everything-into-a-new-cluster). |

## Secrets

| Symptom | What to do |
|---|---|
| `nixlab install` says `secrets.yaml` has no `disk_encryption_passphrase` | You turned on `encrypt` after your first install. `nixlab doctor --fix` adds what's missing. |
| The age key leaked, or you want a new one | `nixlab rekey`, then commit and push, then `nixlab rekey --finish`. See [Managing secrets](./secrets.md#replacing-the-age-key). |
| The age key is lost | Without it `secrets.yaml` can't be decrypted, and neither can the backups whose passwords are in it. That's why `nixlab start` asks you to keep an offline copy. |
