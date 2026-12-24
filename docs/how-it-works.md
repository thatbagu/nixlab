# How It Works

The short version, for running a [lab](./glossary.md#lab). The full picture is in [Architecture](./architecture.md).

## Your repo is your lab

Everything about your lab is in one small git repository:

```
vars.nix        your machines, network, domain, users, which features are on
apps/           your own apps, one file each
hosts/          one hardware file per machine (written by the installer)
secrets.yaml    passwords and keys for the machines, encrypted
secrets/k8s/    passwords and keys for the apps, encrypted
flake.nix       says "use nixlab", and which version
```

nixlab itself isn't copied in. It's a dependency, like a library. Upgrading it means changing one version number.

## What happens when you push

```mermaid
flowchart LR
  Y["You edit vars.nix or apps/<br/>and push"] --> CI["GitHub Actions<br/>checks and builds everything"]
  CI -->|apps| R["the rendered branch"] --> A["the cluster deploys<br/>the change"]
  CI -->|passes| M[main]
  M -->|every night, or within a minute| N["the machines rebuild<br/>themselves from main"]
```

- **[Apps](./glossary.md#app)** (anything in Kubernetes) change within a few minutes of a push. CI turns your Nix into Kubernetes manifests, and Argo CD in the cluster applies them. If you change something by hand in the cluster, it's put back.
- **Machines** (the operating system) rebuild themselves from `main`. By default that's every night. With continuous deploys, it's within a minute. They go one at a time, so the lab stays up.
- **Mistakes are caught before they deploy.** A typo in `vars.nix` or a broken app fails CI, with a message saying what's wrong.

Without Kubernetes, there's only the second path. The machines rebuild and run your apps directly.

## Every boot starts clean

On each boot, a machine's system disk is reset to exactly what your repo says. Only the things that should last (app data, logs, keys) are kept, in `/persist`. So a machine can't slowly drift into a state nobody remembers. Rebuilding one from scratch gives you back the same machine.

## What runs where

| | |
|---|---|
| **Masters** | run the cluster's control plane. One, or three so the lab survives one failing. They run apps too. |
| **Workers** | run apps and hold copies of their data. Add as many as you like. |
| **One machine** | is both, with no copies of data (back it up). |

In a cluster, every app's data is kept on three machines. So when one machine dies, the app moves to another, with its data.

## How you reach things

- **Apps** are at `https://<app>.<your domain>`, each with a certificate. With Cloudflare, that's a real one from Let's Encrypt. Otherwise it's one from nixlab's own certificate authority.
- **Inside your home,** your lab's own DNS server answers queries for those names. By default that's Pi-hole, which also blocks ads (see [Choosing the Core](./choices.md#dns-provider-pi-hole-blocky-adguard-home-or-technitium-dns-server) for the other options).
- **From outside,** you connect with the WireGuard VPN, or Tailscale. Nothing is open to the internet unless you open it.

## Secrets stay encrypted

Passwords and keys are encrypted in your repo with your personal key (an age key, on your laptop). The machines and the cluster decrypt them themselves. They're never in plain text in git or CI. Keep a copy of your key somewhere safe: see [Passwords and Keys](./secrets-basics.md).

## On a hypervisor

nixlab runs fine as a virtual machine, long term, on Proxmox, libvirt or another hypervisor that boots UEFI: its own test suite runs every machine in QEMU. A VM is a good way to start, and fine to keep. Turn on the guest agent with a module of your own (`services.qemuGuest.enable = true;` in `extraNixosModules`) so the hypervisor can shut it down cleanly; nixlab doesn't turn it on by itself yet. Give it its own virtual disk: that's the one nixlab erases.

