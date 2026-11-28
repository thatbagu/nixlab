<p align="center">
  <img src="docs/images/logo.png" alt="nixlab" width="320" />
</p>

<p align="center">
  <a href="https://github.com/thatbagu/nixlab/blob/main/LICENSE"><img src="https://img.shields.io/github/license/thatbagu/nixlab?style=flat" alt="License Badge" /></a>
  <a href="https://github.com/thatbagu/nixlab/releases"><img src="https://img.shields.io/github/v/tag/thatbagu/nixlab?style=flat&label=release&color=5277c3" alt="Latest Release Badge" /></a>
  <a href="https://github.com/thatbagu/nixlab/actions/workflows/ci.yml"><img src="https://img.shields.io/github/check-runs/thatbagu/nixlab/main?style=flat" alt="Checks Passing Badge" /></a>
</p>

<p align="center">Your homelab in one file: built, tested and rebuilt the same way every time.</p>

<p align="center">
  <a href="https://thatbagu.github.io/nixlab/getting-started.html">Getting Started</a> •
  <a href="https://thatbagu.github.io/nixlab/catalog.html">App Catalog</a> •
  <a href="https://thatbagu.github.io/nixlab/">Documentation</a> •
  <a href="#why-nixlab">Why nixlab</a> •
  <a href="#quick-start">Quick Start</a>
</p>

nixlab is a self-hosting platform built on NixOS and k3s. Describe your machines and apps in one file, and it gives you a cluster, or a single machine, with HTTPS for every app, DNS, a VPN, storage, backups, monitoring and a NAS. Your repo holds only that configuration; nixlab is a dependency you upgrade by changing its version. It runs a homelab, a small office or a single Raspberry Pi the same way.

## How It Works

Describe your machines and services in `vars.nix`:

```nix
{
  domain = "home.example.com";

  nodes = {
    mymaster = { hostname = "mymaster"; master = true; disk = "/dev/nvme0n1"; tags = [ "homelab" "master" ]; };
    myworker = { hostname = "myworker"; master = false; disk = "/dev/sda"; tags = [ "homelab" "worker" ]; };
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
apps.jellyfin.enable = true;
apps.vaultwarden.enable = true;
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

Push to GitHub. CI checks everything and renders the Kubernetes manifests with [nixidy](https://nixidy.dev), [Argo CD](https://argo-cd.readthedocs.io/) deploys them, and every app is at `https://<app>.home.example.com` with a certificate, a DNS name and backups. On one small machine you can skip Kubernetes altogether: the same apps then run directly on it, behind Caddy.

## Why nixlab

<img src=".github/assets/icons/shield-check.svg" width="16" height="16" alt="" align="top"> **Lose a machine, lose nothing.** `nixlab replace-node` puts a new machine in a dead one's place, with its role and settings. Lost the only master? `nixlab reinstall --new-cluster` backs up every app, rebuilds the cluster and restores them all (with per-app backups on).

<img src=".github/assets/icons/refresh-cw.svg" width="16" height="16" alt="" align="top"> **Nothing drifts.** Every boot wipes the system disk and rebuilds it from your repo; only data marked to keep survives. A machine you rebuild in a year is the one you have today.

<img src=".github/assets/icons/circle-check.svg" width="16" height="16" alt="" align="top"> **Mistakes stop before your machines.** `vars.nix` is typed, so a typo is an error naming the setting. CI builds every node and renders every manifest before anything deploys.

<img src=".github/assets/icons/layout-grid.svg" width="16" height="16" alt="" align="top"> **One app file, two places to run.** The same file runs an app on Kubernetes, or natively on a machine (Podman or its NixOS module), and `nixlab move-app` moves it between the two with its data. Popular apps are one line: `apps.jellyfin.enable = true;`.

<img src=".github/assets/icons/circle-arrow-up.svg" width="16" height="16" alt="" align="top"> **Updates you don't babysit.** Each update is tested alone; the safe ones merge themselves. Machines then upgrade one at a time, and the previous system stays in the boot menu.

<img src=".github/assets/icons/package.svg" width="16" height="16" alt="" align="top"> **From one Raspberry Pi to a cluster that survives a dead master.** The same configuration either way. On one small machine you can skip Kubernetes altogether.

### Tested like infrastructure

