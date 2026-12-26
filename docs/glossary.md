# Glossary

The words nixlab's docs use for its own ideas, each in a sentence or two. The Guide links a term here the first time it uses it; come back here any time a word doesn't ring a bell.

### Age key

The private key that decrypts your lab's secrets (passwords, tokens), which are kept encrypted in your repo with [sops](https://github.com/getsops/sops). It lives on your computer and, for each machine, on that machine. Back it up somewhere safe: without it, the encrypted secrets can't be read. See [Secrets](./secrets.md).

### App

Something you turn on in `vars.nix`, such as `apps.jellyfin.enable = true;`. Each app comes from a [catalog entry](#catalog-entry), yours or nixlab's, that says how it runs. See [App Catalog](./catalog.md).

### Argo CD

The program that keeps a Kubernetes cluster matching your repo: when you push a change, it applies it to the cluster. nixlab sets it up for you (or Flux, if you choose it); a single machine without Kubernetes doesn't need it. See [Choose Your Setup](./choosing.md).

### Catalog entry

The file that describes one app for the catalog: how it runs natively, how it runs on Kubernetes, and where its data lives. nixlab's own entries live in `catalog/`; you write your own the same way, in your repo's `catalog/`. See [Writing a Catalog Entry](./catalog-entries.md).

### Chart

A Helm chart: a versioned package of Kubernetes resources for one piece of software, usually published by the project itself. nixlab pins the charts it uses in `pins/default.nix`. See [Platform Services](./services.md).

### Colmena

A tool that deploys NixOS systems to machines over SSH, without Kubernetes. `mkNixlab` builds a Colmena "hive" from `vars.nodes`, and `node.tags` becomes its groups: `colmena apply --on @master` (in `nix develop`) deploys your working tree to every node tagged `master`, without pushing it. See [nixlab and your repo](./architecture.md#nixlab-and-your-repo).

### comin

The service that deploys [native](#native) nodes continuously: with `autoUpgrade.mode = "continuous"`, it checks `main` every `pollSeconds` and deploys each new commit within about a minute, instead of waiting for the night. `journalctl -u comin` shows each fetch and deploy. See [Staying Up to Date](./updates-basics.md).

### Contract

The parts of running an app on Kubernetes that nixlab's platform sets for you, so a catalog entry's Kubernetes side doesn't have to: the route, who can reach it, the login, the volumes and their backups. See [Writing a Catalog Entry](./catalog-entries.md).

### Core service

A [platform service](#platform-service) that also runs natively, not only on Kubernetes, so it works whether or not you use Kubernetes: DNS, the gateway, the VPN, monitoring and the status page. See [Core services behind one interface](./architecture.md#core-services-behind-one-interface).

### Deployment

A Kubernetes resource that keeps a set number of a [pod](#pod) running, and rolls out changes to it without downtime. nixlab's VPN and its webApps each run as one. See [Core services behind one interface](./architecture.md#core-services-behind-one-interface).

### Exposure

How reachable an app is, set with `apps.<name>.exposure`: `lan` (your network and the VPN, the default), `vpn` (VPN users only), `public` (anyone, needs a domain), or `none` (no route at all). [SSO](#sso) adds a login on top of any of these. See [Choosing the Core](./choices.md).

### Flake

A Nix project with a `flake.nix` that pins exactly which versions of everything it uses. Your lab is a flake: its `flake.nix` uses nixlab as an input (`inputs.nixlab.url = "github:nixlab-sh/nixlab/<release>"`), so upgrading nixlab means changing that one line. See [Your repo is your lab](./how-it-works.md#your-repo-is-your-lab).

### GitOps

Deploying Kubernetes apps by committing their manifests to git and letting a controller sync the cluster to match them. nixlab [renders](#render) your lab into manifests on every push; Argo CD or Flux (`gitops.engine`) then applies them. See [Kubernetes deployment (GitOps)](./architecture.md#kubernetes-deployment-gitops).

### Handover

Moving an app between runtimes, native and Kubernetes: the side it's leaving retires (stops, and hands its data off), and the side it's moving to takes over. You trigger it by changing `apps.<name>.runtime` and pushing. See [Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native).

### Image

A container image: the packaged filesystem and command that a pod, or Podman, runs. nixlab pins a tag and digest for every image it uses, never `:latest`. See [Apps in Depth](./app-modules.md).

### Kubernetes side

The part of a catalog entry (or of an app) that runs as a pod in the cluster, as opposed to its [native](#native) side. On its own, in the handover docs, "side" means whichever runtime an app is currently on. See [The Kubernetes side](./catalog-entries.md#the-kubernetes-side).

### Lab

Your whole deployment: one or more machines, the apps on them, and the settings and secrets that describe them, kept in one git repository. nixlab is the platform that runs it, not something copied into it. See [Your repo is your lab](./how-it-works.md#your-repo-is-your-lab).

### Longhorn

The storage system nixlab uses on a cluster of several machines: it keeps a copy of each app's data on more than one machine, so a machine failing doesn't lose it. One machine (profile `"single"`) uses plain local storage instead. See [Platform Services](./services.md).

### Namespace

A Kubernetes boundary that groups an app's resources and isolates it from the rest: a NetworkPolicy lets in only the gateway, the apps it's allowed to reach, and whatever else it declares. See [Security model](./architecture.md#security-model).

### Native

Running directly on a machine's NixOS, with no Kubernetes involved, as a systemd service or a Podman container. See [Without Kubernetes](./without-kubernetes.md).

### nixidy

The library nixlab describes Kubernetes resources with: a file under `modules/k8s/platform/` or `apps/` is a nixidy module, and its `applications` become the [rendered branch](#rendered-branch)'s manifests, checked against the Kubernetes schemas as they render. See [Kubernetes deployment (GitOps)](./architecture.md#kubernetes-deployment-gitops).

### NixOS image

A way to run a catalog app on Kubernetes when it has no official image or chart of its own: its NixOS configuration, booted under systemd, inside an unprivileged pod. You opt in per app with `apps.<name>.nixosImage = true`. See [NixOS images](./catalog.md#nixos-images).

### Node

One machine in your lab. A **master** (also: master node) runs the cluster's control plane (and apps too); a **worker** only runs apps. See [What runs where](./how-it-works.md#what-runs-where).

### Pins and lock

`pins/default.nix` pins the exact version of every Helm chart and image nixlab uses; `pins/lock.json` holds their hashes, and `flake.lock` pins nixlab's own dependencies. Renovate opens pull requests to bump them. See [Customizing nixlab](./customizing.md).

### Platform service

Anything nixlab deploys on Kubernetes to run the platform itself, such as MetalLB, Longhorn, cert-manager or Argo CD. See [Platform Services](./services.md).

### Pod

The smallest thing Kubernetes runs: one or more containers sharing a network and storage, usually kept alive by a [Deployment](#deployment). nixlab's VPN, and each webApp, run as one. See [Core services behind one interface](./architecture.md#core-services-behind-one-interface).

### Provider

nixlab's word for "which implementation of this": `dns.provider` picks the lab's DNS server (Pi-hole, Blocky, AdGuard Home or Technitium), and single sign-on has its own identity provider. See [Choosing the Core](./choices.md).

### Render

Turning your `vars.nix` and `apps/` into the Kubernetes manifests the cluster actually runs. CI's **Render k8s manifests** workflow does this on every push, into `renderedBranch`, which Argo CD or Flux deploys from. See [What happens when you push](./how-it-works.md#what-happens-when-you-push).

### Rendered branch

The git branch CI [renders](#render) your Kubernetes manifests into on every push, never edited by hand. Argo CD (or Flux) deploys from it, and `git log` on it shows exactly what changed. See [What happens when you push](./how-it-works.md#what-happens-when-you-push).

### Runtime

Where an app runs: `native` or `kubernetes`, set per app with `apps.<name>.runtime` (or for the whole lab, `kubernetes.enable`). See [Choosing the Core](./choices.md#kubernetes-or-not).

### SSO

Single sign-on: one login, at `login.<domain>`, for every app that opts in, automatic once you're on the VPN. See [Single Sign-On](./sso.md).

### vars.nix

The file in your repo that configures your lab: your machines, network, domain, users, and which apps and features are on. See [Configuration Guide](./configuration.md).
