# Command line

<!-- Generated from the commands themselves (tools/cli.nix): nix build .#checks.x86_64-linux.cli-reference -o result && cp result docs/cli.md -->

Everything is one command, `nixlab`. `nixlab help` lists what's there, and `nixlab <command> --help` shows a command's options. The older forms keep working: `nixlab X` and `nixlab-X` are the same command, and `nix run .#X -- …` runs it too.

## On your workstation

In your homelab repository. `nix develop` (or direnv with `use flake`) puts `nixlab` on your PATH; without that, `nix run . -- <command>` runs it.

| Command | What it does |
|---|---|
| `nixlab start` | Set up your first lab, step by step. Asks only what it can't find out, finds your machine on the network (booted from nixlab's installer), pairs with it using the code on its screen, installs it, and ends with your apps' addresses and the router settings to make. One machine for now; add more with add-node. |
| `nixlab init` | Create your keys and the encrypted secrets.yaml. Safe to run again: after a change to your settings it adds the secrets new settings need, and leaves the rest alone. |
| `nixlab doctor` | Check your repository and the machines. Before or after installing; says how to fix each problem. Changes nothing. |
| `nixlab install <node> <target> [--yes] [--dry-run] [--no-commit]` | Install a node over SSH, erasing its disk. target: how to reach it, e.g. root@192.168.1.20. Other options go to nixos-anywhere. A hardware config it reads off the machine (hosts/&lt;hostname&gt;/) is committed and pushed; --no-commit: not. |
| `nixlab add-node <name> <root@IP> [--master] [--disk /dev/sda] [--address IP] [--yes] [--dry-run] [--no-commit]` | Add a machine: its entry in vars.nix, then the install. It joins the cluster when it boots. The machine: any Linux with SSH. Once installed, its entry and hardware config are committed and pushed; --no-commit: not. |
| `nixlab replace-node <old> <new> <root@IP> [--disk /dev/sda] [--no-wait] [--yes] [--dry-run] [--no-commit]` | Put a new machine in place of a node (e.g. a dead one). Drains the old node, gives the new one its role in vars.nix, installs it, commits and pushes the change (--no-commit: not), then forgets the old node and its Longhorn disk. |
| `nixlab discover [--json]` | Find machines running nixlab's installer on your network. They announce themselves (mDNS) once booted from the installer's USB stick or nixlab netboot. |
| `nixlab pair <address> [--key ~/.ssh/nixlab-cluster] [--json]` | Give a machine running the installer your key, with the code on its screen. Then shows its hardware and the disk it would install on (the largest internal one). |
| `nixlab netboot` | Serve the installer over the network (PXE). Install new machines without a USB stick: they come up as nixlab-installer. Needs sudo; Ctrl-C stops it. |
| `nixlab reinstall <node> [--yes] [--dry-run] [--new-cluster]` | Reinstall a running node from scratch, remotely. --new-cluster: the only master. It backs every app up, reinstalls, lets the workers join the new cluster and restores every app. |
| `nixlab unlock <node> [--dry-run]` | Unlock an encrypted node waiting for its passphrase. Gives its boot stage the passphrase from secrets.yaml, waits for it to boot, and enrolls its TPM again. |
| `nixlab wake <node>... \| --all` | Wake nodes with Wake-on-LAN. Needs nodes.&lt;name&gt;.wakeOnLan in vars.nix. |
| `nixlab upgrade [<node>] [--force] [--dry-run]` | Run the nightly upgrade now. Each node builds main of your repository and switches, one at a time, masters first. Push your changes first. --force: upgrade even when the rollout is held (a node before it failed). |
| `nixlab status` | The whole lab on one screen. Every node, the apps, certificates, backups and Longhorn's volumes, over SSH. Read-only. |
| `nixlab backup <app> \| --all` | Back an app up now. Wherever it runs (per-app backups): on Kubernetes each of its volumes, natively its backup on its node (the app stops while it's copied). Waits until done. |
| `nixlab restore [--as-of <time>] [--db] <app> \| --db <namespace>/<db> \| --storage-class <class> <app\|namespace/claim> \| --all --as-of <time>` | Restore an app from its backups. Its current data is replaced; it's stopped meanwhile and started again. --as-of: the last backup before then (e.g. 2026-12-01T03:00:00Z). --db: back to its database dump (apps that keep one, e.g. Nextcloud, with the app's own repair after it; or a nixlab.database: --db &lt;namespace&gt;/&lt;name&gt;). --storage-class: move an app's volumes to another storage class (after longhorn.enable changed; the VolumeStorageClassChanged alert says which), as they are now. --all --as-of: every app, after a new cluster. Asks first; --yes doesn't. |
| `nixlab logs [-f] [--since <time>] <app\|node> [unit]` | An app's or a node's logs. An app wherever it runs: on Kubernetes, all its containers (from the first master that answers); natively, its service's journal on its node. A node: its errors since boot, or one unit's journal (e.g. nixos-upgrade). -f follows, --since 1h starts there; otherwise the last 200 lines. |
| `nixlab ca [--out <file>]` | Your lab's CA certificate, to trust on your devices. Without Cloudflare the lab's HTTPS certificates come from its own CA: this fetches its public certificate over SSH (never a key) and prints it, or saves it with --out, with its SHA-256 fingerprint. https://ca.&lt;domain&gt; serves the same, with how to trust it. |
| `nixlab new-app <name> <image> <port> [--no-commit]` | Add an app (apps/&lt;name&gt;.nix). Writes apps/&lt;name&gt;.nix with the image pinned by digest, then commits and pushes it (in a terminal it asks first; --no-commit: not): Argo CD deploys it. |
| `nixlab routes [--json]` | List every app's address, where it runs, and its backups. From your repository, offline: host, app, Kubernetes or the node it runs on, its volumes and whether they're backed up. |
| `nixlab add-wg-user <name> [--group <group>] [--ip <address>] [--no-commit] \| --show <name> \| --remove <name> [--no-commit]` | Add a VPN user and print their WireGuard config. Adds them to vars.nix (group: family unless you say; the next free address), stores their keys, commits and pushes, and prints their WireGuard config with a QR code to scan, saving it as ./&lt;name&gt;.conf. --show: the config and QR code again. --remove: takes them out of vars.nix and their keys out of the secrets. |
| `nixlab secrets list \| sync [--yes \| --generated-only] [--no-commit] [--apply] \| set <value> [--generate] [--force] [--no-commit] [--apply] \| get <value>` | Every password and key: the cluster's Secrets (secrets/k8s/) and the nodes' (secrets.yaml). list: every value, where it comes from, set or missing (never a value). sync: create what's missing, asking only for values from elsewhere (--generated-only: only the cluster's generated values, no key needed, as the render workflow does on every push). set/get: one value, in every Secret that carries it, or one of the nodes' (the ones your nodes' config declares). A change to the nodes' secrets is committed and pushed (--no-commit: not); they get it at their next upgrade, or now with --apply. |
| `nixlab rekey [--finish] [--dry-run] [--no-commit]` | Replace the age key that encrypts secrets.yaml. First a new key joins the old one everywhere, secrets.yaml is encrypted for it, and that is committed and pushed (--no-commit: not); then --finish removes the old key. |
| `nixlab render` | Render the Kubernetes manifests into ./result. The same render CI pushes for Argo CD. |
| `nixlab update [list \| apply <id>]` | Update inputs, charts and images. One change at a time, each checked; what the weekly CI job runs. |