35 VM tests boot real machines in QEMU on every code change, offline, and check what a homelab actually goes through: a master powered off in a three-master cluster, installs onto blank disks with the real `nixlab install`, an encrypted install unlocked by a software TPM, a UPS power cut, a backup restored byte for byte, an upgrade from the previous release, network-boot installs, single sign-on over the VPN, and apps running without Kubernetes.

### Also included

HTTPS and a DNS name for every app · Pi-hole ad blocking · a WireGuard VPN with access groups · single sign-on · backups to S3 or NFS · alerts to Telegram, Discord, ntfy or email · a status page · a ZFS NAS with SMB and NFS shares · UPS shutdown and Wake-on-LAN · TPM-unlocked disk encryption · Tailscale, or a VPS tunnel for labs behind CGNAT · installs over the network · `nixlab status`: the whole lab on one screen · works from a laptop without Nix installed (Linux or macOS).

[How it works under the hood →](https://thatbagu.github.io/nixlab/#design-principles)

## Quick Start

### Without Nix

On your laptop (Linux or macOS):

```sh
curl -fsSLO https://raw.githubusercontent.com/thatbagu/nixlab/main/tools/nixlab.sh
sh nixlab.sh new myinfra && cd myinfra
sh ../nixlab.sh init                                  # keys and secrets
$EDITOR vars.nix                                      # your domain, nodes, network
sh ../nixlab.sh install mynode root@192.168.1.20      # boot the machine from any Linux USB first
```

### With Flakes

```sh
nix flake init -t github:thatbagu/nixlab
nix develop                                   # puts the nixlab command on your PATH
nixlab init                                   # keys and secrets
$EDITOR vars.nix                              # your domain, nodes, network
nixlab install mynode root@192.168.1.20       # boot the machine from any Linux USB first
```

Push the repo to GitHub, and Argo CD deploys the rest. [template/](template/) shows what the repo looks like; the [Getting Started](https://thatbagu.github.io/nixlab/getting-started.html) guide walks through every step.

## Documentation

Two levels: the **[Guide](https://thatbagu.github.io/nixlab/choosing.html)** gets a lab running and keeps it running ([Getting Started](https://thatbagu.github.io/nixlab/getting-started.html), [Day to Day](https://thatbagu.github.io/nixlab/everyday.html), [App Catalog](https://thatbagu.github.io/nixlab/catalog.html), [Troubleshooting](https://thatbagu.github.io/nixlab/troubleshooting.html)); **[Advanced](https://thatbagu.github.io/nixlab/advanced.html)** covers how it works, every setting, customizing and developing nixlab ([Architecture](https://thatbagu.github.io/nixlab/architecture.html), [Settings Reference](https://thatbagu.github.io/nixlab/options/), [Customizing](https://thatbagu.github.io/nixlab/customizing.html)).

## Comparison

| | nixlab | Umbrel | Unraid | TrueNAS | cluster-template |
|---|---|---|---|---|---|
| License | 🟢 MIT | 🟡 Noncommercial, source-available | 🔴 Proprietary, paid | 🟢 Open source | 🟢 MIT |
| Configured through | 🟢 One Nix file, in git | 🟡 Web UI | 🟡 Web UI | 🟡 Web UI | 🟢 A config file, rendered once into your repo |
| Machines | 🟢 One, or a cluster with HA | 🔴 One | 🔴 One | 🔴 One | 🟢 A cluster |
| Rebuild a machine | 🟢 One command, the same system every time | 🟡 Reinstall, restore your data | 🟡 Reinstall, restore your settings | 🟡 Reinstall, upload a config backup | 🟢 Re-apply its Talos config |
| The OS between boots | 🟢 Wiped and rebuilt from config | 🟡 Kept | 🟡 Kept | 🟡 Kept | 🟢 Immutable (Talos) |
| Updates | 🟢 Each tested alone in VM tests; the safe ones merged when they pass, major versions wait for you | 🟡 Vendor releases | 🟡 Vendor releases | 🟡 Vendor releases | 🟡 Renovate pull requests |
| Upgrading the platform | 🟢 `nix flake update nixlab` | 🟢 Over the air | 🟢 Over the air | 🟢 Over the air | 🔴 Merge upstream changes by hand |
| Moving to new hardware | 🟢 Rebuild from git, then restore data from backups | 🟢 Restore a backup during setup | 🟡 Restore the boot-drive backup, plus a plugin for app data | 🟡 Upload a config backup, then replicate pools | 🟡 Re-apply from git; data only if you set up VolSync |
| Apps | 🟢 A catalog, one line each; any container, Compose file or Helm chart, one Nix file each | 🟢 App store | 🟢 Community apps, VMs | 🟢 App catalog, VMs | 🟢 Any Helm chart, as YAML |

Want a web UI, an app store or VMs? Umbrel, Unraid and TrueNAS are easier. nixlab is for when you want every machine and app described in git, checked before it deploys, and rebuilt the same way every time.

## Status

nixlab is before 1.0. It runs its author's three-node lab every day, and the test suite boots real clusters in VMs for every change, but few other labs run it yet. Some parts are newer than others: running without Kubernetes, the App Catalog and continuous deploys arrived in late 2026. A minor release may still ask something of you; its release notes say so under **Upgrading**. See [nixlab's own versions](https://thatbagu.github.io/nixlab/updates.html#nixlabs-own-versions).

## What it costs

The software is free (MIT). What you need:

- **Machines**: anything that runs NixOS, from one Raspberry Pi 4/5 or mini PC (`profile = "single"`, with or without Kubernetes) to a few for high availability.
- **A domain** (about $10 a year) if you use Cloudflare for real certificates, public DNS and the Signal proxy. Without Cloudflare everything works with a name like `home.arpa`, but your devices have to trust nixlab's internal certificate authority once.
- **GitHub** for the repo and its Actions (rendering, builds, updates): free for a public repo; a private one uses your plan's Actions minutes.
- Optional: S3 storage for off-site backups, Tailscale for remote access.

## Community

- [Labs running nixlab](https://thatbagu.github.io/nixlab/showcase.html): real setups to learn from. Add yours (the GitHub topic [`nixlab`](https://github.com/topics/nixlab)).
- [Discussions](https://github.com/thatbagu/nixlab/discussions): questions, ideas, show and tell.
- [Issues](https://github.com/thatbagu/nixlab/issues): bugs and feature requests.

## Contributing

Pull requests are welcome; issues labeled [good first issue](https://github.com/thatbagu/nixlab/labels/good%20first%20issue) are a good start. See [CONTRIBUTING.md](CONTRIBUTING.md), and [Developing nixlab](https://thatbagu.github.io/nixlab/developing.html) for how the code is laid out and how to add an app, a setting or a command.

## Acknowledgments

- [nixidy](https://github.com/arnarg/nixidy): Kubernetes manifests from Nix modules
- [disko](https://github.com/nix-community/disko), [nixos-anywhere](https://github.com/nix-community/nixos-anywhere), [impermanence](https://github.com/nix-community/impermanence), [sops-nix](https://github.com/Mic92/sops-nix): disks, installs, stateless nodes and secrets

## License

[MIT](LICENSE)

## AI usage disclosure

nixlab is developed with substantial help from generative AI. This section is the project-level summary; the per-commit record is in git.

- **Tool and model:** [Claude Code](https://claude.com/claude-code) with Claude Opus 5.5 (Anthropic). The commit history records no other generative AI tools.
- **Extent:** as of 2026-11-29, 265 of the 335 non-merge commits on `main` (about 79%) were written with it, including code (NixOS and Kubernetes modules, the `nixlab` tools, tests), documentation (this section too) and commit messages. Of the other 70, 30 are Renovate's dependency updates and 40 are the maintainer's commits without the trailer.
- **Human responsibility:** the AI works from the maintainer's instructions; the maintainer decides what is built and merged, and is responsible for it. Changes land through pull requests and are checked by CI: evaluation and full builds of every node, rendered manifests, and VM tests that boot real clusters.
- **Per-commit provenance:** AI-assisted commits carry a machine-readable trailer naming the model, `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. The record lives in the repository itself, not on a third-party platform; prompts and session logs aren't published. To list them:

  ```sh
  git log --no-merges --grep='^Co-Authored-By: Claude' --format='%h %ad %s' --date=short
  ```

- **Licensing:** Anthropic's terms place no restrictions on Claude's output that conflict with the MIT license. nixlab doesn't knowingly include third-party code; its dependencies are pinned flake inputs, charts and images, used under their own licenses rather than copied in. If you find code that looks like it reproduces third-party material, please [open an issue](https://github.com/thatbagu/nixlab/issues).
- **Contributions:** AI-assisted contributions are welcome, under the rules in [CONTRIBUTING.md](CONTRIBUTING.md#use-of-generative-ai): disclose it per commit, and understand and stand behind what you submit.
