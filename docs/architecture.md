# Architecture

> **The short version** is [How It Works](./how-it-works.md). This page is the full picture.
>
> **Where nixlab is heading** is [Architecture Direction](./architecture-direction.md).

## Cluster topology

nixlab runs a [k3s](https://k3s.io/) cluster. Nodes are divided into masters (one, or three for high availability) and any number of workers. Masters run the k3s server and etcd, and give the cluster the age key that decrypts its secrets. Workers run the k3s agent and contribute CPU, RAM and disk (through Longhorn) to the cluster. Kubernetes schedules workloads across all of them. Argo CD (or Flux) deploys the workloads, from manifests that CI renders into a branch of your repo.

```mermaid
graph TD
    subgraph LAN["LAN (192.168.1.0/24)"]
        Router["Router / DHCP"]
        subgraph Cluster["k3s cluster"]
            Master["master node\nk3s server\nage key for the cluster"]
            Worker1["worker node\nk3s agent\nLonghorn replica"]
            Worker2["worker node\nk3s agent\nLonghorn replica"]
        end
        subgraph MetalLB["MetalLB IP pool (192.168.1.192/26)"]
            PiholeIP["Pi-hole\n192.168.1.250"]
            WgIP["WireGuard\n192.168.1.194"]
            NginxIP["Traefik gateway\n192.168.1.193"]
        end
        Client["LAN client"]
        VPNClient["VPN client\n10.0.100.x"]
    end
    Cloudflare["Cloudflare DNS\n+ ACME DNS-01"]

    Router -->|"DHCP / mDNS"| Master
    Router -->|"DHCP / mDNS"| Worker1
    Router -->|"DHCP / mDNS"| Worker2
    Client -->|"DNS"| PiholeIP
    Client -->|"HTTP/S"| NginxIP
    VPNClient -->|"WireGuard UDP 51820"| WgIP
    VPNClient -->|"VPN-only apps' HTTPS via caddy sidecar"| WgIP
    Master -->|"DDNS + ExternalDNS"| Cloudflare
    Cloudflare -->|"DNS-01 challenge"| Master
```

## nixlab and your repo

nixlab is a library flake. Your deployment is a separate, small repo, made with `nix flake init -t github:nixlab-sh/nixlab/v0.41.0`. Its `flake.nix` is one call:

```nix
# flake.nix
inputs.nixlab.url = "github:nixlab-sh/nixlab/v0.41.0";
outputs = { nixlab, ... }: nixlab.lib.mkFlake { src = ./.; };
```

`mkFlake` reads `vars.nix`, `secrets.yaml`, `hosts/<hostname>/hardware-configuration.nix` and `apps/` from your repo. It returns the whole flake: `nixosConfigurations`, the [Colmena](./glossary.md#colmena) hive, the Kubernetes render (`nixidyEnvs`), the `nix run` tools and the checks.

Three extension points, all set in your `flake.nix`:

| Option | Adds |
|---|---|
| `extraNixosModules` | NixOS modules on every node |
| `extraAppModules` | more apps, or overrides of nixlab's |
| `extraSecrets` | Kubernetes Secrets for your apps |

Upgrading nixlab is `nix flake update nixlab`. Nothing of nixlab's is copied into your repo, so there's nothing to merge.

A repo can call `lib.mkNixlab` directly instead of `mkFlake`. It then keeps its files anywhere, and still gets the `nix run` helpers from `lib.mkTools`:

```nix
# flake.nix, in outputs
apps.x86_64-linux =
  builtins.mapAttrs
    (_: tool: {
      type = "app";
      program = "${tool}/bin/${tool.name}";
    })
    (
      nixlab.lib.mkTools {
        vars = import ./homelab/vars.nix;
        # Your catalog entries, if any: the same as mkNixlab's.
        extraCatalog = ./homelab/catalog;
        paths = {
          vars = "homelab/vars.nix";
          secrets = "secrets/secrets.yaml";
          hosts = "homelab/hosts";
        };
      }
    );
```

Inside nixlab (`lib.mkNixlab`, `lib/build/mk-nixlab.nix`), your vars reach every part as an argument. Nothing imports `vars.nix` directly.

## How vars.nix flows through the system

1. **`mkNixlab`** reads `vars.nodes` to build `nixosConfigurations` and the [Colmena](https://colmena.cli.rs/) hive. Each node becomes one configuration. It uses `node.hostname` as the NixOS hostname and `node.tags` as Colmena tags for targeted deploys.

2. **`modules/nixos/base/node.nix`** looks up `vars.nodes.${hostname}` to set the `master` flag for k3s. It reaches the module as the argument `nodeVars`, which the disk layout also reads.

3. **`modules/vars/derived.nix`** derives the Kubernetes-side settings from it: [namespaces](./glossary.md#namespace), IP pools, TLS issuers, `gitRepository`, which built-in apps are on. Every [nixidy](./glossary.md#nixidy) module reads those settings. CI renders the nixidy environment (`.#homelab`) into `renderedBranch`, which Argo CD (or Flux) syncs.

```mermaid
graph LR
    V["vars.nix"]
    F["mkFlake / mkNixlab\nnixosConfigurations\ncolmena"]
    N["base/node.nix\nk3s.master"]
    K["vars/derived.nix\nnixidy modules"]
    R["CI render\n→ renderedBranch"]
    A["Argo CD or Flux\nin the cluster"]

    V --> F
    V --> N
    V --> K
    F --> N
    K --> R
    R --> A
```

Nothing else needs to be edited to configure the cluster. `vars.nix` is the single source of truth.

## Disk layout and impermanence

Each node's disk is partitioned with [Disko](https://github.com/nix-community/disko):

```
/dev/sdX (GPT)
├── boot   (1 MiB, BIOS boot)
├── ESP    (500 MiB, vfat, /boot)
└── root   (remainder, LVM PV)
    └── root_vg / root (LVM LV)
        └── btrfs
            ├── subvol /root     → /          (wiped on every boot)
            ├── subvol /persist  → /persist   (survives reboots)
            └── subvol /nix      → /nix       (Nix store, survives reboots)
```

During early boot, a systemd initrd service (`rollback`) runs before `/` is mounted:

1. Mounts the raw btrfs volume.
2. Renames the current `/root` subvolume to `/old_roots/<timestamp>`.
3. Creates a fresh empty `/root` subvolume.
4. Deletes `old_roots` entries older than 30 days.
5. Unmounts and lets the normal boot continue.

The result: every boot starts from a clean slate. Files written to `/` during a session vanish on the next reboot.

### What persists

The [impermanence](https://github.com/nix-community/impermanence) module (`modules/nixos/base/impermanence/default.nix`) bind-mounts selected paths from `/persist` into the fresh `/`:

| Paths | What |
|---|---|
| `/etc/nixos`, `/var/log`, `/var/lib/nixos`, `/var/lib/systemd` | NixOS and systemd state |
| `/etc/NetworkManager/system-connections`, `/var/lib/NetworkManager` | network config |
| `/var/lib/kubelet`, `/var/lib/rancher/k3s`, `/etc/rancher` | k3s state |
| `/var/lib/longhorn`, `/var/lib/csi`, `/var/lib/docker`, `/var/lib/containers` | storage |
| `/etc/machine-id`, `/etc/adjtime` | stable machine identity |
| `/persist/etc/ssh/ssh_host_ed25519_key`, `ssh_host_rsa_key` | SSH host keys, so fingerprints don't change across reboots |
| `~/Code`, `~/Documents`, `~/.ssh`, `~/.gnupg`, `~/.config`, `~/.local`, `~/.config/sops` | user home directories, per user |
| `/persist/etc/sops-nix/keys.txt` | the [age](https://github.com/FiloSottile/age) private key that decrypts `secrets.yaml` |

The `openssh` service reads the SSH host keys from those persisted paths directly.

## k3s module

`modules/nixos/cluster/k3s.nix` configures k3s based on `node.master`:

- **Master** (`master = true`) runs as `server`. It disables k3s' own Traefik (`--disable=traefik`, since nixlab deploys its own gateway), and disables `servicelb` when MetalLB or Cilium gives Services their addresses, and `local-storage` when Longhorn is on. The first master — the one with `clusterInit = true`, or else the first by hostname — adds `--cluster-init` and starts etcd. With `profile = "single"` it keeps k3s' own SQLite instead. It writes the admin kubeconfig to `/etc/rancher/k3s/k3s.yaml` with mode `0640` and group `wheel`, so your user can run `kubectl` without `sudo` while other local users and services can't. A world-readable admin kubeconfig would be cluster-admin for anything on the box.
- **Agent** (`master = false`) runs as `agent`. Every other node — agents, and any other masters — joins through the first master, at a URL `vars.nodes` derives at build time: `serverAddr = "https://<its address, else its hostname>:6443"`. No manual IP configuration is needed.

Both roles use `config.sops.secrets.k3s_token.path` as the token file, and run `openiscsi` (required by Longhorn).

The NixOS firewall is **on**, and allows only what the cluster needs from the LAN:

| Port | What |
|---|---|
| 22 | SSH |
| 6443 | the Kubernetes API |
| 10250 | the kubelet |
| 8472/UDP | the pod network's VXLAN tunnel (flannel or Cilium) |
| 7946 TCP/UDP | MetalLB's memberlist (with flannel) |
| 4240, 4244 | Cilium's health checks and Hubble |
| the NodePort range | NodePort Services |

With `lan.restrictClusterPorts`, every port but SSH answers `lan.subnet` only. The pod network's interfaces are trusted (`cni0` and `flannel.1`, or Cilium's), and reverse-path filtering is loose there. LoadBalancer and NodePort traffic is DNATed to pods before the input chain, so the input rules never filter it. With `lan.restrictClusterPorts`, a forward rule keeps that traffic to `lan.subnet` and the pod network instead. With MetalLB or Cilium, nixlab's own LoadBalancer Services have no NodePorts to restrict. etcd (2379/2380) opens only between masters, and with a single master it's used only locally.

SSH is **keys-only**: `PasswordAuthentication = false` and `PermitRootLogin = "no"`. The cluster user has passwordless sudo, so a password login would hand a guessed or phished password root on the cluster.

## Kubernetes deployment (GitOps)

Kubernetes resources are described in Nix with [nixidy](https://nixidy.dev), and deployed by [Argo CD](https://argo-cd.readthedocs.io/) (or Flux).

1. Each file under `modules/k8s/platform/` (the platform) and `apps/` (your apps, picked up automatically) is a nixidy module. It defines one or more `applications.<name>`: Helm charts through `helm.releases` (charts pinned in nixlab's `pins/default.nix`, and yours), or plain resources through `yamls = map builtins.toJSON [ ... ]`. Both are checked against the Kubernetes schemas at render time.
2. On every push to `main` that touches them, the **Render k8s manifests** workflow builds `.#homelab` and commits the YAML to `renderedBranch`. `apps/` holds the Argo CD Applications. Every other directory is one app.
3. Argo CD (itself an app, `argocd`) syncs everything from that branch, through an app-of-apps (`apps`). On a fresh cluster, the master's `argocd-bootstrap` unit installs Argo CD and that parent app once, from the same render.

With `gitops.engine = "flux"`, Flux deploys them instead: see [Flux instead of Argo CD](#flux-instead-of-argo-cd). With `gitops.enable = false` there's no GitOps controller at all, and the master hands every app's manifests to k3s' auto-deploy directory instead.

To install Argo CD yourself instead, or into an existing cluster, set `modules.k8s.bootstrap = false` and apply `argocd/` from the [rendered branch](./glossary.md#rendered-branch), plus the output of `nix run github:arnarg/nixidy/v0.23.1 -- bootstrap .#homelab`.

`modules/k8s/nixidy.nix` sets these defaults:

- Every app **auto-syncs, self-heals and prunes**. Removing a resource from Nix deletes it from the cluster. Manual `kubectl` edits are reverted.
- **An app no longer rendered** — turned off in `vars.nix`, or its file removed — goes with what it deployed, not only its Application. Every Application has Argo CD's background finalizer.
- **Longhorn doesn't auto-sync.** A push reaches storage only as a safe step: one minor version at a time, with every volume healthy. The master's `nixlab-longhorn-update` checks that before syncing it (`storage.longhorn.autoUpdate`, see [Longhorn upgrades](./services.md#longhorn-upgrades)). Its chart's uninstall Job is filtered out of the render, and it opts out of the finalizer, so turning Longhorn off leaves it in place.
- **PersistentVolumeClaims, CRDs, Namespaces and the Gateway** carry `Prune=false,Delete=false`. Argo CD never deletes storage, a CRD (which would delete every resource of that kind), a namespace or the Gateway, whether by pruning or with its app. The Gateway API's admission policy carries the same protection, since it stays with its CRDs.
- `syncWave` orders the apps: storage and MetalLB first (0), then MetalLB's config and the gateway (1), the DNS server and cert-manager (2), DNS records and issuers (3), and the VPN and apps last (4).

### Flux instead of Argo CD

With `gitops.engine = "flux"`, [Flux](https://fluxcd.io/) deploys the same render instead (`modules/k8s/backends/gitops/flux/`). The app directories don't change. Next to them, `flux-apps/` takes the place of `apps/`:

- a `GitRepository` (`nixlab`) for the rendered branch, checked every 3 minutes, and one `Kustomization` per app (`path: ./<app>`), which prunes and re-applies every 10 minutes, reverting manual `kubectl` edits
- the root `Kustomization` (`apps`, `./flux-apps`), which keeps all of that, itself included, in sync with git
- the apps' namespaces: Argo CD creates them as it syncs, Flux doesn't

The Argo CD defaults translate like this:

| Argo CD | Flux |
|---|---|
| `syncWave` | `dependsOn`: an app waits until every app of the wave before it is Ready (`wait: true`: rolled out, Jobs done) |
| Longhorn not auto-synced | Longhorn's Kustomization is suspended, so nothing waits for it. The master resumes it for one reconcile when a new version is a safe step (by hand: `flux resume kustomization longhorn`, then `flux suspend kustomization longhorn`) |
| `Prune=false,Delete=false` | `kustomize.toolkit.fluxcd.io/prune: disabled` on the same objects |
| Helm hooks | Flux applies every object as it is: charts' test pods are left out of the render, and Jobs are replaced when they change (`kustomize.toolkit.fluxcd.io/force`) |

On a fresh cluster, the master's `flux-bootstrap` unit installs Flux (only its source and kustomize controllers), and applies `flux-apps/` once, and Longhorn once. From then on Flux manages everything, itself included. `flux get kustomizations` on the master shows where each app is.

### Switching engines

`gitops.engine` (Argo CD or Flux) and `gitops.enable` can change on a running cluster. On the next deploy, the master's `nixlab-gitops-handover` unit removes the engine no longer in use and keeps what it deployed: Argo CD's Applications lose their finalizer first, Flux's Kustomizations stop pruning first. The new engine's bootstrap then takes over the same objects — or, without GitOps, k3s' auto-deploy directory does. Switching between Argo CD and Flux is tested in a VM, both ways (`vm-gitops-switch`).

Secrets go through git too, still encrypted. The **`nixlab-secrets`** app carries `secrets/k8s/` as it is, and Argo CD (through KSOPS) or Flux decrypts it in the cluster (see [Managing Secrets](./secrets.md#how-the-clusters-secrets-reach-it)). The only thing the host adds is the age key, once (`nixlab-age-key`).

## Choices behind one interface

Where nixlab offers alternatives, each one implements the same small interface in its own file, and the rest of the code asks the selected one instead of checking which it is:

| Choice | Setting | Where | Interface |
|---|---|---|---|
| GitOps engine | `gitops.engine` | `modules/k8s/backends/gitops/<engine>/` | its controller app, what protects objects from deletion, the master's bootstrap, its removal (switching engines), its CLI, its metrics, its alerts' prefix, where it reads the age key |
| Network stack | `network.stack` | `modules/k8s/backends/network/stacks/<stack>/` | k3s components it replaces, extra k3s flags, the app the master installs first, firewall ports and interfaces, a LoadBalancer Service at a fixed address |

The gateway (`gateway.implementation`: Traefik or Cilium's) is two plain functions, `modules/core/gateway/providers/{traefik,cilium}/`, merged by `modules/k8s/platform/core/gateway.nix` with `lib.mkMerge` instead of a second `imports` list (which could reorder a list-typed option between them); `gateway.implementation` itself is still a hand-typed enum, not yet derived from the folder.

`gateway.implementation` can be switched on a running cluster. The Gateway (protected from deletion) moves to the new class with its certificates, the old implementation's app goes, and the master frees the address Cilium's Service held (`nixlab-gateway-handover`). With Cilium, NixOS' reverse-path filter is off, because it dropped the traffic of Cilium's proxy to the pods. This is VM-tested both ways (`vm-gateway-switch`).

A test checks that every implementation provides its whole interface.

`vars.nix` itself is typed. `modules/vars/options.nix` declares every setting with its type and default — some defaults follow other settings, like `metallb` off with `profile = "single"` or Cilium. The code reads the typed settings with those defaults filled in, and the same options generate the [Settings Reference](./options/index.md).

## Core services behind one interface

The core services (DNS, the status page, monitoring, the VPN, the gateway) run on Kubernetes or natively (`kubernetes.enable`), and both runtimes stay. So that a feature isn't written twice, and the two can't drift, each core service sits behind one interface in `modules/core/<service>/`. nixlab computes what the service must do once there, from the evaluated settings and the render. Each runtime's implementation (`kubernetes.nix`, `native.nix`, next to it) only says how it gets there. The modules that deploy it stay where they are — the chart in `modules/k8s/platform/`, the NixOS service in `modules/nixos/native/` — and read the shared values. Unlike `modules/k8s/backends/`, whose choices are alternatives within Kubernetes, these implementations span both runtimes, so they live with the service, not with the render. As with the backends, a test checks that every implementation provides the whole interface, and parity tests render the same lab both ways and compare what the service is given.

DNS is the first (`modules/core/dns/`). Shared, the same on both sides:

| Value | |
|---|---|
| `routes` | the names the gateway serves and their exposure: on Kubernetes the routes' exposures plus nixlab's own pages; natively the native apps and the status page, the same list the native gateway's Caddy serves |
| `vpnHosts`, `vpnOnly` | the names served only through the VPN (apps with `exposure = "vpn"`, and single sign-on's on Kubernetes): the DNS server's own records at the VPN server's address, kept out of ExternalDNS, refused by the edge proxy |
| `records` | the records the DNS server serves itself |
| `upstreams`, `blocklists` | `upstreamDns`, and Steven Black's list |
| `vpnDns`, `server`, `adminSecret` | what VPN clients use (`vpn.dns`), the server's LAN address, its password's Secret |

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Routed names | from ExternalDNS | static, in `records` |
| Pi-hole's own names | `pihole.home`, `pihole.test`, `pihole.<domain>` | none (no web UI route) |
| Ad list | Pi-hole's own default (Steven Black's, downloaded) | nixpkgs' copy, loaded by `nixlab-pihole-blocklist` |

On Kubernetes, the gateway's address is dynamic (`gateway.address`, or `lanGatewayIp` for lan apps) and Kubernetes assigns it. So `records` holds only the VPN-only names there, and ExternalDNS watches the HTTPRoutes and writes every routed name at that address instead. Writing them as static records would change what's deployed. Natively, every route is a static record at the gateway's node, and a vpn app's is one at the VPN server. The parity test checks that the native records name exactly what ExternalDNS publishes, plus Pi-hole's own VPN-only records. `tests/unit/core-dns.nix` holds the conformance and parity checks.

DNS has a second axis: the provider (`dns.provider`), which picks the DNS server itself. An implementation is one provider on one runtime — `pihole-kubernetes`, `pihole-native`, `blocky-kubernetes`, `blocky-native`, and so on. The runtime's file (`kubernetes.nix` or `native.nix`) says where the routes, the gateway's address and the server's address come from. The provider's own file (`modules/core/dns/providers/pihole/contract.nix`, `.../blocky/contract.nix`, and so on) says whether routed names come from ExternalDNS or from the provider's own records. Everything that reads the lab's DNS — the gateway's edge proxy, ExternalDNS, the VPN's DNS, the leftover records' cleanup, the docs — reads `for`, the same whichever provider is picked.

Blocky has no ExternalDNS provider. So on Kubernetes, its `records` hold every route (at the address the gateway's Services have: `gateway.address`, or `lanGatewayIp` for lan apps on Cilium's lan Gateway) plus the VPN-only names, all in its ConfigMap. Natively it gets the same records Pi-hole does.

AdGuard Home and Technitium DNS Server work the same way as Blocky: every name comes from the render, but each keeps a web UI and query log like Pi-hole's. Technitium has no config file of its own, so its deployments converge it through its own HTTP API instead of rendering one.

A new provider is a folder in `modules/core/dns/providers/`, with its `contract.nix` (the `kubernetes` and `native` fields), an entry in `providers`, a `dns.provider` value, and `kubernetes.nix` and `native.nix` deployments that each read `for` (each a module of nixlab's top-level evaluation, contributing to `nixlab.modules.nixidy.dns` and `nixlab.modules.nixos.dns`: [Architecture Direction](./architecture-direction.md), step F). The core-dns test picks it up automatically.

The status page is the second (`modules/core/status/`). Shared, the same on both sides:

| Value | |
|---|---|
| `host`, `exposure`, `title` | `status.<domain>` (the lab's DNS names it from here natively), `statusPage.exposure`, `<domain>: status` |
| `endpoints` | the apps it monitors: each one's name, host, health path (its `healthcheck`, `/` by default) and URL, from the implementation's target |
| `gatus` | Gatus' settings, as both runtimes give them to it: an endpoint per app, checked every minute for a connection and a status below 400 (a refused or timed-out connection has status 0) |

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Runs | a webApp in the `status` namespace (`modules/k8s/apps/status-page.nix`), also with `exposure = "none"` (no route) | on the gateway's node (`gateway.node`), on localhost behind its Caddy (`modules/core/gateway/caddy`), only with a route |
| Monitors | every app's route (`nixlab.routes`: webApps, charts, native apps) at its backend Service, from inside the cluster, grouped by namespace | every native app with a host, at its node and port (localhost on the gateway's node, the same address its Caddy proxies to), grouped by app name |
| Page | header `Status` | Gatus' own header |

The targets differ by runtime: a Service, or a node and port. So the parity test (`tests/unit/core-status.nix`, the same lab pairs as DNS) compares what they lead to. Both sides check the same apps, at the same hosts and health paths, with the same checks: every Kubernetes target is a Service of the app's, at one of its ports, and a native app's target is the node and port the native page checks. The grouping, order and header still differ between the runtimes, as before, since making them the same would change what's deployed. There is no alerting on the page. Alerts are monitoring's.

Monitoring is the third (`modules/core/monitoring/`). The rules and Alertmanager's configuration are plain data next to it (`rules.nix`, `rules-essential.nix`, `alertmanager.nix`), which `tests/promtool/` tests as they are. Shared, the same on both sides:

| Value | |
|---|---|
| `alertmanager` | the routes (the `Watchdog` to the dead man's switch, or nowhere), the receivers (`monitoring.alerts`: Telegram, Discord, email, webhook, ntfy), the inhibitions, and the notification Secret's keys they read |
| `sharedGroups` | the alert groups both runtimes load, decided by `runtimesOf` for every group in `rules.nix` |
| `exporters` | node-exporter (systemd and textfile collectors) and smartctl_exporter, on every node, with nixlab's textfile metrics in `/var/lib/nixlab-metrics` |
| `targets` | every node's exporters, as logical scrape targets |
| `apps` | the native apps whose health (`nixlab_native_app_up`) reaches their node's node-exporter |
| `retention` | how long Prometheus keeps samples |
| `secretName` | the notification Secret (natively, the same SOPS file) |

`runtimesOf` loads the disks', the nightly upgrades' and the native apps' groups on both runtimes. Backups, Longhorn, certificates, GitOps and the runtime switch need Kubernetes, so their groups load there only.

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Runs | the monitoring namespace's charts (`modules/k8s/platform/core/monitoring.nix`): the light flavor's prometheus chart, or kube-prometheus-stack | Prometheus and Alertmanager on `monitoring.node` (`modules/core/monitoring/prometheus`), the exporters on every node |
| Its own rules | its flavor's own rules, plus the GitOps controller in use's alerts | `nixlab.nodes`: `NodeDown`, `NodeFilesystemAlmostFull`, the essentials' `NodeSystemdUnitFailed`, its `Watchdog` |
| Secrets | the Secret, mounted at `/etc/alertmanager/secrets/alertmanager-notifications/` | systemd credentials |
| Scrapes a node | node-exporter as a DaemonSet (the host's root at `/host/root`), smartctl at each Kubernetes node's address | each node's address (localhost on its own) |

The light flavor's own rules are its essentials, including `ScrapeJobMissing` over its scrape jobs. The full flavor's own rules are the chart's, but with nixlab's own `KubeJobFailed` in place of the chart's.

The parity test (`tests/unit/core-monitoring.nix`, the same lab pairs as DNS, with every channel on) checks that both sides give Alertmanager the same routes, receivers and inhibitions (only the secret files' directory differs), load the shared groups identically and the Kubernetes-only ones only on Kubernetes, and scrape every node's node-exporter and smartctl exporter, with the textfile metrics. The runtimes' own rules still differ, as before — natively, `NodeFilesystemAlmostFull` and the `Watchdog`'s summary are its own. Making them the same would change what's deployed.

The VPN is the fourth (`modules/core/vpn/`). Shared, the same on both sides:

| Value | |
|---|---|
| `users` | the enabled users (`wireguardUsers`), by name: address, group and its `allowedNetworks`, their public key's reference (`wireguard-secrets`, natively the same SOPS file), and the identity single sign-on vouches for (`ssoUser`, default their name) |
| `peers` | the server's peers, each at its address (`/32`) |
| `firewall` | the per-peer rules as data: everything, for admins; only DNS (`vpn.dns`, UDP and TCP) and its group's networks, for every other peer |
| `rules` | those rules as iptables commands, rendered by one function (`iptables`) |
| `chain` | their chain, `NIXLAB-WG-PEERS`. `FORWARD` jumps to it first for everything in from `wg0`. It accepts replies, admins and each peer's allowed traffic, and drops everything else |
| `clients` | each user's client config: address, DNS, AllowedIPs, the endpoint. `clientConfig` writes it, and so does `nixlab add-wg-user` |
| `sites` | the VPN-only sites (`exposure = "vpn"`): host, upstream, `vpnGroups`, and the addresses each one lets in |

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Runs | a [pod](./glossary.md#pod) in `wireguard-system` (`modules/k8s/platform/vpn/`): `wg0.conf` from a template its init container fills in with the keys present | `wg0` on `vpn.node` (`modules/core/vpn/wireguard`), from a sops template |
| Per-peer chain | in the pod's own `FORWARD` (its network namespace) | in the node's `FORWARD` (iptables-nft, beside the NixOS firewall's nftables table), plus the gateway's ports on the same node, per peer, in the NixOS firewall's input rules |
| VPN-only sites | the pod's Caddy, each site with its own certificate, proxying to the app's Service | the gateway's Caddy on the same node, proxying to the app's node |
| Single sign-on | Dex in the pod, behind its Caddy, which vouches for each user by address | none |

The pod's own module is split by concern:

| File | What |
|---|---|
| `default.nix` | the ConfigMap, the [Deployment](./glossary.md#deployment), the Services, single sign-on's clients |
| `wireguard.nix` | the server config, the init container, the client configs |
| `firewall.nix` | the server's iptables: forwarding, NAT, the per-peer chain |
| `caddy.nix` | the VPN-only sites, the certificates, the watcher that restarts Caddy on a renewal, the filter that leaves out a site whose certificate isn't there yet |

Single sign-on itself isn't one of the pod's own files. `default.nix` asks `modules/core/sso/` for the selected provider's `kubernetesModule` instead, the same shape as a core service's `for`, but with only a Kubernetes implementation so far: `sso.provider` picks the provider (Dex today, the only one on `main`), and a new one is a folder in `modules/core/sso/providers/` with its own `contract.nix` and `kubernetes.nix`. That module gives the pod Dex itself, Caddy's `auth.<domain>` site, and the in-cluster route to it.

The parity test (`tests/unit/core-vpn.nix`: a lab with users in every kind of group and a VPN-only app for one group, and the catalog lab, each natively and on Kubernetes) checks that both sides have the same peers, the same rules (as data, and as the same iptables lines in the same chain, jumped to first from `FORWARD`), the same client configs and VPN-only sites, and that each side's config runs exactly the shared rules. VPN clients' DNS server is the lab's DNS server address, which differs by runtime.

The gateway is the fifth and last (`modules/core/gateway/`). Shared, the same on both sides:

| Value | |
|---|---|
| `routes` | the routes as data, one per host: the app, its logical upstream (a Service's or a native app's name and port), the exposure level, `vpnGroups`, response headers, whether it's behind the login (Kubernetes only), whether it's one of nixlab's own pages (Kubernetes only), and `sources` (who it lets in) |
| `lanSources` | what `exposure = "lan"` lets in: your LAN and the VPN's subnet on both sides (`sharedRanges`), plus where the runtime's own callers come from |
| `hosts` | the names the gateway serves, lan and public |
| `vpnHosts` | the VPN-only names: refused by the edge proxy, kept out of ExternalDNS |
| `publicHosts` | the public names |
| `tls` | the TLS mode: Let's Encrypt over Cloudflare's DNS (`cloudflare.enable`), the lab's internal CA, or none (Kubernetes without cert-manager) |
| `redirect` | plain HTTP redirects to HTTPS with TLS |
| `ddns` | the records DDNS keeps at your public IP (`lib/network/ddns.nix`): the VPN's endpoint, the catalog's Signal and Telegram proxies, every public host in the zone it's under, your `cloudflare.ddns.records` |
| `edge` | the edge domains (`domain` and `edge.domains`: an app under one is public by default, and its record goes in that zone), the edge proxy and its TCP ports |

The lab's DNS and the VPN's sites both read their routes from `routes`.

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Runs | Traefik or Cilium's gateway (`modules/k8s/platform/core/gateway.nix`): one Gateway, an HTTPS listener and a cert-manager certificate per host, an HTTPRoute per app (`lib/apps/common.nix` `exposeRoute`, which registers each route's entry), the `https-redirect` route | Caddy on `gateway.node` (`modules/core/gateway/caddy`): a site per route, `security.acme` or Caddy's internal CA, Caddy's own redirect |
| Routes | every exposure entry but `none`, nixlab's own pages included (a vpn one is served by the VPN pod's Caddy instead) | every native app with a host and a route, then the status page (a vpn one is a site at the VPN server's address on the same node) |
| lan | `lanSources` plus the pod network (VPN users arrive masqueraded to the WireGuard pod, in-cluster callers from it), through an ipAllowList middleware (Traefik) or on the lan Gateway's Service (Cilium) | `lanSources` plus the machine itself, in each site's matcher. lan sites refuse the VPN's other peers at the VPN address |
| Upstream | the route's Service (`http://<service>.<namespace>.svc.cluster.local:<port>`) | the app's node and port (localhost on the gateway's own) |
| Edge proxy | HAProxy (`edge.nix`): SNI routing of the edge domains, `edge.tcp` | none |

The parity test (`tests/unit/core-gateway.nix`: a lab with lan apps on two machines, a public one, one under an edge domain with a response header, a VPN-only one for one group and the status page, and the catalog lab without Cloudflare, each natively and on Kubernetes) checks several things:

- Both sides serve the same hosts, at the same exposure levels, to the same sources, with the same public records, edge domains and TLS mode.
- Each side's rendered config holds exactly the shared routes: Kubernetes' HTTPRoutes (each to its upstream, a lan one through an allow-list of the lan sources, on its host's listener with the TLS mode's issuer) and Caddy's sites (each proxying to its target, letting in its sources, with its headers and certificate).
- The login (`auth = true`) guards exactly the same hosts on both sides — Traefik's forward-auth middleware, Caddy's `forward_auth` after the site's allow-list — with the same login at `login.<domain>`, letting in the same emails (`auth.allowedEmails`) from the same provider. Route rules (`routeRules`) are read once for both (`modules/core/gateway/rules.nix`), and natively Caddy refuses what it can't serve exactly.

Some differences stay, as before, since making them the same would change what's deployed: `routeRules` with `auth = true` is refused on native apps for now, and so is the edge proxy. Kubernetes also serves nixlab's own pages (Pi-hole's, Grafana's) and the DNS server's LAN names over plain HTTP, and each runtime lists the lan sources in its own order.

With the gateway, every core service follows the same pattern:

1. `modules/core/<service>/default.nix` declares the interface: the names each implementation provides.
2. It picks the implementation by `kubernetes.enable` (`selected`), and puts the shared values together in `for { derived, nixidy, userVars }`.
3. `kubernetes.nix` and `native.nix` say only what differs.
4. The deploying modules in `modules/k8s/` and `modules/nixos/native/` read `for`.
5. `tests/unit/core-<service>.nix` checks conformance, and renders lab pairs both ways for parity.

A new feature of a core service goes into `for` once, and both runtimes get it.

## SOPS secrets

The nodes' secrets live in `secrets.yaml`, encrypted with [SOPS](https://github.com/getsops/sops) + age. The key file location on running nodes is `/persist/etc/sops-nix/keys.txt`. [sops-nix](https://github.com/Mic92/sops-nix) decrypts secrets at activation time.

`modules/nixos/base/sops/default.nix` declares every secret the nodes need and maps it to a file path that NixOS services can read.

The cluster's own secrets are one encrypted Kubernetes Secret manifest each, in `secrets/k8s/`. The GitOps controller decrypts them in the cluster, or, without one, the master does. `modules/k8s/secrets.nix` and `modules/k8s/secret-values.nix` say which Secrets exist and where each value comes from, and `nixlab secrets` manages the files. Decrypted values never go through git, CI or the render.

## Security model

One past weakness, fixed: labs set up before [the cluster's key](./secrets.md#the-clusters-key) existed gave the cluster the nodes' key, so it could also decrypt the nodes' secrets. New labs separate the two, and `nixlab doctor --fix` moves an older lab over.

- **Apps with your data are VPN-only by default** (the catalog's Nextcloud and Vaultwarden, `exposure = "vpn"`). They get no route through the gateway. Their hosts resolve, in the lab's DNS server, to `10.0.100.1` — the VPN proxy, unreachable without the VPN — with no public record.
- **Single sign-on can't be forged.** Caddy maps the client's VPN address to a VPN user, and vouches for it to Dex (today's provider, reachable only from Caddy), stripping any identity header a client sends. WireGuard ties every key to one VPN address, so a peer can't pose as another.
- **VPN peers get only what their group allows.** Non-admin peers may reach the lab's DNS server, the VPN proxy, and their group's `allowedNetworks`. Everything else is dropped by the WireGuard server.
- **The DNS server is LAN-only.** Where it has a web UI — Pi-hole, AdGuard Home, Technitium DNS Server — it also has its own password, generated the same way as every other secret. Blocky has no web UI to protect.
- **The gateway ignores client-supplied `X-Forwarded-For`.** Traefik trusts forwarded headers from nobody, so clients can't spoof their IP. Behind the edge proxy it takes the address from the PROXY protocol instead, and a NetworkPolicy lets only HAProxy reach its listeners, so no other pod can claim an address.
- **Apps are isolated from each other.** Each app's namespace lets in only its own pods, the gateway, the VPN's Caddy (vpn apps), the status page, monitoring, the apps its `allowFrom` names and those whose `calls` name it, and whatever the render shows must get in (webhooks, LoadBalancer Services with externalTrafficPolicy Cluster, edge.tcp targets). These are all NetworkPolicies: see [Isolation](./adding-charts.md#apps-are-isolated-from-each-other). So a compromised app can't reach your other apps or their databases. Outgoing traffic isn't restricted yet.
- **Secret files on the nodes are `0400 root`**, except the two the cluster user needs: the k3s token (`0400`) and its SSH key (`0600`).
