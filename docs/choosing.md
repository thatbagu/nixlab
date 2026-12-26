# Choose Your Setup

Three questions decide what your [lab](./glossary.md#lab) looks like. `nixlab start` asks the first two and writes the answers into [`vars.nix`](./glossary.md#varsnix); you can change your mind later.

## 1. One machine or several?

| | One machine | A cluster (2+ machines) |
|---|---|---|
| Good for | a mini PC, an old laptop, a Raspberry Pi 4/5 | a few machines, when you want apps to survive a machine failing |
| When a machine dies | its apps are down until it's back or rebuilt | apps restart on another machine, with their data |
| App data | on the machine's disk: back it up | three copies on different machines, plus backups |
| Setting | `profile = "single"` | the default |

For a cluster, use **one master, or three** (three keep the cluster running when one is down). Workers can be added any time with `nixlab add-node`. One machine can grow into a cluster later without reinstalling it: `nixlab grow` adds the second machine, your first becomes the cluster's first master in place, and each app moves onto Kubernetes with its data ([From one machine to a cluster](./adding-nodes.md#from-one-machine-to-a-cluster)).

## 2. With Kubernetes, or without?

You can skip Kubernetes entirely (`kubernetes.enable = false`), on one machine or several. With several, each app runs on its node behind one gateway on the first master, and nothing moves when a machine fails.

| | Without Kubernetes | With Kubernetes |
|---|---|---|
| Memory for the platform | less | about 1.3 GB on one machine, more on a cluster |
| Apps | [catalog apps](./catalog.md), containers under Podman, NixOS services | all of those, plus [Helm charts](./glossary.md#chart), Compose files in a pod, `webApp` |
| HTTPS, DNS, VPN, monitoring, status page, backups | yes (run directly on the machines) | yes |
| A login in front of an app, Authelia | yes | yes |
| Dex, Grafana, catalog apps' own single sign-on | no | yes |
| Deploying | the machines rebuild from your repo | Argo CD deploys apps from your repo, and reverts manual changes |

Start without it if you just want a few apps on one box: it's simpler, with fewer moving parts. Switching later is one setting. Every difference, in full: [Kubernetes, or not](./choices.md#kubernetes-or-not). Details: [Single Node](./single-node.md), [Without Kubernetes](./without-kubernetes.md).

## 3. Cloudflare, or not?

| | With Cloudflare (`cloudflare.enable = true`, default) | Without |
|---|---|---|
| You need | a domain on Cloudflare (about $10 a year) and an API token | nothing: use a name like `home.arpa` |
| Certificates | real ones from Let's Encrypt: no warnings anywhere | from nixlab's own certificate authority: trust it once on each device |
| The VPN's address | `vpn.<domain>`, kept pointed at your home IP | your static IP, or a hostname from your router's dynamic DNS |
| Public sites, the Signal proxy | possible | no |

`nixlab start` asks whether you have a domain on Cloudflare. The manual way: set `cloudflare.enable = false` in `vars.nix` **before** creating your keys and secrets (`nixlab doctor --fix`), so the right things are asked for.

These three answers cover most labs. Every other choice ([GitOps](./glossary.md#gitops) engine, network stack, gateway, storage, backups, ...) has a default that works, and [Choosing the Core](./choices.md) explains the alternatives, their trade-offs and how to switch later.

## What else you might want

Everything below is off by default and turned on with a line or two in `vars.nix`:

| Want | Turn on | Page |
|---|---|---|
| ready-made apps (Jellyfin, Vaultwarden, ...) | `apps.<name>.enable = true` | [App Catalog](./catalog.md) |
| alerts on your phone when a disk fails or a backup is late | `monitoring.enable` | [Monitoring & Alerts](./monitoring.md) |
| backups to S3 or a NAS | `backups.enable`, `backups.apps.enable` | [Backups & Restore](./backups.md) |
| a status page for your apps | `statusPage.enable` | [Adding Apps](./adding-charts.md#a-status-page-for-your-apps) |
| file shares on a machine's extra disks | `nas.enable` | [NAS](./nas.md) |
| encrypted disks, unlocked by the TPM | `nodes.<name>.encrypt` | [Encryption at Rest](./encryption.md) |
| a clean shutdown when the power fails | `ups.enable` | [Power](./power.md) |
| reaching the lab from anywhere | WireGuard (on), Tailscale, or a VPS tunnel behind CGNAT | [VPN Users](./wireguard.md), [Remote Access](./remote-access.md) |
| one login for your apps | `sso.enable`, or `auth = true` per app | [Single Sign-On](./sso.md) |
| changes deployed within a minute | `autoUpgrade.mode = "continuous"` | [Staying Up to Date](./updates-basics.md) |

Ready? Go on with [Getting Started](./getting-started.md).
