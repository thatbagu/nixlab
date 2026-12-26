# Getting Started

This page gets you from nothing to a running [lab](./glossary.md#lab): one command that walks you through it, or the same steps by hand.

- **[Try it](#try-it)**, `sh nixlab.sh try`: a whole lab, on your own machine, a couple of minutes, nothing installed for real. No hardware, no GitHub, no disk wipe. Not sure yet? Start here.
- **[The guided way](#the-guided-way-nixlab-start)**, `nixlab start`: one command that asks a few questions and installs your first machine. For a real lab, start here.
- **[The manual way](#the-manual-way)**: the same steps, one at a time, for several machines at once or to see what happens at each step.

Not sure yet whether you want one machine or several, Kubernetes or not, Cloudflare or not? [Choose Your Setup](./choosing.md) takes two minutes.

## Try it

```
curl -fsSLO https://raw.githubusercontent.com/nixlab-sh/nixlab/main/tools/nixlab.sh
sh nixlab.sh try
```

Boots nixlab's own demo lab as a VM on your machine (preset `vars.nix`: profile `single`, Kubernetes on, a couple of catalog apps already running, its own throwaway age key and secrets), with GitOps reading a local git repository your machine serves to it and per-app backups to a local S3 -- no GitHub account, no real cloud, nothing on your network, and your disk is never touched. Prints the apps' addresses, then walks you through a short tour: **chapter 1, one line adds an app** (edit `vars.nix`, a real push, HTTPS a minute later); **chapter 2, nothing drifts** (delete something on the cluster and on the machine itself, by hand -- Argo CD's self-heal and a reboot put both back, data kept); **chapter 3, the runtime switch, with data** (move an app between Kubernetes and native, its data carried along); **chapter 4, restore from a backup** (write something, back it up, lose it, bring it back); and **chapter 5, typed config catches a typo** (a misspelled app name never reaches the machine -- the same check CI runs catches it first, and names the fix). Every command it runs is the same one you'd run on a real lab.

**Needs KVM** (Linux: `ls -l /dev/kvm`; turn on virtualization in the BIOS if it's missing) **for a VM fast enough to try.** On macOS it runs inside `nixlab.sh`'s own Lima VM, which itself needs [nested virtualization](https://lima-vm.io) -- macOS 15 or newer, on an Apple M3 chip or newer; it says which you have.

**No KVM? Download the demo image.** The same demo lab and tour, self-contained, as a VM image on the [latest release](https://github.com/thatbagu/nixlab/releases/latest) -- `nixlab-demo-x86_64-linux.qcow2.zst` or `.ova.zst` (decompress first: `zstd -d nixlab-demo-x86_64-linux.qcow2.zst`). Give it 4 GB of RAM and 4 CPUs, boot it, and the console walks you through the tour itself (autologin; it prints the address to open from your own browser). No network share with your machine to set up first, unlike `nix run .#vm`.

- **Proxmox:** *Create VM* -> *Import an existing disk image* (upload the `.qcow2`, OVMF/UEFI BIOS), or attach it as an unused disk to a new UEFI VM and remove the empty one.
- **virt-manager:** *New VM* -> *Import existing disk image*, point it at the `.qcow2`, UEFI firmware, bridged (or NAT) networking.
- **VirtualBox:** *File* -> *Import Appliance*, point it at the `.ova`.
- **UTM (Apple silicon, QEMU-backed):** *Create a New Virtual Machine* -> *Virtualize* -> *Linux*, pick the `.qcow2` as an existing drive instead of letting UTM make one.

Checksums and a [build provenance attestation](https://docs.github.com/en/actions/concepts/security/artifact-attestations) are on the release page, verified the same way as `nixlab.sh` (below).

**Just one mini PC?** Set `profile = "single"` and, for the simplest setup, `kubernetes.enable = false`: your apps run directly on the machine, with fewer moving parts. Turning Kubernetes on later is one setting (`kubernetes.enable = true`). Growing from one machine to a cluster later means reinstalling, with your apps' data restored from [backups](./backups.md).

**Already running a homelab somewhere else?** Read [Moving to nixlab](./moving-to-nixlab.md) first: how to try it safely and bring your apps and data over. Coming from your own NixOS flake, see [Coming From Your Own Flake](./coming-from-nixos.md).

**Want to try it before touching real hardware?** Boot nixlab's installer in any VM that supports UEFI (VirtualBox, Proxmox, virt-manager), or, once your lab's repo exists, run `nix run .#vm` to boot your first machine as a VM on your own computer: the same way you'd try a `docker compose` stack before deploying it. Nothing on real hardware changes until you point the installer at it. More in [Before you install](#before-you-install) below.

## Prerequisites

- **A computer to run it from:** Linux or macOS (on Windows, WSL). You don't need Nix: `nixlab.sh` brings its own. It installs nothing system-wide and needs no root on your computer (on macOS, it runs in a small Linux VM instead). Installing a machine does need root on that machine: the installer runs as root there. If Nix is already installed, it's used.
- **A machine for the lab:** a mini PC, an old laptop, or a server. A PC (Intel or AMD) or an ARM machine, either way booting UEFI, with 4 GB of RAM or more. **Its disk is erased** (see [Before you install](#before-you-install) below). Connect it to your network with a cable if you can.
- **A way to start nixlab's installer on the machine:** a USB stick (2 GB or more); or, on Linux, another machine on the same network to boot it over the network; or, if the machine already runs Linux with SSH, no stick at all. `nixlab start` asks which, before downloading anything.
- **Some comfort with a terminal and git.** You'll type commands and save changes with git (a tool that keeps the history of your lab's configuration). If that's new to you, ask a friend who knows them to help with the first setup.
- **A GitHub account** (free): your machine upgrades itself from your lab's repository there. With [GitHub's `gh` command](https://cli.github.com) signed in, the wizard creates the repository for you.
- **Nothing for DNS:** your lab runs its own DNS server (Pi-hole by default, or Blocky, AdGuard Home or Technitium: one setting, see [DNS provider](./choices.md#dns-provider-pi-hole-blocky-adguard-home-or-technitium-dns-server)). It isn't an app you turn on; it's part of the core.
- **Optional, a domain on Cloudflare** (about $10 a year), for real certificates. Without one, nixlab runs its own certificate authority, which your devices trust once.

<details><summary>How nixlab.sh runs without Nix</summary>

On **Linux** it uses Nix's official static build, keeping its packages in `~/.cache/nixlab` (Linux's user namespaces make them look like a normal Nix install). On **macOS**, Nix needs Linux, so it starts a small Linux VM instead, with Apple's built-in virtualization ([Lima](https://lima-vm.io), also in `~/.cache/nixlab`), and runs there. The first run downloads a VM image, which takes a few minutes; after that, commands start in seconds. Your home folder is shared with the VM, and your ssh-agent is forwarded, so keys and files land in the usual places. Every download is pinned and checked against its SHA-256. `sh nixlab.sh doctor` shows what it would use.

**Ubuntu 23.10 and later** block the user namespaces this needs, by default. The script says so and offers two ways out: allow them until the next reboot (`sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`), or install Nix.

</details>

## Before you install

nixlab becomes the machine's operating system. It wipes the whole disk when it installs, so plan for that first:

1. **Back up anything on that machine you want to keep.** Its old system and files are gone after the install. Only the disk you name as the machine's `disk` is erased: other disks, such as a USB disk with your movies, are left alone. Unplug them during the install anyway, to be safe, and see [Bringing Your Data](./importing-data.md#media-on-a-separate-disk) for using them afterwards.
2. **Try it in a virtual machine first, if you're unsure.** Boot nixlab's installer in any VM with 4 GB of RAM that boots UEFI. Turn UEFI on in the VM's settings if it isn't the default: *Enable EFI* in VirtualBox, the *OVMF (UEFI)* BIOS in Proxmox, *UEFI* firmware in virt-manager. Or, once your lab's repo exists, run `nix run .#vm` to boot your first machine as a VM on your computer.
3. **Know what survives a reboot.** Every boot rebuilds the system from your repo. What's kept is in `/persist`: each app's data, your secrets and keys, and the logs. You don't mark app data by hand: turning on `apps.jellyfin.enable = true;` keeps Jellyfin's data, because its [catalog entry](./glossary.md#catalog-entry) declares it. An app of your own keeps a folder by listing it, such as `storage = { "/data" = "1Gi"; };` (see [Apps in Depth](./app-modules.md)). Anything else written outside `/persist` is gone at the next boot.
4. **Know how to leave.** Everything that describes your lab stays in your own git repository. Your data is in each app's folder under `/persist` (or its Kubernetes volume), and in [backups](./backups.md): restic repositories that any restic install can restore, without nixlab. To move to another system, restore those or copy the folders across. Coming from Docker or another setup, see [Bringing Your Data](./importing-data.md) for moving an app's existing data in.

## The guided way: nixlab start

On your computer, in a terminal:

```sh
curl -fsSLO https://github.com/nixlab-sh/nixlab/releases/latest/download/nixlab.sh
sh nixlab.sh start
```

It walks you through, one step at a time, asking only what it can't find out by itself. Enter accepts the suggestion in brackets; Ctrl-C stops; running it again skips what's already done.

<details><summary>Verifying downloads</summary>

Every release's `nixlab.sh` has a checksum, and a [build provenance attestation](https://docs.github.com/en/actions/concepts/security/artifact-attestations) proving GitHub's release workflow built it from this repository, not somewhere else:

```sh
curl -fsSLO https://github.com/nixlab-sh/nixlab/releases/latest/download/nixlab.sh.sha256
sha256sum -c nixlab.sh.sha256
gh attestation verify nixlab.sh -R nixlab-sh/nixlab
```

The installer images (`nixlab-installer-<system>.iso`) and the downloadable demo image (`nixlab-demo-x86_64-linux.qcow2.zst`, `.ova.zst`), both on the release's page, carry the same checksum and attestation, checked the same way (verify the `.zst` you downloaded, before decompressing it).

</details>

> **Note.** `nixlab start` is tested in CI (the pairing, a scripted run of the whole wizard, and its Mac-side steps on a macOS runner), but not yet on many real machines. If it stops somewhere, the [manual way](#the-manual-way) gets you there, and an [issue](https://github.com/nixlab-sh/nixlab/issues) helps fix it for the next person.

### Before the wizard asks anything

- **A folder for your lab**, the first time only: type a name, such as `mylab`. It creates a new repository there, from nixlab's template.
- **How your machine will start nixlab's installer.** Only the choices that work on your computer are offered, and nothing downloads until you pick one:
  1. **A USB stick** (the default): it downloads the installer, checked against its checksum.
  2. **Network boot, from this computer.** Linux only: it's what `nixlab netboot` needs.
  3. **The machine already runs Linux, with SSH.** No installer needed; you run `nixlab install <name> root@<address>` yourself, later.
  4. **Write the stick later.** It keeps the installer downloaded and tells you where.

  With a USB stick and none plugged in yet, it waits up to two minutes for one, then offers to write it later instead. What to do if it fails: nothing is lost either way, since the installer stays cached; plug in a stick and rerun `sh nixlab.sh start` whenever you're ready.

### The wizard, one step at a time

It numbers its own steps on screen as it goes; this list matches what you'll see.

1. **You:** your user name and time zone, guessed from this machine.
2. **Your lab:** simple (apps run directly on the machine) or [Kubernetes](./choosing.md#2-with-kubernetes-or-without). This sets up one machine; add more later with `nixlab add-node`.
3. **Your network:** found automatically (your subnet and router). Confirm it, or type your own if it's wrong.
4. **Your domain:** a domain on Cloudflare, for real certificates, or none, for nixlab's own certificate authority. With Cloudflare, paste an API token with `Zone:DNS:Edit` for that domain ([create one](https://dash.cloudflare.com/profile/api-tokens)): it's checked right away, and it asks again if Cloudflare rejects it.
5. **Where your lab's repo lives:** a GitHub owner and name, guessed from `gh` if you're signed in.
6. **Keys and secrets:** generated and encrypted for you, nothing to type, unless you gave a Cloudflare token, which it stores, encrypted.
7. **Your machine:** boot it the way you chose. It shows a **pairing code** on its screen, and the wizard finds it on your network within a minute; pick it from the list, or type its address if it doesn't show up. Then it shows the machine's hardware and the disk it proposes to install on, the largest internal one, never the stick, and asks for a name; type the name again to confirm, and only then is its disk erased. What to do if it fails: typing anything other than the name stops here, with nothing changed on the machine; rerun `sh nixlab.sh start` when you're ready. Already running Linux with SSH: it only asks for a name here; install it yourself afterwards, with `nixlab install <name> root@<address>`.
8. **Saving your lab:** it commits what you answered and, if you're signed in with `gh`, offers to create the repository on GitHub and push. Already running Linux with SSH: it tells you to run `nixlab install` yourself from here, and stops.
9. **Installing** (10 to 30 minutes): [nixos-anywhere](https://github.com/nix-community/nixos-anywhere) partitions the disk and installs nixlab on it.
10. **Your lab is up:** how to log in, your apps' addresses, and two things to set on your router (its admin page, usually your router's address in a browser): keep the machine's address with a DHCP reservation, and hand out the machine as your network's DNS server. Without Cloudflare, it also says how to trust your lab's certificate authority on your devices.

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
- **More [masters](./glossary.md#node), or fewer machines:** `nixlab promote` turns two workers into masters, and `nixlab remove-node` takes a machine out ([Adding Nodes](./adding-nodes.md)).
- **Day to day:** `nixlab status` shows the whole lab (`nixlab status --offline`: your apps' addresses, from your repo); changes are commit and push. See [Day to Day](./everyday.md).

## The manual way

The same, by hand. Commands are written for Nix (`nix develop` puts `nixlab` on your PATH); without it, `sh nixlab.sh <command>` runs each one.

### Step 1: Create your repo

nixlab is a [flake](./glossary.md#flake) you *use*, not a repo you copy. Your lab gets its own small repo that holds only your configuration:

```sh
mkdir myinfra && cd myinfra && git init
nix flake init -t github:nixlab-sh/nixlab/v0.40.0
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

Push it to GitHub (e.g. `gh repo create myinfra --public --source . --push`). Keep it public, or add repository credentials to [Argo CD](./glossary.md#argo-cd) after bootstrapping: it syncs from **your** repo, and CI's [render](./glossary.md#render) workflow builds the Kubernetes manifests into a branch of it. Secrets are never in git in plaintext. Your `flake.nix` uses the newest nixlab release; new ones come as pull requests ([Staying Up to Date](./updates-basics.md)).

### Step 2: Keys and secrets

```sh
nix develop        # or, with direnv: direnv allow
nixlab doctor --fix
```

`doctor` checks your repository, and `--fix` makes what's missing. In a new repository that's the keys and secrets, the same step `nixlab start` runs. It's safe to re-run; it never overwrites anything:

- asks **one machine or several**, and for one machine **simple or Kubernetes**, and sets `profile` and `kubernetes.enable`;
- creates your **[age key](./glossary.md#age-key)** (`~/.config/sops/age/keys.txt`, **back it up offline**) and the **cluster SSH key** (`~/.ssh/nixlab-cluster`);
- asks for your node password and **generates and encrypts `secrets.yaml`** for the nodes;
- creates the **cluster's Secrets** in `secrets/k8s/`: passwords are generated, and you're asked only for values from elsewhere. With Cloudflare, that's an API token with `Zone:DNS:Edit` for your zone ([create one](https://dash.cloudflare.com/profile/api-tokens)). Without Cloudflare (`cloudflare.enable = false`, set *before* this step), it asks for the VPN's public endpoint instead: a static IP or a DDNS hostname.

It commits what it made and pushes it. The problems it lists but can't fix, like the example domain or having no nodes yet, are the next step.

For one machine, it suggests no Kubernetes: lighter, with apps running natively behind Caddy, and Pi-hole, the VPN, monitoring and the status page natively too. You give up single sign-on, `webApp` and Helm charts. See [Without Kubernetes](./without-kubernetes.md); switching later is one setting.

### Step 3: Fill in vars.nix

Replace the remaining placeholders in [`vars.nix`](./glossary.md#varsnix). For one machine, `address` is where every service answers; for a cluster, the four service addresses must be in your network's subnet and outside your router's DHCP range:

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
  dns.address = "192.168.1.250";
  vpn.address = "192.168.1.194";
  gateway.address = "192.168.1.193";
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

From nixlab's installer: a USB stick with `nixlab-installer-x86_64-linux.iso` (or `aarch64`) from the [latest release](https://github.com/nixlab-sh/nixlab/releases/latest), or `nixlab netboot` from another Linux machine. It shows a pairing code and its address on its screen; give it your key with:

```sh
nixlab pair 192.168.1.10   # asks for the code, then shows the hardware and the disk it proposes
```

Any Linux with SSH works too (a NixOS or Ubuntu live USB with a root password, or a Linux already on it). Machines that won't boot the installer: [Installing on Difficult Hardware](./hardware-quirks.md).

### Step 6: Install

```sh
nixlab install mymaster root@192.168.1.10
```

After you type the node's name to confirm (its disk is erased), [nixos-anywhere](https://github.com/nix-community/nixos-anywhere) reads its hardware config into `hosts/mymaster/`, partitions the disk, installs the node with your age key, and reboots it into nixlab. From a Mac, the system is built on the node itself. Then it commits `hosts/mymaster/` and pushes it, as `add-node`, `add-wg-user` and `new-app` do with what they change (`--no-commit` leaves that to you).

[Nodes](./glossary.md#node) accept only the cluster SSH key: `ssh -i ~/.ssh/nixlab-cluster youruser@192.168.1.10`.

### Step 7: Watch it come up

Nothing to run: on its first boot the master installs Argo CD (from the same render CI made), which then deploys everything from `renderedBranch`, itself included:

```sh
nixlab status   # every node, the apps, certificates, backups, volumes
```

Every app should end up `Synced` and `Healthy` within a few minutes; [Longhorn](./glossary.md#longhorn) syncs by hand on purpose (sync it once from the Argo CD UI at `https://argocd.<domain>`, user `admin`, its first password in the `argocd-initial-admin-secret` Secret). If an app shows a repository error, check `gitRepository` and that the render workflow ran. Without Cloudflare, trust nixlab's certificate authority on your devices once: open `https://ca.<domain>` on each, or `nixlab ca --out nixlab-ca.crt` ([Services: cert-manager](./services.md#cert-manager)).

Then: more nodes ([Adding Nodes](./adding-nodes.md)), VPN users (`nixlab add-wg-user alice`), and apps ([after the wizard](#after-the-wizard) lists them).

## What's next

- **[Day to Day](./everyday.md):** checking on the lab, deploying changes, the common tasks.
- **Turn things on:** [monitoring](./monitoring.md), [backups](./backups.md), the [status page](./adding-charts.md#a-status-page-for-your-apps). [Choose Your Setup](./choosing.md#what-else-you-might-want) lists them all.
- **How it all fits together:** [How It Works](./how-it-works.md).
