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
  <a href="#quick-start">Quick Start</a> •
  <a href="#how-it-compares">How It Compares</a>
</p>

**Start with one box, no Kubernetes needed. Grow into a cluster later: your apps and their data come along.**

Your machines and apps live in one file. nixlab installs them, gives every app HTTPS, DNS and backups, and keeps it all updated: a VPN, storage, monitoring and a NAS come with it. Your repo holds only that configuration; nixlab, built on NixOS, is a dependency you upgrade by changing its version.

```nix
# vars.nix: your whole homelab
{
  domain = "home.example.com";

  apps.jellyfin.enable = true;
  # stream your library
  apps.vaultwarden.enable = true;
  # your passwords, off the cloud
  apps.immich.enable = true;
  # your photos, off the cloud

  profile = "single";
  kubernetes.enable = false;
  # apps run directly on the box
  nodes.box = {
    hostname = "box";
    master = true;
    address = "192.168.1.20";
    disk = "/dev/nvme0n1";
  };
}
```

Outgrew one box? Move to `profile = "cluster"`, add a node, and turn on `kubernetes.enable = true;`: every app moves onto Kubernetes with its data, once [per-app backups to S3](https://nixlab.sh/docs/backups.html#per-app-backups) are on (`backups.apps.enable`). [How switching works](https://nixlab.sh/docs/catalog-entries.html#switching-an-app-between-kubernetes-and-native).

## Two ways to run, one app file

Every app is one file, and the same file runs either way: no rewrite when you grow, and switching carries the app's data along.

<!-- DEMO GIF: an app switching runtime with its data (native -> Kubernetes) goes here, once the recording exists. Don't link it before the file is in the repo. -->

- **One box, no Kubernetes.** A mini PC, an old laptop or a Raspberry Pi 4/5. Apps run directly, as NixOS services or Podman containers behind Caddy: like one `docker compose` host, with fewer moving parts. [Without Kubernetes](https://nixlab.sh/docs/without-kubernetes.html)
- **A cluster, with Kubernetes.** k3s and Argo CD deploy from your repo; Longhorn keeps each app's data on more than one machine. [Choose your setup](https://nixlab.sh/docs/choosing.html)

Catalog apps are one line (`apps.jellyfin.enable = true;`); your own app (an image, a Compose file or a NixOS module) is one file in `apps/` ([Apps in Depth](https://nixlab.sh/docs/app-modules.html)). [Every difference between the two](https://nixlab.sh/docs/choices.html#kubernetes-or-not), checked against the code.

## Why nixlab

<img src=".github/assets/icons/shield-check.svg" width="16" height="16" alt="" align="top"> **Lose a machine, lose nothing.** `nixlab replace-node` puts a new machine in a dead one's place, with its role and settings. Lost the only master? `nixlab reinstall --new-cluster` backs up every app, rebuilds the cluster and restores them all (with per-app backups on).

<img src=".github/assets/icons/refresh-cw.svg" width="16" height="16" alt="" align="top"> **Nothing drifts.** Every boot wipes the system disk and rebuilds it from your repo. Only data marked to keep survives. A machine you rebuild in a year is the one you have today.

<img src=".github/assets/icons/circle-check.svg" width="16" height="16" alt="" align="top"> **Mistakes stop before your machines.** `vars.nix` is typed, so a typo is an error naming the setting. CI builds every node and renders every manifest before anything deploys.

<img src=".github/assets/icons/circle-arrow-up.svg" width="16" height="16" alt="" align="top"> **Updates you don't babysit.** Each update is tested alone. The safe ones merge themselves. Machines then upgrade one at a time, and the previous system stays in the boot menu.

<img src=".github/assets/icons/package.svg" width="16" height="16" alt="" align="top"> **Restore one app, not the whole box.** With per-app backups on, each app is backed up on its own, encrypted, to your S3. `nixlab restore jellyfin` rolls back just that app, and every night each backup repository is checked. [Backups & Restore](https://nixlab.sh/docs/backups.html#per-app-backups)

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

## Already self-hosting?

Coming from Docker Compose, Proxmox or Unraid? Move one app at a time, with your old setup running until you switch. A Compose file runs as is, as one app (`nixlab.composeApp`), and `nixlab import data` brings a catalog app's existing data in: from a folder, a Docker volume, an archive or a restic backup.

<!-- EXTERNAL ROUTES: once "put nixlab in front of what you already run" (routes to services outside nixlab) ships, add that sentence here, linking its docs. Not before: it's planned, not built. -->

[Moving to nixlab](https://nixlab.sh/docs/moving-to-nixlab.html): from [Docker Compose](https://nixlab.sh/docs/coming-from-docker-compose.html), [Proxmox](https://nixlab.sh/docs/coming-from-proxmox.html), [Unraid](https://nixlab.sh/docs/coming-from-unraid.html), [your own NixOS flake](https://nixlab.sh/docs/coming-from-nixos.html) and more. [Bringing your data](https://nixlab.sh/docs/importing-data.html).

## Quick Start

On your computer (Linux or macOS, with or without Nix):

```sh
curl -fsSLO https://github.com/nixlab-sh/nixlab/releases/latest/download/nixlab.sh
sh nixlab.sh start
```

[Verifying downloads](https://nixlab.sh/docs/getting-started.html#verifying-downloads): a checksum and a build provenance attestation for every release's `nixlab.sh`.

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

## Try It

A whole lab as a VM on your own machine, with a short guided tour. No hardware, no GitHub account:

```sh
curl -fsSLO https://github.com/nixlab-sh/nixlab/releases/latest/download/nixlab.sh
sh nixlab.sh try
```

Needs Linux with KVM, or macOS 15+ on an Apple M3 or newer. The same `nixlab.sh` as above ([verifying downloads](https://nixlab.sh/docs/getting-started.html#verifying-downloads)). [What the tour shows](https://nixlab.sh/docs/try.html).

## How It Compares

Next to Docker Compose and Portainer, Umbrel and CasaOS, Clan and colmena, or Talos and cluster-template: what each does best, and where nixlab is weaker (a smaller catalog, Nix's learning curve, no web UI, a younger project). [How it compares](https://nixlab.sh/docs/comparison.html), with a side-by-side table.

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

nixlab is not affiliated with or endorsed by the NixOS Foundation.
