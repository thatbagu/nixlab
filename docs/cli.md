# Command line

<!-- Generated from the commands themselves (tools/cli.nix): nix build .#checks.x86_64-linux.cli-reference -o result && cp result docs/cli.md -->

Everything is one command, `nixlab`. `nixlab help` lists what's there, and `nixlab <command> --help` shows a command's options. The older forms keep working: `nixlab X` and `nixlab-X` are the same command, and `nix run .#X -- …` runs it too.

## On your workstation

In your homelab repository. `nix develop` (or direnv with `use flake`) puts `nixlab` on your PATH; without that, `nix run . -- <command>` runs it.

| Command | What it does |
|---|---|
| `nixlab start` | Set up your first lab, step by step. Asks only what it can't find out, finds your machine on the network (booted from nixlab's installer), pairs with it using the code on its screen, installs it, and ends with your apps' addresses and the router settings to make. One machine for now; add more with add-node. |
| `nixlab doctor [--fix] [--no-commit]` | Check your repository and the machines. Before or after installing; says how to fix each problem, and changes nothing. --fix: makes the fixes it knows itself (the leak guard, missing keys and secrets, generated Secrets, settings a release renamed), says what it changed, and commits and pushes it (--no-commit: not). |
| `nixlab install <node> <target> [--yes] [--dry-run] [--no-commit]` | Install a node over SSH, erasing its disk. target: how to reach it, e.g. root@192.168.1.20. Other options go to nixos-anywhere. A hardware config it reads off the machine (hosts/&lt;hostname&gt;/) is committed and pushed; --no-commit: not. |
| `nixlab add-node <name> <root@IP> [--master] [--disk /dev/sda] [--address IP] [--yes] [--dry-run] [--no-commit]` | Add a machine: its entry in vars.nix, then the install. It joins the cluster when it boots. The machine: any Linux with SSH. Once installed, its entry and hardware config are committed and pushed; --no-commit: not. |
| `nixlab replace-node <old> <new> <root@IP> [--disk /dev/sda] [--no-wait] [--yes] [--dry-run] [--no-commit]` | Put a new machine in place of a node (e.g. a dead one). Drains the old node, gives the new one its role in vars.nix, installs it, commits and pushes the change (--no-commit: not), then forgets the old node and its Longhorn disk. |
| `nixlab remove-node <node>... [--poweroff] [--yes] [--dry-run] [--no-commit]` | Take a machine out of the lab. Cordons and drains it (with Longhorn, its replicas move to the other nodes first and the volumes are healthy before it goes), deletes it from the cluster (masters one at a time, each checked out of etcd, etcdctl member remove if need be, the API healthy before the next), removes its entry from vars.nix and hosts/&lt;hostname&gt;/, and commits and pushes that (--no-commit: not). Refuses the last master, and an even number of masters left at the end. Asks you to type its name; --yes doesn't. --poweroff: powers it off over SSH. |
| `nixlab promote <worker>... [--yes] [--dry-run]` | Turn workers into masters. Sets master = true in vars.nix (and clusterInit on the master the cluster grew from), commits and pushes it, upgrades the masters, then each worker in turn: drained, deleted from the cluster, upgraded (nixlab upgrade) and waited for until it's a Ready control-plane node, its Longhorn volumes healthy again. Masters come in odd numbers: from one master, promote two workers at once. |
| `nixlab discover [--json]` | Find machines running nixlab's installer on your network. They announce themselves (mDNS) once booted from the installer's USB stick or nixlab netboot. |
| `nixlab pair <address> [--key ~/.ssh/nixlab-cluster] [--json]` | Give a machine running the installer your key, with the code on its screen. Then shows its hardware and the disk it would install on (the largest internal one). |
| `nixlab netboot` | Serve the installer over the network (PXE). Install new machines without a USB stick: they come up as nixlab-installer. Needs sudo; Ctrl-C stops it. |
| `nixlab reinstall <node> [--yes] [--dry-run] [--new-cluster]` | Reinstall a running node from scratch, remotely. --new-cluster: the only master. It backs every app up, reinstalls, lets the workers join the new cluster and restores every app. |
| `nixlab unlock <node> [--dry-run]` | Unlock an encrypted node waiting for its passphrase. Gives its boot stage the passphrase from secrets.yaml, waits for it to boot, and enrolls its TPM again. |
| `nixlab wake <node>... \| --all` | Wake nodes with Wake-on-LAN. Needs nodes.&lt;name&gt;.wakeOnLan in vars.nix. status, upgrade, logs, remove-node and promote wake such a node themselves when it doesn't answer. |
| `nixlab upgrade [<node>] [--force] [--dry-run]` | Run the nightly upgrade now. Each node builds main of your repository and switches, one at a time, masters first. Push your changes first. --force: upgrade even when the rollout is held (a node before it failed). |
| `nixlab status [--offline [--json]]` | The whole lab on one screen. Every node, the apps, certificates, backups and Longhorn's volumes, over SSH (a node with wakeOnLan that sleeps is woken first). Read-only. --offline (or --routes): from your repository, without SSH, every app's address, who reaches it, where it runs, its volumes and whether they're backed up, and each app namespace's isolation; --json for scripts. |
| `nixlab exec [--dry-run] <app> [command...]` | A shell in an app, or one command in it. Wherever it runs: on Kubernetes (its main container, from the first master that answers), in its Podman container on its node, or inside a NixOS module's running service (its user, mounts and environment). A command runs without a terminal unless yours is one, and exits with its status: it pipes. --dry-run: print what it would run. |
| `nixlab backup <app> \| --all` | Back an app up now. Wherever it runs (per-app backups): on Kubernetes each of its volumes, natively its backup on its node (the app stops while it's copied). Waits until done. |
| `nixlab restore [--as-of <time>] [--db] <app> \| --db <namespace>/<db> \| --all --as-of <time>` | Restore an app from its backups. Its current data is replaced; it's stopped meanwhile and started again. --as-of: the last backup before then (e.g. 2026-12-01T03:00:00Z). --db: back to its database dump (apps that keep one, e.g. Nextcloud, with the app's own repair after it; or a nixlab.database: --db &lt;namespace&gt;/&lt;name&gt;). --all --as-of: every app, after a new cluster. Asks first; --yes doesn't. |
| `nixlab logs [-f] [--since <time>] <app\|node> [unit]` | An app's or a node's logs. An app wherever it runs: on Kubernetes, all its containers (from the first master that answers); natively, its service's journal on its node. A node: its errors since boot, or one unit's journal (e.g. nixos-upgrade). -f follows, --since 1h starts there; otherwise the last 200 lines. |
| `nixlab new-app <name> <image> <port> [--no-commit]` | Add an app (apps/&lt;name&gt;.nix). Writes apps/&lt;name&gt;.nix with the image pinned by digest, then commits and pushes it (in a terminal it asks first; --no-commit: not): Argo CD deploys it. |
| `nixlab add-wg-user <name> [--group <group>] [--ip <address>] [--no-commit] \| --show <name> \| --remove <name> [--no-commit]` | Add a VPN user and print their WireGuard config. Adds them to vars.nix (group: family unless you say; the next free address), stores their keys, commits and pushes, and prints their WireGuard config with a QR code to scan, saving it as ./&lt;name&gt;.conf. --show: the config and QR code again. --remove: takes them out of vars.nix and their keys out of the secrets. |
| `nixlab secrets list \| sync [--yes \| --generated-only] \| set <value> [--generate] [--force] \| get <value>` | The cluster's Kubernetes Secrets (secrets/k8s/). list: every value and where it comes from. sync: create what's missing, asking only for values from elsewhere (--generated-only: only generated values, no key needed, as the render workflow does on every push). set/get: one value, in every Secret that carries it. |
| `nixlab rekey [--finish] [--dry-run] [--no-commit]` | Replace the age key that encrypts secrets.yaml. First a new key joins the old one everywhere, secrets.yaml is encrypted for it, and that is committed and pushed (--no-commit: not); then --finish removes the old key. |
| `nixlab render` | Render the Kubernetes manifests into ./result. The same render CI pushes for Argo CD. |
| `nixlab update [list \| apply <id>]` | Update inputs, charts and images. One change at a time, each checked; what the weekly CI job runs. |