## On the nodes

On the masters, over SSH. Most need `sudo`. A node only has the commands for what's on (per-app backups, Longhorn).

| Command | What it does |
|---|---|
| `nixlab backup-now <namespace>/<claim>` | Back one volume up now (per-app backups). |
| `nixlab restore <namespace>/<claim> [--as-of <time> \| --storage-class <class>] [--yes]` | Restore one volume from its backups. Replaces its contents (newer files go); stops its apps meanwhile, pausing Argo CD or Flux, and starts them again; --as-of: the last backup before that time; --storage-class: moves it to that class (backed up now, recreated there, restored), for a volume whose class the render changed. |
| `nixlab restore-all --as-of <time> [--yes]` | Restore every volume as it was at one moment. After a new cluster: its first backups are of empty volumes, so a time is needed. |
| `nixlab restore-db <namespace>/<name> [<dump file>] [--yes]` | Restore a nixlab.database from a dump. The newest dump by default; stops the apps reading its Secret meanwhile. Restore its &lt;name&gt;-dumps volume first for an older one. |
| `nixlab longhorn-reset-node <node> [--yes]` | Forget a reinstalled node's old Longhorn disk. Its degraded volumes then rebuild onto the new disk; nixlab reinstall runs it. |
| `nixlab restore-etcd [<snapshot>] [--yes]` | Restore the control plane from an off-site etcd snapshot. The newest by default; replaces every Kubernetes object (not the volumes' data). k3s stops meanwhile (docs/backups.md). |
| `nixlab longhorn-prune-backups [--older-than <days>] [--yes]` | Delete backups of volumes that no longer exist. Lists them and asks first; keeps ones newer than 7 days (--older-than). |
