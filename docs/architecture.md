# Architecture

> **The short version** is [How It Works](./how-it-works.md). This page is the full picture.

## Cluster topology

nixlab runs a [k3s](https://k3s.io/) cluster where nodes are divided into masters (one, or three for high availability) and any number of workers. Masters run the k3s server and etcd, and give the cluster the age key that decrypts its secrets; Kubernetes schedules workloads across all nodes. Workers run k3s agent and contribute CPU, RAM, and disk (via Longhorn) to the cluster. Workloads are deployed by Argo CD (or Flux) from manifests that CI renders into a branch of your repo.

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

nixlab is a library flake. Your deployment is a separate, small repo (made with `nix flake init -t github:thatbagu/nixlab/v0.38.2`) whose `flake.nix` is one call:

```nix
# flake.nix
inputs.nixlab.url = "github:thatbagu/nixlab/v0.38.2";
outputs = { nixlab, ... }: nixlab.lib.mkFlake { src = ./.; };
```

`mkFlake` reads `vars.nix`, `secrets.yaml`, `hosts/<hostname>/hardware-configuration.nix` and `apps/` from your repo and returns the whole flake: `nixosConfigurations`, the Colmena hive, the Kubernetes render (`nixidyEnvs`), the `nix run` tools and checks. Extension points, all in your `flake.nix`: `extraNixosModules` (NixOS on every node), `extraAppModules` (more apps, or overrides of nixlab's), `extraSecrets` (Kubernetes Secrets for your apps). Upgrading nixlab is `nix flake update nixlab`; nothing of nixlab's is copied into your repo, so there's nothing to merge.

A repo that calls `lib.mkNixlab` directly (instead of `mkFlake`) can keep its files anywhere and still get the `nix run` helpers from `lib.mkTools`:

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

Inside nixlab (`lib.mkNixlab`, `lib/build/mk-nixlab.nix`), your vars reach every part as an argument, never by importing a file:

## How vars.nix flows through the system

1. **`mkNixlab`** reads `vars.nodes` to build `nixosConfigurations` and the [Colmena](https://colmena.cli.rs/) hive. Each node becomes one configuration, using `node.hostname` as the NixOS hostname and `node.tags` as Colmena tags for targeted deploys.

2. **`modules/nixos/base/node.nix`** looks up `vars.nodes.${hostname}` (the module argument `nodeVars`, which the disk layout also reads) to set the `master` flag for k3s.

3. **`modules/vars/derived.nix`** derives the Kubernetes-side settings (namespaces, IP pools, TLS issuers, `gitRepository`, which built-in apps are on) from it. Every [nixidy](https://nixidy.dev) module reads those. CI renders the nixidy environment (`.#homelab`) into `renderedBranch`, which Argo CD (or Flux) syncs.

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

**System state:**
- `/etc/nixos`, `/var/log`, `/var/lib/nixos`, `/var/lib/systemd` - NixOS and systemd state
- `/etc/NetworkManager/system-connections`, `/var/lib/NetworkManager` - network config
- `/var/lib/kubelet`, `/var/lib/rancher/k3s`, `/etc/rancher` - k3s state
- `/var/lib/longhorn`, `/var/lib/csi`, `/var/lib/docker`, `/var/lib/containers` - storage
- `/etc/machine-id`, `/etc/adjtime` - stable machine identity

**SSH host keys** live at `/persist/etc/ssh/ssh_host_ed25519_key` and `ssh_host_rsa_key`. The `openssh` service is configured to use those paths so host key fingerprints don't change across reboots.

**User home directories:** `~/Code`, `~/Documents`, `~/.ssh`, `~/.gnupg`, `~/.config`, `~/.local` and `~/.config/sops` are persisted per-user.

**SOPS age key:** `/persist/etc/sops-nix/keys.txt` - the [age](https://github.com/FiloSottile/age) private key used to decrypt `secrets.yaml`.

## k3s module

`modules/nixos/cluster/k3s.nix` configures k3s based on `node.master`:

- **Master** (`master = true`): runs as `server`, with `--disable=traefik` (nixlab deploys its own gateway), `--disable=servicelb` when MetalLB or Cilium gives services their addresses, and `--disable=local-storage` when Longhorn is on. The first master (the one with `clusterInit = true`, else the first by hostname) adds `--cluster-init` and starts etcd; with `profile = "single"` it keeps k3s' SQLite instead. Writes the admin kubeconfig to `/etc/rancher/k3s/k3s.yaml` with mode `0640`, group `wheel`: your user can run `kubectl` without sudo, other local users and services can't (a world-readable admin kubeconfig is cluster-admin for anything on the box).
- **Agent** (`master = false`): runs as `agent`. Every node but the first master (agents and other masters) joins through the first master, at a URL derived from `vars.nodes` at build time: `serverAddr = "https://<its address, else its hostname>:6443"`. No manual IP configuration needed.

Both roles use `config.sops.secrets.k3s_token.path` as the token file and run `openiscsi` (required by Longhorn).

The NixOS firewall is **on** and allows only what the cluster needs from the LAN: SSH (22), the Kubernetes API (6443), the kubelet (10250), the network stack's ports (flannel: VXLAN 8472/UDP and MetalLB memberlist 7946 TCP/UDP; Cilium: VXLAN 8472/UDP, health checks 4240, Hubble 4244) and the NodePort range. With `lan.restrictClusterPorts`, those (all but SSH) answer `lan.subnet` only. The pod network's interfaces are trusted (`cni0` and `flannel.1`, or Cilium's) and reverse-path filtering is loose. LoadBalancer and NodePort traffic is DNATed to pods before the input chain, so the input rules don't filter it; with `lan.restrictClusterPorts`, a forward rule keeps NodePorts to `lan.subnet` and the pod network, and with MetalLB or Cilium nixlab's own LoadBalancer Services have no NodePorts. etcd (2379/2380) opens only between several masters; with one, it is only used locally.

SSH is **keys-only** (`PasswordAuthentication = false`, `PermitRootLogin = "no"`): the cluster user has passwordless sudo, so a password login would make a guessed or phished password root on the cluster.

## Kubernetes deployment (GitOps)

Kubernetes resources are described in Nix with [nixidy](https://nixidy.dev) and
deployed by [Argo CD](https://argo-cd.readthedocs.io/) (or Flux):

1. Each file under `modules/k8s/platform/` (the platform) and `apps/`
   (your apps, picked up automatically) is a nixidy module that
   defines one or more `applications.<name>`: Helm charts via
   `helm.releases` (charts pinned in nixlab's `pins/default.nix` and yours),
   plain resources via `yamls = map builtins.toJSON [ ... ]`. Both are checked
   against the Kubernetes schemas at render time.
2. On every push to `main` that touches them, the **Render k8s manifests**
   workflow builds `.#homelab` and commits the YAML to `renderedBranch`
   (`apps/` holds the Argo CD Applications, every other directory is one app).
3. Argo CD (itself an app, `argocd`) syncs everything from that branch through
   an app-of-apps (`apps`). On a fresh cluster the master's `argocd-bootstrap`
   unit installs Argo CD and that parent app once, from the same render.
   (With `gitops.engine = "flux"`, Flux deploys them: see [Flux instead of Argo CD](#flux-instead-of-argo-cd).
   With `gitops.enable = false` there's no GitOps controller: the master hands every app's manifests to k3s' auto-deploy directory instead.)

To install Argo CD yourself instead (or into an existing cluster), set
`modules.k8s.bootstrap = false` and apply `argocd/` from the rendered branch
plus the output of `nix run github:arnarg/nixidy/v0.23.1 -- bootstrap .#homelab`.

Defaults set in `modules/k8s/nixidy.nix`:

- Every app **auto-syncs, self-heals and prunes**. Removing a resource from Nix
  deletes it from the cluster; manual `kubectl` edits are reverted.
- **An app no longer rendered** (turned off in `vars.nix`, its file removed)
  goes with what it deployed, not only its Application: each Application has
  Argo CD's background finalizer.
- **Longhorn doesn't auto-sync**: a push reaches storage only as a safe step
  (one minor version at a time, every volume healthy), which the master's
  `nixlab-longhorn-update` checks before syncing it (`longhorn.autoUpdate`;
  [Longhorn upgrades](./services.md#longhorn-upgrades)). Its chart's
  uninstall Job is filtered out of the render. It opts out of the finalizer:
  turning Longhorn off leaves it in place.
- **PersistentVolumeClaims, CRDs, Namespaces and the Gateway** carry
  `Prune=false,Delete=false`: Argo CD never deletes storage, a CRD (which
  would delete every resource of that kind), a namespace or the Gateway, by
  pruning or with its app. So does the Gateway API's admission policy,
  which stays with its CRDs.
- `syncWave` orders the apps: storage and MetalLB (0), MetalLB config (1),
  the gateway (1), Pi-hole/cert-manager (2), DNS and issuers (3), VPN and apps (4).

### Flux instead of Argo CD

With `gitops.engine = "flux"`, [Flux](https://fluxcd.io/) deploys the same
render instead (`modules/k8s/backends/gitops/flux/`). The app directories don't change; next
to them, `flux-apps/` takes the place of `apps/`:

- a `GitRepository` (`nixlab`) for the rendered branch, checked every 3
  minutes, and one `Kustomization` per app (`path: ./<app>`), which prunes and
  re-applies every 10 minutes (reverting manual `kubectl` edits);
- the root `Kustomization` (`apps`, `./flux-apps`), which keeps all of that,
  itself included, in sync with git;
- the apps' namespaces (Argo CD creates them as it syncs, Flux doesn't).

The Argo CD defaults translate:

| Argo CD | Flux |
|---|---|
| `syncWave` | `dependsOn`: an app waits until every app of the wave before it is Ready (`wait: true`: rolled out, Jobs done) |
| Longhorn not auto-synced | Longhorn's Kustomization is suspended (nothing waits for it); the master resumes it for one reconcile when a new version is a safe step (by hand: `flux resume kustomization longhorn`, `flux suspend kustomization longhorn` afterwards) |
| `Prune=false,Delete=false` | `kustomize.toolkit.fluxcd.io/prune: disabled` on the same objects |
| Helm hooks | Flux applies every object as it is: charts' test pods are left out of the render, and Jobs are replaced when they change (`kustomize.toolkit.fluxcd.io/force`) |

On a fresh cluster the master's `flux-bootstrap` unit installs Flux (only its
source and kustomize controllers) and applies `flux-apps/` once, and Longhorn
once; from then on Flux manages everything, itself too. `flux get
kustomizations` on the master shows where each app is.

### Switching engines

`gitops.engine` (Argo CD or Flux) and `gitops.enable` can change on a running
cluster. On the next deploy the master's `nixlab-gitops-handover` unit removes
the engine no longer in use and keeps what it deployed: Argo CD's Applications
lose their finalizer first, Flux's Kustomizations stop pruning first. Then the
new engine's bootstrap (or, without GitOps, k3s' auto-deploy directory) takes
over the same objects. Switching between Argo CD and Flux is tested in a VM, both ways (`vm-gitops-switch`).

Secrets go through git too, still encrypted: the **`nixlab-secrets`** app
carries `secrets/k8s/` as it is, and Argo CD (KSOPS) or Flux decrypts it in
the cluster (see [Managing Secrets](./secrets.md#how-the-clusters-secrets-reach-it)).
The only thing the host adds is the age key, once (`nixlab-age-key`).

## Choices behind one interface

Where nixlab offers alternatives, each one implements the same small interface in its own file, and the rest of the code asks the selected one instead of checking which it is:

| Choice | Setting | Where | Interface |
|---|---|---|---|
| GitOps engine | `gitops.engine` | `modules/k8s/backends/gitops/<engine>/` | its controller app, what protects objects from deletion, the master's bootstrap, its removal (switching engines), its CLI, its metrics, its alerts' prefix, where it reads the age key |
| Network stack | `network.stack` | `modules/k8s/backends/network/stacks/<stack>/` | k3s components it replaces, extra k3s flags, the app the master installs first, firewall ports and interfaces, a LoadBalancer Service at a fixed address |

The gateway (`ingress.implementation`: Traefik or Cilium's) is two cases in `modules/k8s/platform/core/gateway.nix` instead.

`ingress.implementation` can be switched on a running cluster: the Gateway (protected) moves to the new class with its certificates, the old implementation's app goes, and the master frees the address Cilium's Service held (`nixlab-gateway-handover`). With Cilium, NixOS' reverse-path filter is off: it dropped the traffic of Cilium's proxy to the pods. VM-tested both ways (`vm-gateway-switch`).

A test checks that every implementation provides its whole interface. `vars.nix` itself is typed: `modules/vars/options.nix` declares every setting with its type and default (some defaults follow other settings, like `metallb` off with `profile = "single"` or Cilium), the code reads the typed settings with those defaults filled in, and the same options generate the [Settings Reference](./options/index.md).

## Core services behind one interface

The core services (DNS, the status page, monitoring, the VPN, the gateway) run on Kubernetes or natively (`kubernetes.enable`), and both runtimes stay. So that a feature isn't written twice and the two can't drift, each core service sits behind one interface in `modules/core/<service>/`: what the service must do is computed once there, from the evaluated settings and the render, and each runtime's implementation (`kubernetes.nix`, `native.nix` next to it) only says how it gets there. The modules that deploy it stay where they are (the chart in `modules/k8s/platform/`, the NixOS service in `modules/nixos/native/`) and read the shared values. Unlike `modules/k8s/backends/`, whose choices are alternatives within Kubernetes, these implementations span both runtimes, so they live with the service, not with the render. As with the backends, a test checks that every implementation provides the whole interface, and parity tests render the same lab both ways and compare what the service is given.

DNS is the first (`modules/core/dns/`). Shared, the same on both sides:

| Value | |
|---|---|
| `routes` | the names the gateway serves and their exposure (on Kubernetes the routes' exposures, plus nixlab's own pages; natively the native apps and the status page, the same list the native gateway's Caddy serves) |
| `vpnHosts`, `vpnOnly` | the names served only through the VPN (apps with `exposure = "vpn"`, and single sign-on's on Kubernetes): Pi-hole's own records at the VPN server's address, kept out of ExternalDNS, refused by the edge proxy |
| `records` | the records Pi-hole serves itself |
| `upstreams`, `blocklists` | `upstreamDns`; Steven Black's list |
| `vpnDns`, `server`, `adminSecret` | what VPN clients use (`vpn.dns`), Pi-hole's LAN address, its password's Secret |

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Routed names | ExternalDNS watches the HTTPRoutes and writes each name at the address Kubernetes gives the gateway (`nginxIp`, or `lanGatewayIp` for lan apps): dynamic, so `records` holds only the VPN-only names | every route is a static record (`records`) at the gateway's node, a vpn app's at the VPN server |
| Pi-hole's own names | `pihole.home`, `pihole.test`, `pihole.<domain>` (its web UI) | none (no web UI route) |
| Ad list | Pi-hole's own default (Steven Black's, downloaded) | nixpkgs' copy, loaded by `nixlab-pihole-blocklist` |

The routed records stay with ExternalDNS on Kubernetes because their address is the gateway's, which Kubernetes assigns (and differs for lan apps with a LAN gateway); writing them as static records would change what's deployed. The parity test instead checks that the native records name exactly what ExternalDNS publishes plus Pi-hole's own VPN-only records. `tests/unit/core-dns.nix` holds the conformance and parity checks.

DNS has a second axis, the provider (`dns.provider`): which DNS server it is. An implementation is one provider on one runtime (`pihole-kubernetes`, `pihole-native`, `blocky-kubernetes`, `blocky-native`): the runtime's file (`kubernetes.nix`, `native.nix`: where the routes, the gateway's address and the server's address come from) under the provider's (`modules/core/dns/providers/pihole/contract.nix`, `.../blocky/contract.nix`: whether routed names come from ExternalDNS, its own names). Everything that reads the lab's DNS (the gateway's edge proxy, ExternalDNS, the VPN's DNS, the leftovers' record cleanup, the docs) reads `for`, the same whichever provider. Blocky has no ExternalDNS provider, so on Kubernetes its `records` are every route, at the address the gateway's Services have (`nginxIp`, `lanGatewayIp` for lan apps on Cilium's lan Gateway), and the VPN-only names, all in its ConfigMap; natively it gets the same records Pi-hole does. A new provider is a folder in `modules/core/dns/providers/` with its `contract.nix` (the `kubernetes` and `native` fields), its entry in `providers`, the `dns.provider` value, and its `kubernetes.nix` and `native.nix` deployments, each reading `for`; the core-dns test picks it up. AdGuard Home and Technitium DNS Server both work this way: every name from the render, like Blocky, but with a web UI and query log like Pi-hole's; Technitium's has no config file of its own, so its deployments converge it through its own HTTP API instead of rendering one.

The status page is the second (`modules/core/status/`). Shared, the same on both sides:

| Value | |
|---|---|
| `host`, `exposure`, `title` | `status.<domain>` (the lab's DNS names it from here natively), `statusPage.exposure`, `<domain>: status` |
| `endpoints` | the apps it monitors: each one's name, host, health path (its `healthcheck`, `/` by default) and URL, from the implementation's target |
| `gatus` | Gatus' settings, as both runtimes give them to it: an endpoint per app, checked every minute for a connection and a status below 400 (a refused or timed-out connection has status 0) |

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Runs | a webApp in the `status` namespace (`modules/k8s/apps/status-page.nix`), also with `exposure = "none"` (no route) | on the gateway's node (`gateway.node`), on localhost behind its Caddy (`modules/nixos/native/gateway`); only with a route |
| Monitors | every app's route (`nixlab.routes`: webApps, charts, native apps) at its backend Service, from inside the cluster, by host, grouped by namespace | every native app with a host at its node and port (localhost on the gateway's node: the same address its Caddy proxies to), by app name |
| Page | header `Status` | Gatus' own header |

The targets differ by runtime (a Service, or a node and port), so the parity test (`tests/unit/core-status.nix`, the same lab pairs as DNS) compares what they lead to: the same apps at the same hosts and health paths with the same checks, every Kubernetes target a Service of the app's at one of its ports, and a native app's Service leading to the node and port the native page checks. The grouping, order and header still differ between the runtimes, as before: making them the same would change what's deployed. There is no alerting on the page: alerts are monitoring's.

Monitoring is the third (`modules/core/monitoring/`). The rules and Alertmanager's configuration are plain data next to it (`rules.nix`, `rules-essential.nix`, `alertmanager.nix`, which `tests/promtool/` tests as they are). Shared, the same on both sides:

| Value | |
|---|---|
| `alertmanager` | the routes (the `Watchdog` to the dead man's switch, or nowhere), the receivers (`monitoring.alerts`: Telegram, Discord, email, webhook, ntfy), the inhibitions, and the notification Secret's keys they read |
| `sharedGroups` | the alert groups both runtimes load: `runtimesOf` says, for every group of `rules.nix`, which runtimes load it (the disks', the nightly upgrades' and the native apps' on both; backups, Longhorn, certificates, GitOps and the runtime switch need Kubernetes) |
| `exporters`, `targets` | what runs on every node (node-exporter with the systemd and textfile collectors, nixlab's textfile metrics in `/var/lib/nixlab-metrics`; smartctl_exporter) and their ports; every node's exporters as logical targets |
| `apps` | the native apps whose health (`nixlab_native_app_up`) reaches their node's node-exporter |
| `retention`, `secretName` | how long Prometheus keeps samples; the notification Secret (natively, the same SOPS file) |

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Runs | the monitoring namespace's charts (`modules/k8s/platform/core/monitoring.nix`): the light flavor's prometheus chart, or kube-prometheus-stack | Prometheus and Alertmanager on `monitoring.node` (`modules/nixos/native/monitoring`), the exporters on every node |
| Its own rules | the light flavor: the essentials (with `ScrapeJobMissing` over its scrape jobs); the full flavor: the chart's rules but nixlab's `KubeJobFailed`. Only the GitOps controller in use's alerts | `nixlab.nodes`: `NodeDown`, `NodeFilesystemAlmostFull`, the essentials' `NodeSystemdUnitFailed`, its `Watchdog` |
| Secrets | the Secret, mounted at `/etc/alertmanager/secrets/alertmanager-notifications/` | systemd credentials |
| Scrapes a node | node-exporter as a DaemonSet (the host's root at `/host/root`), smartctl at each Kubernetes node's address | each node's address (localhost on its own) |

The parity test (`tests/unit/core-monitoring.nix`, the same lab pairs as DNS, with every channel on) checks that both sides give Alertmanager the same routes, receivers and inhibitions (only the secret files' directory differs), load the shared groups identically and the Kubernetes-only ones only on Kubernetes, and scrape every node's node-exporter and smartctl exporter, with the textfile metrics. The runtimes' own rules still differ, as before (natively, `NodeFilesystemAlmostFull` and the `Watchdog`'s summary are its own): making them the same would change what's deployed.

The VPN is the fourth (`modules/core/vpn/`). Shared, the same on both sides:

| Value | |
|---|---|
| `users`, `peers` | the enabled users (`wireguardUsers`), by name: address, group and its `allowedNetworks`, their public key's reference (`wireguard-secrets`, natively the same SOPS file), the identity single sign-on vouches for (`ssoUser`, default their name); the server's peers (each at its address, `/32`) |
| `firewall` | the per-peer rules as data: admins reach everything; every other peer only DNS (`vpn.dns`, UDP and TCP) and its group's networks |
| `rules`, `chain` | those rules as iptables commands, rendered by one function (`iptables`), and their chain, `NIXLAB-WG-PEERS`: `FORWARD` jumps to it first for everything in from `wg0`, and it decides: replies, admins and each peer's allowed traffic accepted, everything else dropped |
| `clients` | each user's client config: address, DNS, AllowedIPs, the endpoint (`clientConfig` writes it; `nixlab add-wg-user` too) |
| `sites` | the VPN-only sites (`exposure = "vpn"`): host, upstream, `vpnGroups`, and the addresses that lets in |

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Runs | a pod in `wireguard-system` (`modules/k8s/platform/vpn/`): `wg0.conf` from a template its init container fills in with the keys present | `wg0` on `vpn.node` (`modules/nixos/native/vpn`), from a sops template |
| Per-peer chain | in the pod's own `FORWARD` (its network namespace) | in the node's `FORWARD` (iptables-nft, beside the NixOS firewall's nftables table); plus the gateway's ports on the same node, per peer, in the NixOS firewall's input rules |
| VPN-only sites | the pod's Caddy, each site with its own certificate, proxying to the app's Service | the gateway's Caddy on the same node, proxying to the app's node |
| Single sign-on | Dex in the pod, behind its Caddy, which vouches for each user by address | none |

The pod's module is split by concern: `default.nix` (the ConfigMap, the Deployment, the Services, single sign-on's clients), `wireguard.nix` (the server config, the init container, the client configs), `firewall.nix` (the server's iptables: forwarding, NAT, the per-peer chain), `caddy.nix` (the VPN-only sites, the certificates, the watcher that restarts Caddy on a renewal, the filter that leaves out a site whose certificate isn't there yet) and `sso.nix` (Dex, Caddy's `auth.<domain>` site, the in-cluster route to it). The parity test (`tests/unit/core-vpn.nix`: a lab with users in every kind of group and a VPN-only app for one group, and the catalog lab, each natively and on Kubernetes) checks that both sides have the same peers, the same rules (as data, and as the same iptables lines in the same chain, jumped to first from `FORWARD`), the same client configs and VPN-only sites, and that each side's config runs exactly the shared rules. VPN clients' DNS server is Pi-hole's address, which differs by runtime.

The gateway is the fifth and last (`modules/core/gateway/`). Shared, the same on both sides:

| Value | |
|---|---|
| `routes` | the routes as data, one per host: the app, its logical upstream (a Service's or a native app's name and port), the exposure level, `vpnGroups`, response headers, whether it's behind the login (Kubernetes only), whether it's one of nixlab's own pages (Kubernetes only), and `sources`: who it lets in. The lab's DNS and the VPN's sites read their routes from here |
| `lanSources` | what `exposure = "lan"` lets in: your LAN and the VPN's subnet on both sides (`sharedRanges`), plus where the runtime's own callers come from |
| `hosts`, `vpnHosts`, `publicHosts` | the names the gateway serves (lan and public), the VPN-only ones (refused by the edge proxy, kept out of ExternalDNS), the public ones |
| `tls`, `redirect` | the TLS mode: Let's Encrypt over Cloudflare's DNS (`cloudflare.enable`), the lab's internal CA, or none (Kubernetes without cert-manager); plain HTTP redirects to HTTPS with TLS |
| `ddns` | the records DDNS keeps at your public IP (`lib/network/ddns.nix`): the VPN's endpoint, the catalog's Signal and Telegram proxies, every public host in the zone it's under, your `cloudflare.ddns.records` |
| `edge` | the edge domains (`domain` and `edge.domains`: an app under one is public by default, and its record goes in that zone), the edge proxy and its TCP ports |

Per runtime:

| | Kubernetes (`kubernetes.nix`) | Native (`native.nix`) |
|---|---|---|
| Runs | Traefik or Cilium's gateway (`modules/k8s/platform/core/gateway.nix`): one Gateway, an HTTPS listener and a cert-manager certificate per host, an HTTPRoute per app (`lib/apps/common.nix` `exposeRoute`, which registers each route's entry), the `https-redirect` route | Caddy on `gateway.node` (`modules/nixos/native/gateway`): a site per route, `security.acme` or Caddy's internal CA, Caddy's own redirect |
| Routes | every exposure entry but `none`, nixlab's own pages included; a vpn one is served by the VPN pod's Caddy instead | every native app with a host and a route, then the status page; a vpn one is a site at the VPN server's address on the same node |
| lan | `lanSources` plus the pod network (VPN users arrive masqueraded to the WireGuard pod, in-cluster callers from it), through an ipAllowList middleware (Traefik) or on the lan Gateway's Service (Cilium) | `lanSources` plus the machine itself, in each site's matcher; lan sites refuse the VPN's other peers at the VPN address |
| Upstream | the route's Service (`http://<service>.<namespace>.svc.cluster.local:<port>`) | the app's node and port (localhost on the gateway's own) |
| Edge proxy | HAProxy (`edge.nix`): SNI routing of the edge domains, `edge.tcp` | none |

The parity test (`tests/unit/core-gateway.nix`: a lab with lan apps on two machines, a public one, one under an edge domain with a response header, a VPN-only one for one group and the status page, and the catalog lab without Cloudflare, each natively and on Kubernetes) checks that both sides serve the same hosts at the same exposure levels to the same sources, with the same public records, edge domains and TLS mode, and that each side's rendered config holds exactly the shared routes: Kubernetes' HTTPRoutes (each to its upstream, a lan one through an allow-list of the lan sources, on its host's listener with the TLS mode's issuer) and Caddy's sites (each proxying to its target, letting in its sources, with its headers and certificate). The login (`auth = true`) is part of it: both sides guard exactly the same hosts (Traefik's forward-auth middleware, Caddy's `forward_auth` after the site's allow-list) with the same login at `login.<domain>`, which lets in the same emails (`auth.allowedEmails`) from the same provider; route rules (`routeRules`) are read once for both (`modules/core/gateway/rules.nix`), and natively Caddy refuses what it can't serve exactly. Some differences stay, as before, since making them the same would change what's deployed: `routeRules` with `auth = true` is refused on native apps for now, as is the edge proxy; Kubernetes serves nixlab's own pages (Pi-hole's, Grafana's) and Pi-hole's LAN names over plain HTTP; each runtime lists the lan sources in its own order.

With the gateway, every core service follows the same pattern: `modules/core/<service>/default.nix` declares the interface (the names each implementation provides), picks the implementation by `kubernetes.enable` (`selected`) and puts the shared values together in `for { derived, nixidy, userVars }`; `kubernetes.nix` and `native.nix` say only what differs; the deploying modules in `modules/k8s/` and `modules/nixos/native/` read `for`; and `tests/unit/core-<service>.nix` checks conformance and renders lab pairs both ways for parity. A new feature of a core service goes into `for` once, and both runtimes get it.

## SOPS secrets

The nodes' secrets live in `secrets.yaml`, encrypted with [SOPS](https://github.com/getsops/sops) + age. The key file location on running nodes is `/persist/etc/sops-nix/keys.txt`. [sops-nix](https://github.com/Mic92/sops-nix) decrypts secrets at activation time.

`modules/nixos/base/sops/default.nix` declares every secret the nodes need and maps it to a file path that NixOS services can read.

The cluster's own secrets are one encrypted Kubernetes Secret manifest each, in `secrets/k8s/`, and are decrypted in the cluster by the GitOps controller (or, without one, by the master). `modules/k8s/secrets.nix` and `modules/k8s/secret-values.nix` say which Secrets exist and where each value comes from; `nixlab secrets` manages the files. Decrypted values never go through git, CI or the render.

## Security model

- **Apps with your data are VPN-only by default** (the catalog's Nextcloud and
  Vaultwarden, `exposure = "vpn"`): no route through the gateway; their hosts
  resolve to `10.0.100.1` (the VPN proxy, unreachable without the VPN) in
  Pi-hole, with no public record.
- **Single sign-on can't be forged.** Caddy maps the client's VPN address to a
  VPN user and vouches for it to Dex (which only Caddy reaches), stripping any
  identity header a client sends. WireGuard ties every key to one VPN address,
  so a peer can't pose as another.
- **VPN peers get only what their group allows.** Non-admin peers may use
  Pi-hole DNS, the VPN proxy and their group's `allowedNetworks`; everything else
  is dropped by the WireGuard server.
- **Pi-hole has a password** (`pihole_password`) and is LAN-only.
- **The gateway ignores client-supplied `X-Forwarded-For`** (Traefik trusts
  forwarded headers from nobody), so clients can't spoof their IP; behind the
  edge proxy it takes the address from the PROXY protocol, and a NetworkPolicy
  lets only HAProxy reach its listeners, so no other pod can claim an address.
- **Apps are isolated from each other.** Each app's namespace lets in only its
  own pods, the gateway, the VPN's Caddy (vpn apps), the status page,
  monitoring, the apps its `allowFrom` names and those whose `calls` name it,
  and what the render shows must get in (webhooks, LoadBalancer Services
  with externalTrafficPolicy Cluster, edge.tcp targets) (NetworkPolicies:
  [Isolation](./adding-charts.md#apps-are-isolated-from-each-other)), so a
  compromised app can't reach your other apps or their databases. Outgoing
  traffic isn't restricted yet.
- **Secret files on the nodes are `0400 root`**, except the two the cluster user needs: the k3s token (`0400`) and its SSH key (`0600`).
