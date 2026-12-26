<p align="center">
  <img src="docs/images/logo.svg#gh-dark-mode-only" alt="nixlab" width="320" />
  <img src="docs/images/logo-light.svg#gh-light-mode-only" alt="nixlab" width="320" />
</p>

<p align="center">
  <a href="https://github.com/nixlab-sh/nixlab/blob/main/LICENSE"><img src="https://img.shields.io/github/license/nixlab-sh/nixlab?style=flat" alt="License Badge" /></a>
  <a href="https://github.com/nixlab-sh/nixlab/releases"><img src="https://img.shields.io/github/v/tag/nixlab-sh/nixlab?style=flat&label=release&color=5277c3" alt="Latest Release Badge" /></a>
  <a href="https://github.com/nixlab-sh/nixlab/actions/workflows/ci.yml"><img src="https://img.shields.io/github/check-runs/nixlab-sh/nixlab/main?style=flat" alt="Checks Passing Badge" /></a>
</p>

<p align="center">Your homelab in one file: built, tested and rebuilt the same way every time.</p>

<p align="center">
  <a href="https://nixlab.sh/docs/getting-started.html">Getting Started</a> •
  <a href="https://nixlab.sh/apps.html">App Catalog</a> •
  <a href="https://nixlab.sh/docs/">Documentation</a> •
  <a href="#why-nixlab">Why nixlab</a> •
  <a href="#quick-start">Quick Start</a>
</p>

nixlab is a self-hosting platform built on NixOS and k3s. Describe your machines and apps in one file, and it gives you a cluster, or a single machine, with HTTPS for every app, DNS, a VPN, storage, backups, monitoring and a NAS. Your repo holds only that configuration. nixlab is a dependency you upgrade by changing its version. It runs a homelab, a small office or a single Raspberry Pi the same way.

## How It Works

Describe your machines and services in `vars.nix`:

```nix
{
  domain = "home.example.com";

  nodes = {
    mymaster = {
      hostname = "mymaster";
      master = true;
      disk = "/dev/nvme0n1";
      tags = [
        "homelab"
        "master"
      ];
    };
    myworker = {
      hostname = "myworker";
      master = false;
      disk = "/dev/sda";
      tags = [
        "homelab"
        "worker"
      ];
    };
  };

  backups.enable = true;
  monitoring.enable = true;
}
```

Install each node over SSH, from any machine:

```sh
nixlab install mymaster root@192.168.1.20
```

Turn on apps from the catalog, or add your own, one file each in `apps/`:

```nix
# vars.nix
apps = {
  jellyfin.enable = true;
  vaultwarden.enable = true;
};
```

```nix
# apps/uptime-kuma.nix
{ nixlab, ... }:

nixlab.webApp {
  name = "uptime-kuma";
  image = "docker.io/louislam/uptime-kuma:1.23.16";
  port = 3001;
  host = "status.${nixlab.vars.domain}";
  storage."/app/data" = "2Gi";
}
```

