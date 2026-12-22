# Getting Started

There are two ways to your first lab:

- **[The guided way](#the-guided-way-nixlab-start)**, `nixlab start`: one command that asks a few questions, writes the installer to a USB stick, finds your machine on the network, installs it, and tells you what to set on your router. For one machine (add more later). Start here.
- **[The manual way](#the-manual-way)**: the same steps one by one, for several machines at once or to see what happens at each step.

Not sure yet whether you want one machine or several, Kubernetes or not, Cloudflare or not? [Choose Your Setup](./choosing.md) takes two minutes.

## Prerequisites

- **A computer to run it from:** Linux or macOS (on Windows, WSL). You don't need Nix: `nixlab.sh` brings its own, without installing anything system-wide or needing root (on macOS, in a small Linux VM). If Nix is installed, it's used.
- **A machine for the lab:** a mini PC, an old laptop, a server; a PC (Intel or AMD) or an ARM machine that boots UEFI, with 4 GB of RAM or more. **Its disk is erased.** Connect it to your network with a cable if you can.
- **A way to start nixlab's installer on the machine:** a USB stick (2 GB or more); or, on Linux, another machine on the same network to boot it over the network; or, if the machine already runs Linux with SSH, no stick at all. `nixlab start` asks which, and nothing is downloaded until you choose.
- **A GitHub account** (free): your machine upgrades itself from your lab's repository there. With [GitHub's `gh` command](https://cli.github.com) logged in, the wizard creates the repository for you.
- **Optional, a domain on Cloudflare** (about $10 a year), for real certificates. Without one, nixlab runs its own certificate authority, which your devices trust once.

<details><summary>How nixlab.sh runs without Nix</summary>

On **Linux** it uses Nix's official static build, with its packages kept in `~/.cache/nixlab` (Linux's user namespaces make them look like a normal Nix install). On **macOS**, Nix needs Linux, so it starts a small Linux VM with Apple's built-in virtualization ([Lima](https://lima-vm.io), also in `~/.cache/nixlab`) and runs there. The first run downloads a VM image (a few minutes); after that, commands start in seconds. Your home folder is shared with the VM and your ssh-agent forwarded, so keys and files land in the usual places. Downloads are pinned and checked against their SHA-256. `sh nixlab.sh doctor` shows what it would use.

**Ubuntu 23.10 and later** block the user namespaces this needs, by default. The script says so and offers two ways out: allow them until the next reboot (`sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`), or install Nix.

</details>

## The guided way: nixlab start

> **New in v0.33.0.** `nixlab start` is tested in CI (the pairing, a scripted run of the whole wizard, and its Mac-side steps on a macOS runner), but not yet on many real machines, and a full run on a real Mac hasn't been done yet. If it stops somewhere, the [manual way](#the-manual-way) gets you there, and an [issue](https://github.com/thatbagu/nixlab/issues) helps fix it.

On your computer, in a terminal:

```sh
curl -fsSLO https://raw.githubusercontent.com/thatbagu/nixlab/main/tools/nixlab.sh
sh nixlab.sh start
```

It walks you through, one step at a time, and asks only what it can't find out. Enter accepts the suggestion in brackets; Ctrl-C stops; running it again skips what is already done.

1. **Your lab's folder:** a new repository, from nixlab's template.
2. **How your machine starts the installer**, a numbered choice. Only the ways that work here are offered, and nothing is downloaded until you choose:
   1. **A USB stick** (the default). It downloads the installer, checked against its checksum, then lists your USB disks and writes the one you confirm, by typing its name. No stick plugged in yet? It waits, and you can give up any time to write it later instead.
   2. **Network boot, from this computer.** Linux only: that's what `nixlab netboot` needs.
   3. **The machine already runs Linux, with SSH.** No installer needed; after this wizard, run `nixlab install <name> root@<address>` yourself.
   4. **Write the stick later.** It keeps the installer and tells you where.
3. **About you and your lab:** your user name and time zone, one machine simple (apps run directly on it) or with Kubernetes, your network and router (found for you), and your domain. With Cloudflare, it checks your token right away.
4. **Keys and secrets:** your keys (back up `~/.config/sops/age/keys.txt` somewhere safe: without it, nobody can decrypt your secrets) and every password your lab needs, generated and encrypted.
5. **Your machine:** with a USB stick, boot it from there (the boot menu key is F12, F11, F8 or Esc on most PCs, F7 on Beelink, F10 on Intel NUCs); with network boot, run `nixlab netboot` and boot it from the network. Either way, it shows a **pairing code** on its screen, and the wizard finds it on your network within a minute and asks for that code. Then it shows the machine's hardware and the disk it will install on: the largest internal one, never the stick. (Already running Linux with SSH: skip to step 7, then run `nixlab install` yourself.)
6. **Confirm:** type the machine's name, and only then is its disk erased.
7. **Your repository:** it offers to create it on GitHub and push.
8. **The install:** 10 to 30 minutes (already running Linux with SSH: run it yourself, with `nixlab install`).
9. **Done:** how to log in, your apps' addresses, and two things to set on your router (its admin page, usually your router's address in a browser): keep the machine's address (a DHCP reservation, with the values filled in), and hand out the machine as your network's DNS server. Without Cloudflare, it also says how to trust your lab's certificates on your devices.

