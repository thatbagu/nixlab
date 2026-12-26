# Choosing the Core

nixlab has a default for every layer, and it works without changing any of them. This page is for when you want to know what the alternatives are, what each one costs, and how hard it is to change your mind later.

Each section has the options, the trade-offs, the default and why, and **how to switch later**. Switching comes in four kinds:
- **live:** change the setting and deploy; the running lab moves over, and a VM test proves it;
- **config-only:** the same, with nothing to move: the choice keeps no data;
- **with downtime:** change the setting; things restart or move, and you may need a backup and restore;
- **reinstall:** pick it before installing, or rebuild the nodes.

The settings are in the [Settings Reference](./options/index.md). [Interfaces Reference](./interfaces.md) is the generated table: implementations, switch kind, and test.

## Kubernetes, or not

| | `kubernetes.enable = true` (default) | `kubernetes.enable = false` |
|---|---|---|
| Apps run | as pods on k3s, or natively per app | natively: NixOS services or Podman containers |
| Gateway | Traefik (in the cluster) | Caddy on the first master |
| Failover | pods move when a node dies | still no: a dead machine's apps are down until you move them yourself |
| Moving an app to another machine | automatic (the scheduler) | yes, through the same [handover](./glossary.md#handover) as a runtime switch: change its `node` and push, its data carried (a live machine only: a dead one can't retire it, so the new one refuses to start empty - see [Moving a native app between nodes](./catalog-entries-switching.md#moving-a-native-app-between-nodes)) |
| Data on a lost machine | Longhorn: on several machines already, so it's still there | on that machine only: a replacement restores it from its backup |
| Placement | the scheduler | you, per app (`node`) |
| Storage | Longhorn or local-path volumes | plain directories under `/persist` |
| Resources | k3s and the platform's pods | only the services you run |
| Catalog apps | as containers built from their NixOS module | as their NixOS service |
| Network isolation | NetworkPolicies: apps can't reach each other unless allowed | none needed: native apps have no pods, only the gateway reaches their ports |
| A login in front of your own app (`auth = true`) | yes, Traefik's forward-auth | yes too, Caddy's `forward_auth` (the native oauth2-proxy, or Authelia's own endpoint) |
| Single sign-on (`sso.enable`) | Dex (default) or Authelia | Authelia only (`sso.provider = "authelia"`); Dex needs Kubernetes |
| Catalog apps' own single sign-on (`apps.<name>.sso`) | yes | yes too, with Authelia (`sso.provider = "authelia"`); refused with Dex (Kubernetes only) |
| Monitoring | light or full (Grafana, the Prometheus operator) | Prometheus and Alertmanager only: no Grafana |

**Default:** Kubernetes, for failover and the full platform. **Pick no Kubernetes** for one small machine, or a few machines where you're fine placing apps yourself. Several machines without Kubernetes are VM-tested (`vm-no-kubernetes-multi`). See [Without Kubernetes](./without-kubernetes.md) and [Single Sign-On](./sso.md).

**Switching:** turning Kubernetes on moves the catalog's apps onto it (their default there), each with its data through its per-app backups; an app with `runtime = "native"` keeps running natively. Turning it off needs every app native first. An app's `runtime` setting moves it, and its data follows through its per-app backups: change it and push, no command to run ([Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)).

## One machine or a cluster (`profile`)

| | `profile = "cluster"` (default) | `profile = "single"` |
|---|---|---|
| Storage | Longhorn (replicated) | k3s' local-path (on the node) |
| Service addresses | MetalLB | k3s' own load balancer, on the node's address |
| GitOps | Argo CD (or Flux) | none: k3s applies the manifests |

**Pick `single`** for one machine with Kubernetes: fewer moving parts. Each of these can still be turned back on by itself. **Switching:** one machine to a cluster, live: `nixlab grow` adds the second machine and your first becomes the cluster's first master in place, its apps' data carried along (VM-tested: `vm-grow`; [From one machine to a cluster](./adding-nodes.md#from-one-machine-to-a-cluster)). A cluster back to one machine: with downtime for now (see Storage and GitOps below for what moves).

## GitOps: Argo CD, Flux, or none

| | Argo CD (default) | Flux | None (`gitops.enable = false`) |
|---|---|---|---|
| UI | a web UI | none (`flux get kustomizations` on the master) | none |
| Resources | heavier (several components) | two controllers | nothing extra |
| How it syncs | Applications, sync waves | Kustomizations, `dependsOn` | k3s' auto-deploy, at each node deploy |
| Longhorn | synced by the master when safe (one minor at a time, healthy volumes) | suspended, reconciled by the master the same way | applied with everything else |
| Removing an app | its objects go with it; volumes, CRDs, namespaces stay | the same (pruning) | its manifest stops being applied |

**Default:** Argo CD, for its UI. **Pick Flux** to save memory if you don't use the UI. **Pick none** for a single machine where your commits deploy with the node anyway.

**Switching: live.** Change `gitops.engine` (or turn GitOps off) and deploy: the master removes the engine no longer in use, keeping everything it deployed, and the new one takes over as it is. VM-tested both ways (`vm-gitops-switch`). See [Architecture](./architecture.md#flux-instead-of-argo-cd).

## Network stack: flannel or Cilium

| | flannel (default) | Cilium (`network.stack = "cilium"`) |
|---|---|---|
| What it is | k3s' built-in pod network | eBPF networking, replacing kube-proxy |
| Network policy (apps isolated from each other) | k3s' policy controller (kube-router) | Cilium's (the gateway's traffic: a CiliumNetworkPolicy) |
| Service addresses | MetalLB | Cilium's own (LB IPAM, L2 announcements) |
| Needs | nothing | the first master's fixed address (`nodes.<name>.address`) |
| Tested | every cluster VM test | `vm-cilium-bootstrap` |

**Default:** flannel, the simplest and most tested. **Pick Cilium** for eBPF features and one component fewer (no MetalLB).

**Switching: reinstall.** The pod network is under everything: every pod would need restarting on the new network. A guided switch with a few minutes of downtime is planned.

## Service addresses: MetalLB, Cilium, or k3s

Services that need a fixed LAN address (the gateway, Pi-hole, the VPN) get one from:
- **MetalLB** (default in a cluster with flannel): addresses from `ipPools`, announced on the LAN;
- **Cilium's LB IPAM** (with `network.stack = "cilium"`): the same addresses, without MetalLB;
- **k3s' own load balancer** (`metallb.enable = false`, or `profile = "single"`): on the nodes' own addresses.

Lan apps (`exposure = "lan"`, the default) are told from the internet by the client's address, which MetalLB and Cilium keep. k3s' load balancer hides it: on one machine the gateway takes the node's ports itself instead (nothing to do), and on several nodes without MetalLB lan apps are refused.

**Switching:** with downtime: services get their address again from the new announcer.

## Gateway: Traefik or Cilium's

| | Traefik (default) | Cilium's gateway (`gateway.implementation = "cilium"`) |
|---|---|---|
| Needs | nothing | `network.stack = "cilium"` |
| Edge proxy (`edge.enable`) | yes (PROXY protocol) | no |
| Per-app login (`auth = true`) | yes | no |
| Lan apps (`exposure = "lan"`) | an allow-list on each route | a second gateway at its own address (`lanGatewayIp`), open only to the LAN, the pod network and the VPN |
| VPN-only apps (`exposure = "vpn"`) | not through the gateway: the VPN serves them | the same |
| Tested | VM-tested | VM-tested (`vm-gateway-switch`); lan apps in render only |

**Default:** Traefik, which works with the edge proxy and per-app login, and keeps lan apps on the one address. **Pick Cilium's gateway** with Cilium as the network stack and neither of those: one component fewer. Your routes are standard Gateway API either way.

**Switching: live.** Change `gateway.implementation` and deploy: the Gateway and its certificates stay, the new implementation takes over the routes. VM-tested both ways (`vm-gateway-switch`).

## Storage: Longhorn or local-path

| | Longhorn (default in a cluster) | local-path (`storage.enable = false`) |
|---|---|---|
| A volume lives | replicated across nodes | on one node |
| A node dies | the volume is still there | its volumes are down until it's back |
| Backups | Longhorn's volume backups, or per-app | per-app (`backups.apps.enable`) |
| Resources | Longhorn's components on every node | none |

The [NAS](./nas.md) adds a third place: native apps can keep their data on it (`stateOn = "nas"`), so moving one between nodes is a restart.

**Switching:** with downtime: volumes don't move by themselves. Back up per app, switch, restore.

## Backups

- **Longhorn's** (`backups.enable`, needs Longhorn): every volume, to S3 or NFS, nightly.
- **Per-app** (`backups.apps.enable`): each app's volumes with restic (VolSync on Kubernetes, restic natively), to S3. Works with local-path too. Both runtimes share the repositories (one per volume, `<namespace>-<claim>`), so an app that switches runtime takes its data along.

See [Backups](./backups.md).

## Monitoring: light or full

| | light (default) | full |
|---|---|---|
| What | Prometheus, Alertmanager, node-exporter | adds the Prometheus operator and Grafana |
| RAM across the cluster | about 0.75 GB | about 1.5 GB |

**Switching:** a deploy: the other flavor replaces it (they're different charts, so don't count on the metrics history carrying over). Not VM-tested. See [Monitoring](./monitoring.md).

## DNS provider: Pi-hole, Blocky, AdGuard Home, or Technitium DNS Server

The lab's DNS server (`dns.enable`), at `dns.address` (or `dns.node`'s address without Kubernetes), is Pi-hole, Blocky, AdGuard Home, or Technitium DNS Server (`dns.provider`). All four serve every name the lab routes (lan and public apps at the gateway, VPN-only ones at the VPN's proxy), block Steven Black's list and forward the rest to `upstreamDns`; VPN clients use any of them either way.

| | Pi-hole (`dns.provider = "pihole"`, default) | Blocky (`dns.provider = "blocky"`) | AdGuard Home (`dns.provider = "adguard"`) | Technitium DNS Server (`dns.provider = "technitium"`) |
|---|---|---|---|---|
| Web UI, query log | yes (`http://pihole.home`) | no: an HTTP API and Prometheus metrics in the cluster | yes (`http://adguard.home`), but declarative: edits made in it don't survive a restart, let alone a deploy | yes (`http://technitium.home`), configured entirely through its own HTTP API (no config file): edits made in it don't survive the next apply either |
| Your routed names | Kubernetes: ExternalDNS writes them as routes change; natively: from the render | from the render, on both runtimes (no ExternalDNS for it) | from the render, on both runtimes (no ExternalDNS for it either) | from the render, on both runtimes (no ExternalDNS for it either), each its own zone |
| State | a volume (its settings, lists, query log), backed up per app | none: its config is all there is | a volume (its query log and stats), backed up per app | a volume (its zones, lists, query log and stats), backed up per app |
| Lists | Steven Black's; more through its UI | Steven Black's (nixpkgs' copy natively, downloaded in the cluster) | Steven Black's (nixpkgs' copy natively, downloaded in the cluster) | Steven Black's (nixpkgs' copy natively, `file://`; downloaded in the cluster) |
| Runs | one pod (`defaultReplicas`), or Pi-hole FTL natively | one pod on every node (a DaemonSet), or `services.blocky` natively | one pod (`defaultReplicas`), or `services.adguardhome` natively | one pod (`defaultReplicas`) with a sidecar that applies its settings through its API, or `services.technitium-dns-server` natively with the same step after every start |
| Metrics | none | its own HTTP API, scraped nowhere yet | none (nothing in nixpkgs to pin an exporter from, and faking one isn't worth it) | none (same reason as AdGuard's) |
| Resources | a few hundred MB | tens of MB | a few hundred MB | a few hundred MB |
| DNSSEC validation | `dns.dnssec` (on by default): its own `dns.dnssec` | Blocky doesn't validate DNSSEC; the setting has no effect there | `dns.dnssec` (on by default): its own `dns.enable_dnssec` | `dns.dnssec` (on by default): its own `dnssecValidation` |

**Default:** Pi-hole, for its web UI and query log. **Pick Blocky** for a lighter, stateless DNS server that's all configuration. **Pick AdGuard Home** for a web UI and query log kept fully declarative (its own UI changes never persist), with its admin UI behind nixlab's login too (once another of nixlab's own web UIs turns that on: see [Interfaces Reference](./interfaces.md)) rather than Pi-hole's bare "lan" route. **Pick Technitium DNS Server** for the same declarative web UI and admin login, with its own authoritative zones and conditional forwarding available in its UI for anything you manage by hand outside `vars.nix` (those changes don't carry over either, same as AdGuard's).

**Switching: config-only.** Change `dns.provider` and deploy: the new server takes the same address, with the same names, lists and upstream, and the old one goes. What you changed in Pi-hole's, AdGuard's or Technitium's web UI (lists, local records, allow and deny lists) and their query log don't carry over (AdGuard's and Technitium's never would have anyway). Natively the switch is the node's next system: one service stops, the other starts. On Kubernetes with GitOps (Argo CD or Flux) the old server's apps are removed at the deploy; without GitOps (k3s applies the manifests itself, `profile = "single"`'s default), k3s keeps what a removed manifest made, so delete the old one yourself for the new one to get the address: from Pi-hole, `kubectl delete namespace pihole-system` and `kubectl -n dns-system delete deployment externaldns-pihole-external-dns`; from Blocky, `kubectl -n dns-system delete daemonset,service,configmap -l app.kubernetes.io/name=blocky`; from AdGuard, `kubectl delete namespace adguard-system`; from Technitium, `kubectl delete namespace technitium-system`. VM-tested natively both ways, through all four providers (`vm-dns-provider-switch`); Blocky on Kubernetes and natively in `vm-dns-blocky` and `vm-dns-blocky-native`; AdGuard Home the same way in `vm-dns-adguard` and `vm-dns-adguard-native`; Technitium DNS Server the same way in `vm-dns-technitium` and `vm-dns-technitium-native`.

## Certificates and DNS: Cloudflare or the internal CA

| | Cloudflare (default) | internal CA (`cloudflare.enable = false`) |
|---|---|---|
| Certificates | Let's Encrypt (DNS-01), trusted everywhere | your lab's own CA: install it on your devices |
| Public DNS | DDNS for your public IP: `vpn.<domain>`, public apps (`exposure = "public"`), your records | none |
| Needs | a domain on Cloudflare and a token | nothing (`home.arpa` works) |

A static IP: `cloudflare.publicIp`. DNS records you keep yourself: `cloudflare.ddns.enable = false`. **Switching:** a deploy: certificates are reissued by the other issuer, and devices need to trust the internal CA (or stop needing to). Not VM-tested as a switch.

## Remote access: WireGuard, Tailscale, or a VPS tunnel

- **WireGuard** (`vpn.enable`): nixlab's own VPN, per-user and per-group access. Needs a port forwarded to your lab. VPN users reach lan apps, and VPN-only apps (`exposure = "vpn"`, e.g. Vaultwarden) are only for them.
- **Tailscale** (`tailscale.enable`): no port forwarding; through Tailscale's coordination service.
- **A VPS tunnel** (`tunnel`): for connections behind CGNAT: a small VPS forwards to your lab, with no open port at home. It's for public apps: everything through it arrives from the master's address, so lan apps are refused with it.

They can be combined. See [Remote Access](./remote-access.md).

## Login: SSO or per-app login

- **`sso.enable`:** single sign-on (OpenID Connect) at `auth.<domain>`, for apps that speak OIDC. **`sso.provider`** picks who runs it: Dex (the default: automatic login over the VPN, no password, Kubernetes only) or Authelia (your own password and a second factor, MFA and passkeys; Kubernetes or native).
- **`auth = true`** on an app: a login page in front of an app that has none, through the gateway: Traefik on Kubernetes, Caddy without it (native apps too). With `sso.provider = "authelia"`, that's Authelia's own forward-auth; otherwise oauth2-proxy, with a public identity provider of your own.

**Switching:** config only; see [Single Sign-On](./sso.md).

## Updates

- **nixlab and charts:** Renovate opens pull requests (the template's default), or the weekly workflow updates by itself.
- **The nodes:** `autoUpgrade.mode = "nightly"` (default: one node at a time, overnight) or `"continuous"` (each commit to `main` within about a minute, with comin); `binaryCache` lets nodes download their builds instead of building them.

See [Updates](./updates.md).

## Apps: catalog, helpers, or your own module

- **The [App Catalog](./catalog.md):** popular apps with one line (`apps.<name>.enable = true`), native or on Kubernetes. An app with no Kubernetes deployment of its own (no chart or image) runs natively, or, if you allow it (`nixosImage = true`), as a NixOS image: its NixOS configuration under systemd in an unprivileged pod. The fallback is never picked for you: in a lab with Kubernetes, such an app needs one of the two settings.
- **`nixlab.webApp`, `app`, `composeApp`, `chartApp`:** your own apps, from an image, a Compose file or a Helm chart.
- **A nixidy module:** anything else.

Per app, `runtime = "native"` or `"kubernetes"`; its data follows through its per-app backups ([Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)). See [Apps in Depth](./app-modules.md).