Push to GitHub. CI checks everything and renders the Kubernetes manifests with [nixidy](https://nixidy.dev), [Argo CD](https://argo-cd.readthedocs.io/) deploys them, and every app is at `https://<app>.home.example.com` with a certificate, a DNS name and backups. On one small machine you can skip Kubernetes altogether. The same apps then run directly on it, behind Caddy.

## Why nixlab

<img src=".github/assets/icons/shield-check.svg" width="16" height="16" alt="" align="top"> **Lose a machine, lose nothing.** `nixlab replace-node` puts a new machine in a dead one's place, with its role and settings. Lost the only master? `nixlab reinstall --new-cluster` backs up every app, rebuilds the cluster and restores them all (with per-app backups on).

<img src=".github/assets/icons/refresh-cw.svg" width="16" height="16" alt="" align="top"> **Nothing drifts.** Every boot wipes the system disk and rebuilds it from your repo. Only data marked to keep survives. A machine you rebuild in a year is the one you have today.

<img src=".github/assets/icons/circle-check.svg" width="16" height="16" alt="" align="top"> **Mistakes stop before your machines.** `vars.nix` is typed, so a typo is an error naming the setting. CI builds every node and renders every manifest before anything deploys.

<img src=".github/assets/icons/layout-grid.svg" width="16" height="16" alt="" align="top"> **One app file, two places to run.** The same file runs an app on Kubernetes, or natively on a machine (Podman or its NixOS module), switched with one setting. Popular apps are one line: `apps.jellyfin.enable = true;`.

<img src=".github/assets/icons/circle-arrow-up.svg" width="16" height="16" alt="" align="top"> **Updates you don't babysit.** Each update is tested alone. The safe ones merge themselves. Machines then upgrade one at a time, and the previous system stays in the boot menu.

<img src=".github/assets/icons/package.svg" width="16" height="16" alt="" align="top"> **From one Raspberry Pi to a cluster that survives a dead master.** The same configuration either way. On one small machine you can skip Kubernetes altogether.

### Tested like infrastructure

35 VM tests boot real machines in QEMU on every code change, offline. They check what a homelab actually goes through:

- a master powered off in a three-master cluster
- installs onto blank disks with the real `nixlab install`
- an encrypted install unlocked by a software TPM
- a UPS power cut
- a backup restored byte for byte
- an upgrade from the previous release
- network-boot installs
- single sign-on over the VPN
- apps running without Kubernetes

### Also included

- **Networking:** HTTPS and a DNS name for every app, LAN DNS with ad blocking (Pi-hole, Blocky, AdGuard Home or Technitium), installs over the network
- **Access:** a WireGuard VPN with access groups, single sign-on, and Tailscale or a VPS tunnel for labs behind CGNAT
- **Data:** backups to S3 or NFS, a ZFS NAS with SMB and NFS shares, TPM-unlocked disk encryption
- **Running it:** alerts to Telegram, Discord, ntfy or email, a status page, `nixlab status` for the whole lab on one screen
- **Hardware:** UPS shutdown and Wake-on-LAN
- **Your laptop:** works without Nix installed (Linux or macOS)

[How it works under the hood →](https://nixlab.sh/docs/#design-principles)

## Quick Start

On your computer (Linux or macOS, with or without Nix):

```sh
curl -fsSLO https://github.com/nixlab-sh/nixlab/releases/latest/download/nixlab.sh
sh nixlab.sh start
```

`nixlab start` creates your lab's repo. It asks how your machine will start nixlab's installer:

1. a USB stick
2. network boot, from this computer
3. a machine that already runs Linux, over SSH, no installer needed
4. write the installer now and boot it later

Once your machine boots, it finds it on the network, pairs with it using the code on its screen, and installs it. It ends with your apps' addresses and what to set on your router.

One machine to start. Add more with `nixlab add-node`.

### The manual way

For several machines at once, or to see each step:

```sh
nix flake init -t github:nixlab-sh/nixlab/v0.41.0
nix develop                                   # puts the nixlab command on your PATH
nixlab doctor --fix                           # keys and secrets (and whatever else doctor can fix)
$EDITOR vars.nix                              # your domain, nodes, network
nixlab install mynode root@192.168.1.20       # the machine booted from nixlab's installer, or any Linux with SSH
```

Without Nix, `sh nixlab.sh <command>` runs each of these. Push the repo to GitHub, and Argo CD deploys the rest. [template/](template/) shows what the repo looks like. [Getting Started](https://nixlab.sh/docs/getting-started.html) walks through both ways.

### Set up nixlab with your coding agent

Point your coding agent at this repo's [`skills/nixlab`](skills/nixlab):
copy the folder into the agent's skills directory (for Claude Code,
`~/.claude/skills/nixlab` or `.claude/skills/nixlab` in your lab repo), or
just tell it where the folder is. It also reads your lab repo's own
`AGENTS.md` (written by `nixlab start` / `nix flake init -t` / `sh
nixlab.sh new`) for the repo's layout and workflow.

> "Set up nixlab on my mini PC at 192.168.1.20 with Jellyfin and
> Vaultwarden."

The agent still asks before anything destructive - installing a node,
restoring a backup, rekeying, touching secrets - same as a human would.

## Documentation

The docs come in two levels.

**[Guide](https://nixlab.sh/docs/choosing.html)**: get a lab running and keep it running.
- [Getting Started](https://nixlab.sh/docs/getting-started.html)
- [Day to Day](https://nixlab.sh/docs/everyday.html)
- [App Catalog](https://nixlab.sh/docs/catalog.html)
- [Troubleshooting](https://nixlab.sh/docs/troubleshooting.html)

**[Advanced](https://nixlab.sh/docs/advanced.html)**: how it works, every setting, customizing and developing nixlab.
- [Architecture](https://nixlab.sh/docs/architecture.html)
- [Settings Reference](https://nixlab.sh/docs/options/)
- [Customizing](https://nixlab.sh/docs/customizing.html)

## Comparison

| | nixlab | Umbrel | Unraid | TrueNAS | cluster-template |
|---|---|---|---|---|---|
| License | 🟢 MIT | 🟡 Noncommercial, source-available | 🔴 Proprietary, paid | 🟢 Open source | 🟢 MIT |
| Configured through | 🟢 One Nix file, in git | 🟡 Web UI | 🟡 Web UI | 🟡 Web UI | 🟢 A config file, rendered once into your repo |
| Machines | 🟢 One, or a cluster with HA | 🔴 One | 🔴 One | 🔴 One | 🟢 A cluster |
| Rebuild a machine | 🟢 One command, the same system every time | 🟡 Reinstall, restore your data | 🟡 Reinstall, restore your settings | 🟡 Reinstall, upload a config backup | 🟢 Re-apply its Talos config |
| The OS between boots | 🟢 Wiped and rebuilt from config | 🟡 Kept | 🟡 Kept | 🟡 Kept | 🟢 Immutable (Talos) |
| Updates | 🟢 Each tested alone in VM tests; the safe ones merged when they pass, major versions wait for you | 🟡 Vendor releases | 🟡 Vendor releases | 🟡 Vendor releases | 🟡 Renovate pull requests |
| Upgrading the platform | 🟢 A pull request per release; patches merge by themselves | 🟢 Over the air | 🟢 Over the air | 🟢 Over the air | 🔴 Merge upstream changes by hand |
| Moving to new hardware | 🟢 Rebuild from git, then restore data from backups | 🟢 Restore a backup during setup | 🟡 Restore the boot-drive backup, plus a plugin for app data | 🟡 Upload a config backup, then replicate pools | 🟡 Re-apply from git; data only if you set up VolSync |
| Apps | 🟢 A catalog, one line each; any container, Compose file or Helm chart, one Nix file each | 🟢 App store | 🟢 Community apps, VMs | 🟢 App catalog, VMs | 🟢 Any Helm chart, as YAML |

Want a web UI, an app store or VMs? Umbrel, Unraid and TrueNAS are easier. nixlab is for when you want every machine and app described in git, checked before it deploys, and rebuilt the same way every time.

## Status

nixlab is in **beta** (0.x). It runs its author's three-node lab every day, and the test suite boots real clusters in VMs for every change. It's young: run it, [share your lab](https://github.com/nixlab-sh/nixlab/discussions), and help shape it. Some parts are newer than others: running without Kubernetes, the App Catalog and continuous deploys arrived in late 2026. A minor release may still ask something of you. Its release notes say so under **Upgrading**. See [nixlab's own versions](https://nixlab.sh/docs/updates.html#nixlabs-own-versions).

## What it costs

The software is free (MIT). What you need:

- **Machines**: anything that runs NixOS, from one Raspberry Pi 4/5 or mini PC (`profile = "single"`, with or without Kubernetes) to a few for high availability.
- **A domain** (about $10 a year) if you use Cloudflare for real certificates, public DNS and the Signal proxy. Without Cloudflare everything works with a name like `home.arpa`, but your devices have to trust nixlab's internal certificate authority once.
- **GitHub** for the repo and its Actions (rendering, builds, updates). Free for a public repo. A private one uses your plan's Actions minutes.
- Optional: S3 storage for off-site backups, Tailscale for remote access.

## Community

- [Labs running nixlab](https://nixlab.sh/docs/showcase.html): real setups to learn from. Add yours (the GitHub topic [`nixlab`](https://github.com/topics/nixlab)).
- [Discussions](https://github.com/nixlab-sh/nixlab/discussions): questions, ideas, show and tell.
- [Issues](https://github.com/nixlab-sh/nixlab/issues): bugs and feature requests.

## Contributing

Pull requests are welcome. Issues labeled [good first issue](https://github.com/nixlab-sh/nixlab/labels/good%20first%20issue) are a good start.

- [CONTRIBUTING.md](CONTRIBUTING.md): how to submit a change
- [Developing nixlab](https://nixlab.sh/docs/developing.html): how the code is laid out, and how to add an app, a setting or a command
- [SECURITY.md](SECURITY.md): report a security problem privately
- [Code of conduct](CODE_OF_CONDUCT.md), [governance](GOVERNANCE.md), [changelog](CHANGELOG.md)

## Acknowledgments

nixlab is mostly glue: it stands on these projects, and couldn't exist without them.

- [NixOS and nixpkgs](https://nixos.org): the whole base, every node and every package
- [k3s](https://k3s.io): Kubernetes, small enough for a homelab
- [nixidy](https://github.com/arnarg/nixidy): Kubernetes manifests from Nix modules
- [disko](https://github.com/nix-community/disko), [nixos-anywhere](https://github.com/nix-community/nixos-anywhere), [impermanence](https://github.com/nix-community/impermanence), [sops-nix](https://github.com/Mic92/sops-nix): disks, installs, stateless nodes and secrets
- [comin](https://github.com/nlewo/comin): GitOps for the nodes themselves
- [Argo CD](https://argo-cd.readthedocs.io) and [Flux](https://fluxcd.io): GitOps for the cluster
- [Renovate](https://github.com/renovatebot/renovate): keeping every pin current
- [Cachix](https://www.cachix.org): the binary cache CI builds into
- [the dendritic pattern](https://github.com/mightyiam/dendritic), by [@mightyiam](https://github.com/mightyiam) (and their [infra](https://github.com/mightyiam/infra), where it emerged): the one-top-level-evaluation idea behind where nixlab's own architecture is heading ([Architecture Direction](docs/architecture-direction.md))

And everything nixlab runs for you: the networking, storage, DNS, VPN, monitoring and backup projects, and every catalog app. Each is listed, with its link, on the [Credits](docs/credits.md) page, generated from what nixlab actually pins.

## AI usage

nixlab is developed with substantial help from generative AI (Claude Code), disclosed per commit with a trailer. What was used, how much, and the rules for contributions: [AI_DISCLOSURE.md](AI_DISCLOSURE.md).

## License

[MIT](LICENSE)
