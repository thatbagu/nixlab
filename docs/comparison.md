# How It Compares

nixlab overlaps with tools you may already know. This page says, for each, what it does best and where nixlab differs, including where nixlab is the weaker choice. If one of them already does what you want, keep it.

## In one line each

- **Docker Compose, Portainer.** Compose describes the containers on one host in a YAML file; Portainer is a web UI for managing them. Nearly every self-hosted app ships a Compose file, and nothing beats it for running one quickly. Neither manages the machine itself: the OS, HTTPS, DNS, backups and updates are yours to add. nixlab does those too, and runs a Compose file as one app ([`nixlab.composeApp`](./app-modules.md#nixlabcomposeapp)), at the cost of installing nixlab as the machine's whole OS.
- **Umbrel, CasaOS.** A home server with a web UI and an app store: click to install, no files to edit. Their stores are much bigger than nixlab's catalog, and they're easier to start with if you'd rather not touch a terminal. nixlab has no web UI: everything is in a file in git, checked before it deploys, and it can grow from one machine to several. Moving from them: [Coming From App Platforms](./coming-from-app-platforms.md).
- **Clan, colmena.** Tools for deploying and managing your own NixOS machines (colmena deploys NixOS configurations over SSH; Clan is a framework for a fleet of NixOS machines and the services between them). They leave the homelab itself to you: more freedom, more to write. nixlab is opinionated: apps, HTTPS, DNS, backups and an optional Kubernetes cluster come with it, as settings. It uses colmena itself, for deploying a working tree without pushing it ([Colmena](./glossary.md#colmena)). Your own flake: [Coming From Your Own Flake](./coming-from-nixos.md).
- **Talos, cluster-template.** Talos Linux is an immutable OS made only for Kubernetes, managed through its API; cluster-template is a starting repository for a Talos cluster deployed with GitOps. Kubernetes is the whole point there, and the home-operations community around them has many more worked examples than nixlab. nixlab also runs one box without Kubernetes, with the same app files, and keeps the platform as a dependency you upgrade rather than a template you copied. Moving from Kubernetes: [Coming From Kubernetes](./coming-from-kubernetes.md).

## Where nixlab is weaker

- **A smaller catalog.** A handful of apps are one line each ([App Catalog](./catalog.md)); anything else is a Compose file, an image or a Helm chart you describe yourself, one file each.
- **Nix's learning curve.** You mostly edit one file, `vars.nix`, but it's Nix, and when something goes wrong the errors can be Nix's.
- **No web UI.** Changes are commits to your repository, not clicks.
- **It takes over the machine.** nixlab is the machine's operating system: installing it erases the disk you give it ([Before you install](./getting-started.md#before-you-install)).
- **GitHub, for a real lab.** Your machines upgrade from your lab's repository on GitHub, and its Actions run the checks ([Prerequisites](./getting-started.md#prerequisites)).
- **A younger project.** nixlab is 0.x, with one maintainer for now: fewer users have run into its rough edges before you.

## Side by side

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
| Apps | 🟡 A small catalog, one line each; any container, Compose file or Helm chart, one Nix file each | 🟢 App store | 🟢 Community apps, VMs | 🟢 App catalog, VMs | 🟢 Any Helm chart, as YAML |

Want a web UI, an app store or VMs? Umbrel, Unraid and TrueNAS are easier. nixlab is for when you want every machine and app described in git, checked before it deploys, and rebuilt the same way every time.