## On the nodes

On the masters, over SSH. Most need `sudo`. A node only has the commands for what's on (per-app backups, Longhorn).

| Command | What it does |
|---|---|
| `nixlab backup-now <namespace>/<claim>` | Back one volume up now (per-app backups). |
| `nixlab restore <namespace>/<claim> [--as-of <time>] [--yes]` | Restore one volume from its backups. Replaces its contents (newer files go); stops its apps meanwhile, pausing Argo CD or Flux, and starts them again; --as-of: the last backup before that time. |
| `nixlab restore-all --as-of <time> [--yes]` | Restore every volume as it was at one moment. After a new cluster: its first backups are of empty volumes, so a time is needed. |
| `nixlab restore-db <namespace>/<name> [<dump file>] [--yes]` | Restore a nixlab.database from a dump. The newest dump by default; stops the apps reading its Secret meanwhile. Restore its &lt;name&gt;-dumps volume first for an older one. |
| `nixlab longhorn-reset-node <node> [--yes]` | Forget a reinstalled node's old Longhorn disk. Its degraded volumes then rebuild onto the new disk; nixlab reinstall runs it. |
| `nixlab restore-etcd [<snapshot>] [--yes]` | Restore the control plane from an off-site etcd snapshot. The newest by default; replaces every Kubernetes object (not the volumes' data). k3s stops meanwhile (docs/backups.md). |
| `nixlab longhorn-prune-backups [--older-than <days>] [--yes]` | Delete backups of volumes that no longer exist. Lists them and asks first; keeps ones newer than 7 days (--older-than). |
