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
  subgraph "On Kubernetes: apps (automatic, minutes)"
    CI -->|passes| R["the rendered branch"] --> A["Argo CD applies<br/>the change"]
  end
  subgraph "Either runtime: machines, and native apps (nightly, or continuous)"
    CI -->|passes| M[main]
    M --> N["each node rebuilds itself,<br/>one at a time"]
  end
```

- **[Apps](./glossary.md#app) on Kubernetes** change within a few minutes of a push: CI turns your Nix into Kubernetes manifests, and Argo CD in the cluster applies them. If you change something by hand in the cluster, it's put back.
- **Native apps** have no separate path: an app is part of a node's own configuration, so it moves at the machine's own pace, below. See [Without Kubernetes](./without-kubernetes.md).
- **Machines** (the operating system, and every native app) rebuild themselves from `main`. By default that's every night (`autoUpgrade.mode = "nightly"`). With `autoUpgrade.mode = "continuous"`, [comin](./glossary.md#comin) deploys each new commit within about a minute. Either way, nodes go one at a time, masters first, so the lab stays up. See [Staying Up to Date](./updates-basics.md).
- **Mistakes are caught before they deploy.** A typo in `vars.nix` or a broken app fails CI, with a message saying what's wrong.

### Why it works this way

- **The [rendered branch](./glossary.md#rendered-branch) is a reviewable diff of exactly what deploys.** It's plain Kubernetes YAML, generated from your Nix, so `git log` on it shows exactly what changed. To undo a change, `git revert` its commit on `main` and push: CI re-renders, and Argo CD rolls the app back. One line in `vars.nix` (`apps.vaultwarden.enable = true;`) renders to a new Argo CD `Application` (in `apps/`) and a new app directory with its objects — show, not tell, trimmed to the shape of it:

  ```diff
  diff --git a/apps/Application-vaultwarden.yaml b/apps/Application-vaultwarden.yaml
  new file mode 100644
  +++ b/apps/Application-vaultwarden.yaml
  @@ -0,0 +1,11 @@
  +apiVersion: argoproj.io/v1alpha1
  +kind: Application
  +metadata:
  +  name: vaultwarden
  +  namespace: argocd
  +spec:
  +  destination:
  +    namespace: vaultwarden
  +  source:
  +    path: vaultwarden
  +    repoURL: https://github.com/you/myinfra.git
  diff --git a/vaultwarden/Deployment-vaultwarden.yaml b/vaultwarden/Deployment-vaultwarden.yaml
  new file mode 100644
  +++ b/vaultwarden/Deployment-vaultwarden.yaml
  @@ -0,0 +1,21 @@
  +apiVersion: apps/v1
  +kind: Deployment
  +metadata:
  +  name: vaultwarden
  +  namespace: vaultwarden
  +spec:
  +  template:
  +    spec:
  +      containers:
  +        - name: vaultwarden
  +          image: docker.io/vaultwarden/server:1.38.0@sha256:56a42f2a...
  +          # ...env, volumeMounts, securityContext
  diff --git a/vaultwarden/Service-vaultwarden.yaml b/vaultwarden/Service-vaultwarden.yaml
  new file mode 100644
  diff --git a/vaultwarden/PersistentVolumeClaim-vaultwarden.yaml b/vaultwarden/PersistentVolumeClaim-vaultwarden.yaml
  new file mode 100644
  diff --git a/vaultwarden/HTTPRoute-vaultwarden.yaml b/vaultwarden/HTTPRoute-vaultwarden.yaml
  new file mode 100644
  ```

  Nothing else in the branch moves: turning an app off, or off again, is the same diff in reverse.
- **CI exists so a typo never reaches a machine.** Every machine and app is built in full before anything ships: a broken `vars.nix` fails the push, not a node's boot.
- **Argo CD (or Flux) exists so a change made by hand gets put back.** Editing a resource with `kubectl` works until the next sync, which reverts it to what's in git. Git stays the only source of truth, the same reason Compose or a hand-written flake drifts and this doesn't.
- **Nodes pull `main` one at a time, masters first, so the lab stays up.** A commit that passes CI but fails at runtime only ever takes down the node currently updating; a node waits for the one before it to be healthy (`autoUpgrade.waitMinutes`) before it goes.

### Checking each step

| Step | How to check |
|---|---|
| Before you push | `nixlab render` builds the Kubernetes manifests locally, into `./result/<app>/`, the same way CI does |
| CI | the **Actions** tab on GitHub: build and check logs, per machine and per app |
| Argo CD (Kubernetes apps) | the Argo CD UI (`https://argocd.<domain>`), or `kubectl -n argocd get application` |
| A machine, either runtime | `nixlab status` shows every node's last deployed commit and whether it worked |
| A native app specifically | `journalctl -u comin` (continuous deploys) or `journalctl -u nixos-upgrade` (nightly) |

### When a step fails

| Step | On failure | Where you see it |
|---|---|---|
| CI | the push is rejected: nothing deploys | the failing GitHub Actions run, with what's wrong |
| Rendering (Kubernetes apps) | the render job fails; `main` and the rendered branch don't move | the **Render k8s manifests** workflow |
| Argo CD sync | the app keeps its last good state; Argo CD retries | the Argo CD UI marks the app `OutOfSync` or `Degraded`; `ArgoAppDegraded`/`ArgoAppOutOfSync` with monitoring on |
| A node's rebuild | it stays on its last good system; nightly deploys try again the next night, continuous ones keep retrying | `nixlab status`; `NixlabUpgradeFailed`, `NixlabUpgradeSkipped` with monitoring on |

> **The full picture:** every object [nixidy](./glossary.md#nixidy) renders, and how Argo CD's and Flux's defaults are set: [Architecture: Kubernetes deployment (GitOps)](./architecture.md#kubernetes-deployment-gitops).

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

