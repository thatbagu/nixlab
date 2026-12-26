# Troubleshooting

What goes wrong in practice, and what to run. Each entry is something that happened on a real cluster.

Stuck? Ask in [Discussions](https://github.com/nixlab-sh/nixlab/discussions) first. The Kubernetes entries below use a few words worth knowing: a **pod** is one running copy of an app, a **Deployment** keeps the right number of pods running, and a **namespace** is the group an app's pieces live in.

## Your configuration

| Symptom | What to do |
|---|---|
| `nix flake check` or CI fails with a message about `vars.nix` | nixlab checks your settings before anything deploys, and the message names the setting and what to do. `nixlab doctor` checks the rest (keys, secrets, the machines). |
| A warning: `"x" isn't a nixlab setting` | A typo, or a setting that moved: the [Settings Reference](./options/index.md) lists every one. `nixlab doctor` names settings a release renamed or removed, and `nixlab doctor --fix` rewrites the plain renames in `vars.nix` (e.g. `apps.<name>.nixos` to `native`, the old Nextcloud user setting to `ssoUser`), and says what to do about the rest. Settings of your own go in `extraVarsModules` ([Customizing](./customizing.md#settings-of-your-own-extravarsmodules)). |
| An error: `ups.drivr isn't a setting: did you mean ups.driver?` | Inside a section (`ups`, `nas`, a node, ...) only its own settings are taken: fix the name it suggests, or remove the setting (the error lists the section's settings). |
| `nixlab doctor` finds problems | `nixlab doctor --fix` makes the fixes it knows itself (the leak guard, missing keys and secrets, generated Secrets, renamed settings), says what it changed, and commits and pushes it. For keys and secrets it creates only what's missing, and leaves the rest alone. |
| `apps.<name>`: no such catalog [app](./glossary.md#app), or a misspelled app in `overrides` | The error lists the names that exist. Catalog apps are on the [App Catalog](./catalog.md) page; `nixlab render` shows nixlab's apps, one directory each. |
| CI says a secret is missing | A value from elsewhere: run the `nixlab secrets set` it prints, commit and push. A generated one: it's made on your next push to `main`, unless the message says only your key can add it: then `nixlab secrets sync`, commit and push. |

## A node

| Symptom | What to do |
|---|---|
| An encrypted [node](./glossary.md#node) doesn't come back after a reboot (no SSH on port 22) | Its TPM didn't unlock the disk, typically after a firmware or BIOS update. `nixlab unlock <node>` gives it the passphrase and enrolls the TPM again. See [Encryption at rest](./encryption.md#unlocking-a-node-remotely). |
| `nixlab install` hangs after "kexec", and the machine needs a power cycle | Some Intel mini PCs (N100 and others) hang in kexec. Boot them from a NixOS USB stick instead, or reinstall them with `nixlab reinstall`. See [Difficult Hardware](./hardware-quirks.md#machines-where-kexec-doesnt-work-intel-mini-pcs). |
| A node is off | `nixlab wake <node>`, with `wakeOnLan` set for it. `status`, `upgrade`, `logs`, `remove-node` and `promote` wake it themselves when it doesn't answer. |
| A node needs a clean reinstall | `nixlab reinstall <node>`. It works over SSH, encrypted or not, and Longhorn forgets the node's old disk afterwards. |
| The nightly upgrade failed (the `NixlabUpgradeFailed` alert) | On that node: `journalctl -u nixos-upgrade` (with continuous deploys: `journalctl -u comin`). `nixlab status` shows each node's last deploy. The node keeps running its previous system until the next successful one. |
| A pod waits for a catalog [image](./glossary.md#image) and its node's switch keeps failing (`NixlabImageSwitchFailing`) | The node switches to `main` to build the image (`autoUpgrade.imageSwitch`), and that switch failed 3 times in a row; the alert names the node and the image. It goes on trying, 5 minutes after a failure, then doubling up to every hour. `journalctl -u nixos-upgrade -u nixlab-image-upgrade` on the node says why; fix `main` (or the node) and the next try picks it up, or `nix run .#upgrade` now. |
| A node didn't upgrade (`NixlabUpgradeHeld`, `NixlabUpgradeSkipped`) | `journalctl -u nixos-upgrade` on it says which node it waited for. Held: a node before it failed; fix that one, or `nixlab upgrade --force`. See [Updates](./updates.md#one-node-at-a-time-for-real). |

## Apps

| Symptom | What to do |
|---|---|
| An Argo CD app is OutOfSync or Degraded (`ArgoAppOutOfSync`, `ArgoAppDegraded`) | `kubectl -n argocd get applications` shows which one; its status message in the Argo CD UI says why. Argo CD retries a failed sync by itself, every minute, for an hour. |
| Argo CD gave up syncing an app (`ArgoAppSyncFailed`) | Its sync failed for an hour of retries, or ran over 2 hours and was stopped; Argo CD doesn't try the same commit again. Why: `kubectl -n argocd get application <app> -o jsonpath='{.status.operationState.message}'`. Fix it and push: a new commit syncs again by itself. Or, once fixed elsewhere, press **Sync** on it (`argocd app sync <app>`). |
| An Argo CD sync runs for over 30 minutes (`ArgoAppSyncRunningTooLong`) | It's retrying something that keeps failing, or waiting for a hook or a resource that never becomes healthy; later commits wait for it. The same command shows what it waits for. Argo CD stops it after 2 hours (then `ArgoAppSyncFailed`); **Terminate** in the UI (`argocd app terminate-op <app>`) stops it now. |
| A Flux app isn't Ready (`FluxNotReady`) | `flux get kustomizations` on the master shows which one and why; `flux reconcile kustomization <app> --with-source` retries at once (Flux retries by itself every 2 minutes). |
| The `longhorn` app is OutOfSync | The master applies a Longhorn change only when it's a safe step (one minor version at a time, every volume healthy): `cat /var/lib/nixlab-longhorn-update/status` on the master says why it waits ([Longhorn upgrades](./services.md#longhorn-upgrades)). With `storage.longhorn.autoUpdate = false`, press **Sync** on it. |
| An app switched between Kubernetes and [native](./glossary.md#native) doesn't start: it waits for its data (`NixlabHandoverWaiting`) | Its takeover found no data here while the data may be elsewhere, and doesn't start the app empty. The reason: `retire-pending`, the other side hasn't [handed it over](./glossary.md#handover) yet (its retire step: the Job `<app>-handover-*` in its namespace, or `systemctl status nixlab-handover-retire-<app>` on its node); `marker-unreadable` or `backups-unreadable`, S3 can't be read (reachable? the keys?); `backups-without-marker`, it has backups but nothing says where its data is (restore them with `nixlab restore`, or start it empty with `apps.<name>.fresh = true`). Natively `journalctl -u nixlab-handover-<app>`, on Kubernetes `kubectl -n <app> logs <pod> -c nixlab-handover`, say more. It starts by itself once the data comes. See [Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native). |
| A handover step keeps failing (`NixlabHandoverStuck`) | Natively `journalctl -u nixlab-handover-<app>` (the takeover: the app doesn't start meanwhile) or `-u nixlab-handover-retire-<app>`; on Kubernetes `kubectl -n <app> logs job/<app>-handover-<hash>`. Usually S3: once it's reachable, the next try (natively within 15 minutes; a failed retire Job is run again after a day, or delete it to run it now) goes on. |
| A native app is down (`NixlabNativeAppDown`) | On its node: `systemctl status podman-<app>` (an image) or its own service (a NixOS module, e.g. `vaultwarden`), and `journalctl -u` the same. A native app is down while its node is; `runtime = "kubernetes"` lets it fail over to another node. |
| Old pods in `Error` or `Completed` next to running ones | They're left over from a node restart. Masters delete them hourly. |
| A volume is Degraded in Longhorn after a node came back | Longhorn rebuilds the missing replica by itself. After a *reinstall*, `reinstall` already made it forget the node's old disk. |

## Backups

| Symptom | What to do |
|---|---|
| `AppBackupOutOfSync` or `BackupNotRecent` | A scheduled backup was missed, often because the target (R2, S3, NFS) wasn't reachable. The next run catches up on its own once it is; `nixlab backup <app>` runs one now. |
| A volume's backup fails with "repository is already locked" | An interrupted restore left its lock behind. Restores made with nixlab ≥ 0.24.2 clean this up automatically. For an older one, set the ReplicationSource's `spec.restic.unlock` to any new value, then run `nixlab backup <app>`. |
| The backup target keeps growing after a rebuild or a removed app | Longhorn keeps backups of deleted volumes for good. On a master: `sudo nixlab longhorn-prune-backups` (asks first; keeps ones newer than 7 days). A removed app's backups are listed by `RemovedAppBackups` and `RemovedAppLonghornBackups`: see [After removing an app](#after-removing-an-app). |
| Lost an app's data | `nixlab restore <app>`. To restore everything as it was at one moment: `nixlab restore --all --as-of <time>`. See [Backups](./backups.md#restoring-one-app). |
| Lost the whole cluster, or rebuilding it on purpose | `nixlab reinstall <master> --new-cluster`: it backs up, reinstalls, lets the workers join and restores every volume. See [Backups](./backups.md#everything-into-a-new-cluster). |

## After removing an app

Turning an app off (or deleting its file) removes what it runs, but not its data: Argo CD and Flux never delete volumes, namespaces or CRDs, and nixlab doesn't either without your say. What happens to each thing it leaves:

| What | What happens |
|---|---|
| Argo CD's app status | Unaffected: what Argo CD keeps (`Prune=false`) also carries `argocd.argoproj.io/compare-options: IgnoreExtraneous`, so a kept volume or namespace doesn't leave its app OutOfSync (and `ArgoAppOutOfSync` firing) for good. Flux needs nothing: it drops a kept object from its inventory and stays Ready. |
| Its namespace | Deleted by the primary master a day after no app has it and nothing runs in it (no pod, no volume): `journalctl -u nixlab-leftovers` says when. Only namespaces nixlab made (labelled `app.kubernetes.io/managed-by=nixlab`), never Kubernetes' own (`default`, `kube-*`) or yours. To keep one: `kubectl annotate namespace <name> nixlab.dev/keep=true`. |
| Its volumes | Kept. A day after its app went, `OrphanedVolume` names each one (namespace, name, size); the master marks it `nixlab.dev/unused-since`. Delete one with `kubectl -n <namespace> delete pvc <name>` (with per-app backups, its last backups stay in its repository: `nixlab backup` it first if the app wrote to it after its last backup), or keep it with `kubectl -n <namespace> annotate pvc <name> nixlab.dev/keep=true`. With per-app backups, `cleanup.volumes.delete = true` has the master do it `cleanup.volumes.afterDays` (14) days after its app went, each only once a final backup of it into its repository succeeded (`OrphanedVolumeFinalBackupFailed` if one doesn't; it's tried again hourly). Without per-app backups a volume is never deleted for you. A volume the app gets back (turned on again) is its own again, its mark gone. Volumes a StatefulSet made from its `volumeClaimTemplates` carry no app, so they're never reported: delete them by hand. |
| Its backups | Kept. Once a removed app's newest backup is `cleanup.backups.afterDays` (30) days old, `RemovedAppBackups` lists its per-app repositories (`<namespace>-<claim>` under `<target>/volsync/`, checked by the nightly backup maintenance) and `RemovedAppLonghornBackups` Longhorn's backups of its deleted volumes. An app whose namespace is still in your [lab](./glossary.md#lab) (in the [render](./glossary.md#render), or in the cluster) never counts as removed. Delete them yourself (`sudo nixlab longhorn-prune-backups` for Longhorn's; for a repository, `rclone purge` it or delete its folder in the bucket), or set `cleanup.backups.delete = true` for the master to (each deletion logged in `journalctl -u nixlab-leftovers` or `-u nixlab-backup-maintenance`). Never under Object Lock (`backups.immutable.days`): they're kept, with a log line. |
| Its DNS name in Pi-hole | Removed within about two hours (`nixlab-dns-records`, hourly, after an hour's grace): ExternalDNS only adds Pi-hole records (Pi-hole keeps no owner records, so it can't tell its own from yours), so the master removes the records of names nixlab's routes had and no longer have. Records left from before nixlab remembered its names go the same way when they point at an address only nixlab serves: the gateway's (`gateway.address`, or `lanGatewayIp`), the edge proxy's, or the VPN proxy's (vpn apps), or are an alias (CNAME) of a nixlab name; a name there that nothing routes only gets a 404 or no certificate, so nothing that works is lost. Each removal is logged with why (`journalctl -u nixlab-dns-records`: "adopted: points at the gateway"). Records pointing anywhere else (your NAS, your router, another machine) are never touched, even in your lab's domains, nor names outside them, nor names nixlab serves without a route (the VPN's endpoint, the Signal and Telegram proxies, the VPN-only names). Never a node's own address either (on one machine the gateway's is the node's, which may serve your SSH too), nor the edge proxy's while it forwards TCP ports (`edge.tcp`): an older record there stays until you remove it in Pi-hole's web UI. Without Kubernetes, Pi-hole's records come from your settings and go with the app at the next deploy. |

## Secrets

| Symptom | What to do |
|---|---|
| `nixlab install` says `secrets.yaml` has no `disk_encryption_passphrase` | You turned on `encrypt` after your first install. Run `nixlab secrets sync` (or `nixlab doctor --fix`): it generates what's missing. |
| The age key leaked, or you want a new one | `nixlab rekey`, then commit and push, then `nixlab rekey --finish`. See [Managing secrets](./secrets.md#replacing-the-age-key). |
| The age key is lost | Without it `secrets.yaml` can't be decrypted, and neither can the backups whose passwords are in it. That's why `nixlab start` asks you to keep an offline copy. |

## Reporting a bug

Run `nixlab doctor --report` and check what it prints before you paste it anywhere: your version (nixlab and the pinned nixpkgs), `vars.nix` with every secret-ish value redacted, `nixlab status`, `nixlab doctor`, and each node's platform and the last ~100 lines of its failing systemd units (or, on Kubernetes, failing and crash-looping pods). It says so, rather than hiding it, when a node doesn't answer over SSH.

It refuses to print the report at all, with which lines (never their content), if anything in it still looks like a secret to the leak guard (the same one `nixlab doctor` and every commit use). `--out <file>` saves it to a file instead of printing it, for when you'd rather read it over than paste it straight into a terminal.