### After the wizard

- **Add apps:** the [App Catalog](./catalog.md) has ready-made ones, on with a line in your settings, then commit and push:

  ```nix
  # vars.nix
  apps = {
    jellyfin.enable = true;
    vaultwarden.enable = true;
  };
  ```

  For anything with a container image: `nixlab new-app uptime-kuma docker.io/louislam/uptime-kuma:1.23.16 3001` (see [Adding Apps](./adding-charts.md)).
- **Add VPN users:** `nixlab add-wg-user alice` ([VPN Users](./wireguard.md)).
- **More machines:** `nixlab add-node` ([Adding Nodes](./adding-nodes.md)).
- **More masters, or fewer machines:** `nixlab promote` turns two workers into masters, and `nixlab remove-node` takes a machine out ([Adding Nodes](./adding-nodes.md)).
- **Day to day:** `nixlab status` shows the whole lab (`nixlab status --offline`: your apps' addresses, from your repo); changes are commit and push. See [Day to Day](./everyday.md).

## The manual way

The same, by hand. Commands are written for Nix (`nix develop` puts `nixlab` on your PATH); without it, `sh nixlab.sh <command>` runs each one.

### Step 1: Create your repo

nixlab is a flake you *use*, not a repo you copy. Your lab gets its own small repo that holds only your configuration:

```sh
mkdir myinfra && cd myinfra && git init
nix flake init -t github:thatbagu/nixlab/v0.38.1
# without Nix: sh nixlab.sh new myinfra
```

```
flake.nix          inputs.nixlab; outputs = nixlab.lib.mkFlake { src = ./.; }
vars.nix           your settings (the next steps fill it in)
hosts/             one hardware-configuration.nix per node
apps/              your own apps (one file each)
secrets.yaml       made for you (Step 2), encrypted
.github/workflows/ CI: render the manifests, build the nodes, updates
```

Push it to GitHub (e.g. `gh repo create myinfra --public --source . --push`). Argo CD syncs from **your** repo (CI renders the Kubernetes manifests into a branch of it), so keep it public, or add repository credentials to Argo CD after bootstrapping. Secrets are never in git in plaintext. Your `flake.nix` uses the newest nixlab release; new ones come as pull requests ([Staying Up to Date](./updates-basics.md)).

### Step 2: Keys and secrets

```sh
nix develop        # or, with direnv: direnv allow
nixlab doctor --fix
```

`doctor` checks your repository, and `--fix` makes what's missing. In a new repository that's the keys and secrets, the same step `nixlab start` runs. It's safe to re-run (it never overwrites anything):

- asks **one machine or several**, and for one machine **simple or Kubernetes**, and sets `profile` and `kubernetes.enable`;
- creates your **age key** (`~/.config/sops/age/keys.txt`, **back it up offline**) and the **cluster SSH key** (`~/.ssh/nixlab-cluster`);
- asks for your node password and **generates and encrypts `secrets.yaml`** for the nodes;
- creates the **cluster's Secrets** in `secrets/k8s/`: passwords are generated, and you're asked only for values from elsewhere. With Cloudflare, that's an API token with `Zone:DNS:Edit` for your zone ([create one](https://dash.cloudflare.com/profile/api-tokens)). Without Cloudflare (`cloudflare.enable = false`, set *before* this step), it asks for the VPN's public endpoint instead: a static IP or a DDNS hostname.

It commits what it made and pushes it. The problems it lists but can't fix (the example domain, no nodes yet) are the next step.

For one machine, it suggests no Kubernetes: lighter, with apps running natively behind Caddy, and Pi-hole, the VPN, monitoring and the status page natively too. You give up single sign-on, `webApp` and Helm charts. See [Without Kubernetes](./without-kubernetes.md); switching later is one setting.

### Step 3: Fill in vars.nix

Replace the remaining placeholders. For one machine, `address` is where every service answers; for a cluster, the four service addresses must be in your network's subnet and outside your router's DHCP range:

```nix
# vars.nix
{
  username = "youruser";
  timezone = "Europe/Berlin"; # timedatectl list-timezones

  nodes = {
    master = {
      hostname = "mymaster"; # hosts/mymaster/
      master = true;
      disk = "/dev/sda"; # check with lsblk on the machine
      address = "192.168.1.10"; # a DHCP reservation on your router
      tags = [
        "homelab"
        "master"
      ];
    };
  };

  domain = "home.example.com"; # or e.g. "home.arpa" without Cloudflare
  cloudflare.enable = true;
  gitRepository = "https://github.com/you/myinfra.git";

  # A cluster's service addresses (not needed with profile = "single"):
  metallbPool = "192.168.1.192/26";
  piholeIp = "192.168.1.250";
  wireguardIp = "192.168.1.194";
  nginxIp = "192.168.1.193";
  upstreamDns = "192.168.1.1"; # your router
}
```

Turned something on that needs a secret, like `encrypt = true` for a node? Run `nixlab doctor --fix` again: it adds what's missing. Every setting: [Configuration Guide](./configuration.md).

### Step 4: Push

```sh
git commit -am "configure nixlab" && git push
```

The **Render k8s manifests** workflow builds the Kubernetes manifests into `renderedBranch` (the first run takes a few minutes; check the Actions tab). Argo CD syncs from that branch, so let it finish before installing the master.

### Step 5: Start the machine

From nixlab's installer: a USB stick with `nixlab-installer-x86_64-linux.iso` (or `aarch64`) from the [latest release](https://github.com/thatbagu/nixlab/releases/latest), or `nixlab netboot` from another Linux machine. It shows a pairing code and its address on its screen; give it your key with:

```sh
nixlab pair 192.168.1.10   # asks for the code, then shows the hardware and the disk it proposes
```

Any Linux with SSH works too (a NixOS or Ubuntu live USB with a root password, or a Linux already on it). Machines that won't boot the installer: [Installing on Difficult Hardware](./hardware-quirks.md).

### Step 6: Install

```sh
nixlab install mymaster root@192.168.1.10
```

After you type the node's name to confirm (its disk is erased), [nixos-anywhere](https://github.com/nix-community/nixos-anywhere) reads its hardware config into `hosts/mymaster/`, partitions the disk, installs the node with your age key, and reboots it into nixlab. From a Mac, the system is built on the node itself. Then it commits `hosts/mymaster/` and pushes it, as `add-node`, `add-wg-user` and `new-app` do with what they change (`--no-commit` leaves that to you).

Nodes accept only the cluster SSH key: `ssh -i ~/.ssh/nixlab-cluster youruser@192.168.1.10`.

### Step 7: Watch it come up

Nothing to run: on its first boot the master installs Argo CD (from the same render CI made), which then deploys everything from `renderedBranch`, itself included:

```sh
nixlab status   # every node, the apps, certificates, backups, volumes
```

Every app should end up `Synced` and `Healthy` within a few minutes; Longhorn syncs by hand on purpose (sync it once from the Argo CD UI at `https://argocd.<domain>`, user `admin`, its first password in the `argocd-initial-admin-secret` Secret). If an app shows a repository error, check `gitRepository` and that the render workflow ran. Without Cloudflare, trust nixlab's certificate authority on your devices once: open `https://ca.<domain>` on each, or `nixlab ca --out nixlab-ca.crt` ([Services: cert-manager](./services.md#cert-manager)).

Then: more nodes ([Adding Nodes](./adding-nodes.md)), VPN users (`nixlab add-wg-user alice`), and apps ([after the wizard](#after-the-wizard) lists them).

## What's next

- **[Day to Day](./everyday.md):** checking on the lab, deploying changes, the common tasks.
- **Turn things on:** [monitoring](./monitoring.md), [backups](./backups.md), the [status page](./adding-charts.md#a-status-page-for-your-apps). [Choose Your Setup](./choosing.md#what-else-you-might-want) lists them all.
- **How it all fits together:** [How It Works](./how-it-works.md).
