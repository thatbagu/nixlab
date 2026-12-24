# Day to Day

What running a nixlab [lab](./glossary.md#lab) looks like once it's installed. Every command here runs from your repo on your laptop (in `nix develop`, or `sh nixlab.sh <command>` without Nix). The full list is on [Command line](./cli.md).

## Is everything OK?

```bash
nixlab status             # every machine, the apps, certificates, backups and volumes, on one screen
nixlab status --offline   # every app's address, where it runs, and whether it's backed up (from your repo, no SSH)
nixlab doctor             # checks your repo, keys, secrets and the machines, and says how to fix each problem
```

None of them change anything. `nixlab doctor --fix` makes the fixes doctor knows itself (the leak guard, missing keys and secrets, settings a release renamed), says what it changed, and commits and pushes it. A machine with `wakeOnLan` that's asleep is woken by `status` (and by `upgrade`, `logs`, `remove-node` and `promote`), which say so and wait for it. With [monitoring](./monitoring.md) on, you don't have to ask: alerts come to your phone. With the [status page](./adding-charts.md#a-status-page-for-your-apps) on, `https://status.<domain>` shows every [app](./glossary.md#app).

## Changing something

Almost every change is: edit, commit, push.

```bash
$EDITOR vars.nix                # or a file in apps/
git commit -am "turn on monitoring" && git push
```

The commands that change your repository for you (`new-app`, `add-wg-user`, `add-node`, `replace-node`, `remove-node`, `promote`, `install`, `rekey`, `doctor --fix`) commit what they changed and push it themselves, from any folder of the repository. A file that already had changes of yours is left out of that commit (they say so), for you to review and commit. Add `--no-commit` to review the whole change and commit it yourself.

- **Apps** update within a few minutes of the push.
- **Machines** pick up the change at their nightly upgrade, or within a minute with continuous deploys ([Staying Up to Date](./updates-basics.md)). Not willing to wait? `nixlab upgrade` runs it now, one machine at a time.
- **CI checks the change first.** If it fails, nothing deploys: the Actions tab on GitHub says why.

Turned on something that needs a token or credentials from elsewhere (monitoring alerts, backups to S3)? Run `nixlab secrets sync` before you commit: it asks you only for what it can't generate. Generated passwords and keys need nothing: the [render](./glossary.md#render) workflow makes them when you push.

To check what an app change will deploy before pushing: `nixlab render` (one directory per app in `./result`). To check a machine change boots: `nix run .#vm` starts your master as a VM on your laptop.

## Common tasks

| Task | Command | More |
|---|---|---|
| add a ready-made app | `apps.<name>.enable = true;` in `vars.nix` | [App Catalog](./catalog.md) |
| add your own app | `nixlab new-app <name> <image> <port>` | [Adding Apps](./adding-charts.md) |
| add a VPN user | `nixlab add-wg-user <name>` | [VPN Users](./wireguard.md) |
| add a machine | `nixlab add-node <name> root@<ip>` | [Adding Nodes](./adding-nodes.md) |
| replace a dead machine | `nixlab replace-node <old> <new> root@<ip>` | [Adding Nodes](./adding-nodes.md#replacing-a-node-with-another-machine) |
| take a machine out | `nixlab remove-node <machine>` | [Adding Nodes](./adding-nodes.md#removing-a-node) |
| turn workers into masters | `nixlab promote <worker> <worker>` | [Adding Nodes](./adding-nodes.md#turning-workers-into-masters) |
| fix what doctor finds | `nixlab doctor --fix` | [Troubleshooting](./troubleshooting.md) |
| see a password nixlab generated | `nixlab secrets get <name>` (`nixlab secrets list` shows them all) | [Passwords and Keys](./secrets-basics.md) |
| change a password or token | `nixlab secrets set <name>` | [Passwords and Keys](./secrets-basics.md) |
| back one app up now | `nixlab backup <app>` | [Backups](./backups.md) |
| restore one app | `nixlab restore <app>` | [Backups](./backups.md#restoring-one-app) |
| an app's or a machine's logs | `nixlab logs <app>` (or `nixlab logs <machine>`) | [Command line](./cli.md) |
| wake a machine | `nixlab wake <machine>` | [Power](./power.md) |
| unlock an encrypted machine after a firmware update | `nixlab unlock <machine>` | [Encryption at Rest](./encryption.md) |

## Getting onto a machine

Machines accept only your cluster SSH key (no passwords, no root login):

```bash
ssh -i ~/.ssh/nixlab-cluster <username>@<machine address>
```

On a master, `kubectl` works without sudo, and `sudo nixlab` has the node-side backup and restore commands (from your machine, `nixlab backup`, `nixlab restore` and `nixlab logs` cover the usual cases without SSH). Changes made by hand on a machine are gone at the next boot (every boot starts clean), and changes made by hand in the cluster are put back by Argo CD: change your repo instead.

## Updates

Updates arrive as pull requests in your repo (Renovate), are tested by CI, and the safe ones merge themselves. Your machines follow `main`. The one decision left to you: new major versions, and moving to a new nixlab release. See [Staying Up to Date](./updates-basics.md).

## When something breaks

See [Troubleshooting](./troubleshooting.md): symptoms, and what to run.
