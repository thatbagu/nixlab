# Configuration Guide

> **Getting started?** [Choose Your Setup](./choosing.md) and [Getting Started](./getting-started.md#step-3-fill-in-varsnix) cover the settings you need first.

`vars.nix` in your repo configures your lab: a plain set of settings that nixlab checks against its typed settings (a typo or a wrong type is an error that names the setting). This page explains how the settings fit together and what to weigh when choosing them. It follows the same six topics as the **[Settings Reference](./options/index.md)**, which lists every setting with its type and default, generated from the code:

| Topic | Explained here | Every setting |
|---|---|---|
| Machines and access | [your user, the nodes, high availability, k3s, upgrades](#machines-and-access) | [Reference](./options/machines.md) |
| Network and DNS | [domain, Cloudflare, addresses, the VPN, Cilium, the edge proxy](#network-and-dns) | [Reference](./options/network.md) |
| Platform layers and GitOps | [the layers, a minimal cluster, GitOps](#platform-layers-and-gitops) | [Reference](./options/platform.md) |
| Built-in apps | [catalog apps (Nextcloud, the proxies, ...), single sign-on](#built-in-apps) | [Reference](./options/apps.md) |
| Backups and monitoring | [backups, alerts](#backups-and-monitoring) | [Reference](./options/operations.md) |
| Power, NAS and remote access | [UPS, NAS, Tailscale, the tunnel](#power-nas-and-remote-access) | [Reference](./options/hardware.md) |

What `vars.nix` doesn't cover (changing nixlab's own apps, modules of your own) is in [Customizing nixlab](./customizing.md).

---

## Machines and access

*Every setting: [Reference: Machines and access](./options/machines.md).*

### You on the nodes

`username` is your Linux user on every node: passwordless sudo, SSH with `clusterSshKey` only (no passwords, no root login), and a home directory kept across reboots (`/persist/home/<username>/`). `nixlab start` creates the key (`~/.ssh/nixlab-cluster`) and fills in `clusterSshKey`. `timezone` applies to every node (`timedatectl list-timezones` lists them); schedules like the nightly upgrade and backups follow it.

`profile = "single"` puts the whole platform on one machine and turns off what only makes sense across several (Longhorn, MetalLB, etcd, Argo CD by default): see [Single Node](./single-node.md).

### Nodes

Each entry in `nodes` is one machine. The attribute name is a label; `hostname` is what matters:

```nix
# vars.nix
nodes = {
  master = {
    hostname = "mymaster"; # hosts/mymaster/hardware-configuration.nix
    master = true;
    address = "192.168.1.10"; # a DHCP reservation
    disk = "/dev/nvme0n1"; # erased at install
    tags = [
      "homelab"
      "master"
    ];
  };
  worker1 = {
    hostname = "worker1";
    master = false;
    address = "192.168.1.11";
    disk = "/dev/sda";
    tags = [
      "homelab"
      "worker"
    ];
  };
};
```

- **`master`:** masters run the control plane (the k3s server and etcd) and give the cluster the age key; the others are k3s agents. Use **one master, or three (or five)** for [high availability](#high-availability): etcd needs a majority up, so two are refused. The first master by hostname starts the cluster; every other node joins through it.
- **`address`:** set it on every node. With it, deploys go to the address, nodes join through the first master's address, and every node knows every other's in `/etc/hosts`, so nothing depends on mDNS or your router's DNS, which can fail after a reboot. Without it, nodes are found as `<hostname>.local` (deploys) and by bare hostname (joining). It's required with `profile = "single"`, and on the first master with Cilium.
- **`disk`:** completely wiped at install. Check it with `lsblk -d -o NAME,SIZE,MODEL` on the machine first.
- **`tags`:** Colmena's groups, for deploying your working tree to a group of nodes without pushing it: `colmena apply --on @master` (in `nix develop`) deploys to every node tagged `master`. To deploy what you pushed, use `nixlab upgrade`.
- **`system`:** `"aarch64-linux"` for ARM boards (Raspberry Pi 4/5); both kinds can be mixed. Building an ARM node on an x86 workstation needs `boot.binfmt.emulatedSystems = [ "aarch64-linux" ];` there, or a remote ARM builder.
- **`encrypt`:** encrypt the disk, unlocked by the TPM: only at install. See [Encryption at Rest](./encryption.md).
- **`espSize`** (`"500M"`) sizes the EFI partition; **`wakeOnLan`** lets `nixlab wake` start the node ([Power](./power.md#wake-on-lan)).

`nixlab add-node` writes an entry for you; see [Adding Nodes](./adding-nodes.md).

### High availability

With **three masters**, the cluster keeps running when any one of them is down:
- the Kubernetes API, scheduling and etcd carry on on the other two;
- apps keep running, and failed pods are rescheduled;
- Longhorn keeps volumes on 3 replicas across nodes.

Upgrades go one node at a time, so quorum always holds. Masters run apps too (`nixlab.webApp` prefers workers when there are any). etcd's ports (2379, 2380) open between nodes only when there's more than one master. Give every master a fixed `address`: the other nodes join through it (nixlab warns otherwise).

```nix
# vars.nix
nodes = {
  node1 = {
    hostname = "node1";
    master = true;
    disk = "/dev/sda";
    address = "192.168.1.11";
    tags = [ "homelab" ];
  };
  node2 = {
    hostname = "node2";
    master = true;
    disk = "/dev/sda";
    address = "192.168.1.12";
    tags = [ "homelab" ];
  };
  node3 = {
    hostname = "node3";
    master = true;
    disk = "/dev/sda";
    address = "192.168.1.13";
    tags = [ "homelab" ];
  };
};
```

**Turning existing workers into masters:** `nixlab promote <worker> <worker>` (two at a time, so the number of masters stays odd). A node can't switch from agent to server in place, so it does the whole dance: `master = true` on the workers and `clusterInit = true` on the master the cluster grew from (without it, a worker whose hostname sorts first would start a second, empty cluster), committed and pushed; the masters upgraded first; then each worker drained, deleted from the cluster, upgraded, and waited for until it's a Ready control-plane node with Longhorn's volumes healthy again. See [Adding Nodes](./adding-nodes.md#turning-workers-into-masters). To take a node out: `nixlab remove-node` ([Removing a node](./adding-nodes.md#removing-a-node)).

### `k3s`

Tuning for k3s itself; the defaults suit most labs.

| Field | Default | |
|---|---|---|
| `k3s.deadNodeTolerationSeconds` | `60` | how long pods stay on a node that stopped answering before they start elsewhere (Kubernetes' default is 300); applies to pods created afterwards |
| `k3s.leaderElection` | `null` | longer control-plane leader election on masters, `{ }` for a 60s lease renewed within 40s (or set `leaseDuration` and `renewDeadline` yourself), for a master on a slow disk whose stalls otherwise restart the controllers |
| `k3s.stableNodePasswords` | `false` | workers present the k3s token as their node password, so a reinstalled worker rejoins without deleting its old node password first |

Every node is labelled `node-role=master` or `node-role=worker`; `nixlab.webApp` apps prefer workers.

**`stableNodePasswords` on an existing cluster:** a worker that joined without it has a random node password the server remembers, and would be refused once it switches to the token. Before turning it on, delete each worker's stored password on the master (`kubectl -n kube-system delete secret <node>.node-password.k3s`), or only use it on new clusters.

### Upgrades

The nodes rebuild themselves from `main` of `gitRepository`, one at a time, masters first. Two modes:

| `autoUpgrade.mode` | When | Reboots |
|---|---|---|
| `"nightly"` (default) | the first master at `time` (`"03:30"`), then each node `spacingMinutes` (15) later | only when the kernel or initrd changed (`allowReboot`), inside `rebootWindow` (03:00–06:00) |
| `"continuous"` | each new commit, within about a minute (`pollSeconds`), each node `staggerSeconds` after the one before | never: a new kernel waits for the next reboot |

Keep `backups.schedule` outside the reboot window. The nodes must be able to read your repository: a public one just works; for a private one see [Updates](./updates.md#nightly-node-upgrades). `binaryCache` lets the nodes download what CI built instead of building it themselves ([Updates: binary cache](./updates.md#faster-upgrades-a-binary-cache)).

---

## Network and DNS

*Every setting: [Reference: Network and DNS](./options/network.md).*

### `domain`

Your domain. Every app is at `https://<app>.<domain>`. With [`cloudflare.enable`](#cloudflareenable) (the default) it must be a public domain in a Cloudflare-managed zone; it's then used for Let's Encrypt certificates (DNS-01), public DNS records, `vpn.<domain>` (kept pointed at your home IP) and `signal.<domain>`. Without Cloudflare it can be a private name such as `home.arpa` (avoid `.local`, which mDNS uses).

### `cloudflare.enable`

| | `true` (default) | `false` |
|---|---|---|
| TLS certificates | Let's Encrypt via Cloudflare DNS-01 | internal CA: trust its certificate on your devices ([Services: cert-manager](./services.md#cert-manager)) |
| Public DNS records | public apps (`exposure = "public"`) by DDNS, at your public IP; lan apps none | none |
| DDNS for `vpn.<domain>` and `cloudflare.ddns.records` | yes | no: set `wireguard_server_endpoint` to a static IP or your own DDNS hostname |
| Signal proxy | yes | no (it needs a publicly trusted certificate) |
| Secrets | `cloudflare_token` (`Zone:DNS:Edit` on the zone) | none |

Pi-hole, local DNS, the VPN and VPN-only apps work the same either way. Set it **before** `nixlab start`, so it asks for the right secrets (changed later: `nixlab doctor --fix` adds what's missing).

### A static public IP: `cloudflare.publicIp`, `cloudflare.ddns.enable`

With Cloudflare, a DDNS job keeps nixlab's public records (`vpn.<domain>`, the proxies', public apps', your `cloudflare.ddns.records`) at your public IP, checking every 5 minutes. Only apps with `exposure = "public"` get one ([Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure)); before, nixlab published no app at all. Cloudflare's ExternalDNS publishes only objects you annotate `nixlab/public: "true"` yourself (it writes their records unproxied). If your IP doesn't change:

```nix
# vars.nix
cloudflare.publicIp = "203.0.113.7"; # the records point here: no lookups, checked hourly
```

Or, to keep the records yourself (in Cloudflare's dashboard, Terraform, ...): `cloudflare.ddns.enable = false;`. Both work the same with or without Kubernetes.

**Records it no longer keeps are removed.** Each record the job writes carries the comment `managed by nixlab: <domain> (cluster)` (natively, `(native)`), and a record of a name it keeps gets that comment. A record with that exact comment that's no longer in the set (an app made private or removed, a name taken out of `cloudflare.ddns.records`) is deleted at the next run. A record without it is never touched: yours, another lab's in the same zone, or one written by nixlab v0.34.0 or earlier (delete those by hand: [Upgrading from v0.33.0](./updates-basics.md#upgrading-from-v0330)). To keep a record nixlab wrote after it stops keeping it, change or remove its comment in Cloudflare. (Only in the zones it still keeps a record in; the token's DNS edit permission covers the deletes.)

### `cloudflare.ddns.records`

More records the DDNS job keeps pointed at your public IP every 5 minutes, next to nixlab's own (a name you list here wins over nixlab's record for it, e.g. to proxy a public app through Cloudflare). `proxied = true` puts a record behind Cloudflare's proxy. A name under `domain` is in that zone; any other name is taken as its zone's apex, so set `zone` for a subdomain of another zone. The token needs access to every zone used, and the job fails visibly if one is refused.

```nix
# vars.nix
cloudflare.ddns.records = [
  {
    name = "example.org";
    proxied = true;
  }
  {
    name = "www.example.org";
    zone = "example.org";
    proxied = true;
  }
];
```

### Addresses on your LAN

The platform's services get fixed LAN addresses, so your router and devices can point at them:

| Setting | Example | What answers there |
|---|---|---|
| `metallbPool` | `"192.168.1.192/26"` | the range the addresses below come from (a `/26` is plenty) |
| `nginxIp` | `"192.168.1.193"` | the gateway (or the edge proxy): every app's HTTP/S; ExternalDNS points every app's name here. (The name predates the move from nginx to Traefik.) |
| `lanGatewayIp` | `"192.168.1.195"` | only with Cilium's gateway: its second gateway, for lan apps (`exposure = "lan"`), open only to your LAN and the VPN. Don't forward it on your router. |
| `piholeIp` | `"192.168.1.250"` | Pi-hole: DNS (53) and its web UI. Point your router's DHCP DNS here. |
| `wireguardIp` | `"192.168.1.194"` | the VPN (UDP 51820), and the VPN-only apps' proxy (TCP 443) |
| `upstreamDns` | `"192.168.1.1"` | where Pi-hole forwards what it doesn't block: usually your router |

All of them must be in your LAN's subnet, **outside your router's DHCP range**, and inside `metallbPool`. With `profile = "single"` there's no pool: everything answers on the node's own address (k3s' own load balancer). With Cilium, Cilium hands out the same addresses from `metallbPool`, so it needs one, and it doesn't work with `profile = "single"`: both are configuration errors.

### `lan.subnet` and `lan.restrictClusterPorts`

`lan.subnet` (`"192.168.1.0/24"`) is your home network; the VPN's `family` group may reach all of it, and lan apps (`exposure = "lan"`, the default) answer it, the VPN and the pod network only.

`lan.restrictClusterPorts = true` makes the ports the nodes use among themselves (the Kubernetes API 6443, kubelet 10250, flannel's VXLAN 8472/udp, MetalLB 7946, NodePorts) answer only `lan.subnet`; SSH stays open. Recommended once `lan.subnet` is right: flannel's VXLAN is unauthenticated, so anyone who can reach a node on it can inject packets into the pod network. It's off by default because a wrong `lan.subnet` would cut the nodes apart.

NodePorts are forwarded to pods before the firewall's input rules see them, so they get a rule of their own (a forward chain in nixlab's own nftables table, `ip nixlab-nodeports`, next to the NixOS firewall's `inet nixos-fw`): connections to ports 30000-32767 from anywhere but `lan.subnet` and the pod network are dropped. With Cilium that rule sees nothing (Cilium handles NodePorts in eBPF, before netfilter); there, and with MetalLB, nixlab's own LoadBalancer Services (the gateway or edge proxy, Pi-hole, WireGuard) have no NodePorts at all (`allocateLoadBalancerNodePorts: false`), whatever this setting says. k3s' own load balancer (`profile = "single"`, or `metallb.enable = false`) needs them, so they stay there. A Service that already has NodePorts keeps them until it's recreated (`kubectl delete service <name>`; the GitOps controller makes it again), and your own NodePort or LoadBalancer Services keep theirs.

### The VPN

`vpn.enable` (on by default) runs the WireGuard server. `vpn.subnet` (`"10.0.100.0/24"`) is the VPN's own `/24`: the server is `.1`, users `.2` to `.254`, and everything VPN-related follows it. Pick one that doesn't overlap your LAN or networks your devices roam on.

Users go in `wireguardUsers`; `nixlab add-wg-user <name>` adds one, with the next free address and their keys stored:

```nix
# vars.nix
wireguardUsers.alice = {
  ip = "10.0.100.2";
  group = "admin"; # what they may reach (below)
  publicKeySecret = "alice_wg_public_key";
  allowedIPs = "0.0.0.0/0"; # what their client sends through the tunnel
  ssoUser = "alice"; # optional: single sign-on identity, shared by her devices
  description = "Alice's laptop";
  enabled = true; # false: off, without removing the entry
};
```

- **`group`** is enforced by the server: `admin` peers reach everything; any other group only Pi-hole, the VPN proxy and its `allowedNetworks`.
- **`ssoUser`** (optional) is who the peer is to [single sign-on](./sso.md), by default its name: give a person's devices the same one, and every app sees one account. Not `admin` or `nixlab`.
- **`allowedIPs`** should stay within what the group allows: a full tunnel (`"0.0.0.0/0"`) only makes sense for `admin`, since other peers' internet traffic would be dropped. See [Choosing AllowedIPs](./wireguard.md#choosing-allowedips).

### `vpn.groups`

Changes to the access groups, merged over the built-in ones (`admin`: everything; `family`: `lan.subnet`; `friends`, `guests`: only DNS and home services through the VPN proxy). Add groups the same way. See [VPN Users: Access groups](./wireguard.md#access-groups).

### `network.stack` and `ingress.implementation`

The pod network, and what serves the Gateway API for your apps:

| `network.stack` | Pod network | Services' fixed addresses | Network policy |
|---|---|---|---|
| `"flannel"` (default) | k3s' own flannel (VXLAN) | MetalLB (L2) | k3s' policy controller |
| `"cilium"` | [Cilium](https://cilium.io) (eBPF, VXLAN), replacing kube-proxy | Cilium's own (LB IPAM, L2 announcements), from `metallbPool` | Cilium |

Cilium needs the first master's fixed `address` (with kube-proxy gone, it reaches the API server there). Leave `metallb` off with it. The master installs Cilium first on a fresh cluster, then the GitOps controller manages it like any app. Pick it when you install: switching an existing cluster means reinstalling it.

`ingress.implementation = "cilium"` (with `network.stack = "cilium"`) replaces Traefik with Cilium's own gateway: one less app. Lan apps (`exposure = "lan"`) then get a second gateway at `lanGatewayIp`, which only your LAN, the pod network and the VPN may reach (Cilium's gateway has no per-route allow-list). Your apps' routes don't change (they're standard Gateway API). It doesn't take the edge proxy's PROXY protocol, so it's not available with `edge.enable`. **Switching on a running cluster** is this one setting: the Gateway, with its certificates, moves to the new implementation, which takes over the routes; expect a minute or two between them. VM-tested both ways (`vm-gateway-switch`).

```nix
# vars.nix
network.stack = "cilium";
ingress.implementation = "cilium"; # optional
lanGatewayIp = "192.168.1.195"; # with Cilium's gateway: the lan apps' address
nodes.mymaster.address = "192.168.1.10";
```

### `edge`

HAProxy at `nginxIp`, in front of the gateway, so one address and port 443 can serve several things. Off by default (the gateway owns `nginxIp`); on with `edge.enable` or `apps.telegram-proxy.enable`. Needs `ingress.enable`.

- `:80` goes to the gateway.
- `:443` is routed by TLS server name: `domain`, `edge.domains` and their subdomains go to the gateway; VPN-only names (`auth.<domain>`, apps with `exposure = "vpn"`) are refused; anything else goes to the Telegram proxy when it's on, otherwise the gateway.
- Each `edge.tcp` port is forwarded as raw TCP.

The gateway then only listens inside the cluster and gets each client's real address over the PROXY protocol, so access rules based on client IPs keep working (lan apps' allow-lists).

| Field | Default | |
|---|---|---|
| `edge.enable` | `false` | turn the edge proxy on |
| `edge.domains` | `[ ]` | more domains served by the gateway, e.g. `[ "example.org" ]`; apps under them are public by default |
| `edge.tcp` | `{ }` | raw TCP ports: `{ "22" = "my-ssh.my-ns.svc.cluster.local:2222"; }` |

---

## Platform layers and GitOps

*Every setting: [Reference: Platform layers and GitOps](./options/platform.md).*

### Where the cluster reads from

`gitRepository` is your repo's URL; `renderedBranch` (`"k8s-rendered"`) is the branch CI commits the rendered manifests to, created on the first run (don't edit it by hand). The GitOps controller syncs from it, and the nodes upgrade from `main`, so both must be able to read the repo: public, or with credentials (Argo CD's repository credentials; a read token for the nodes, see [Updates](./updates.md#nightly-node-upgrades)). The rendered manifests contain no secrets.

`kubernetes.enable = false` drops k3s altogether: apps run natively on their node, behind Caddy on the first master. It works on one machine or several, with no failover between them. See [Without Kubernetes](./without-kubernetes.md).

Natively, each core service can run on a node of your choice (default: the first master), by its key in `nodes` or its hostname: `gateway.node` (Caddy, the status page, DDNS, the tunnel), `pihole.node`, `vpn.node` and `monitoring.node`. Everything that points at a service follows it (the DNS your devices and VPN clients use, Pi-hole's records, the firewalls), and a node set for the gateway, Pi-hole or the VPN needs its fixed address. VPN-only apps need the VPN and the gateway on one node. With Kubernetes these settings are ignored, with a warning. See [Placing the core services](./without-kubernetes.md#placing-the-core-services).

### Platform layers

Every layer of the platform is optional and **on by default**. Turned off, nixlab leaves it out completely: its apps, its secrets (none are generated for it) and anything on the nodes for it.

| Switch | What it is | Off |
|---|---|---|
| `gitops.enable` | Argo CD (or Flux) deploys everything from the rendered branch, self-heals and prunes | k3s applies nixlab's manifests itself, from its auto-deploy directory, when the master upgrades (nightly, or `nixlab upgrade`) |
| `metallb.enable` | fixed LAN addresses for services | k3s' own load balancer: services get the nodes' addresses |
| `ingress.enable` | the gateway: `https://<app>.<domain>` | no routes for apps |
| `certManager.enable` | TLS certificates | no certificates |
| `longhorn.enable` | volumes replicated across nodes | k3s' local-path storage: a volume lives on one node (changing it on a running cluster: [move each volume](./backups.md#changing-a-volumes-storage-class)) |
| `pihole.enable` | LAN DNS with ad blocking, DNS names for apps | no LAN DNS; VPN clients use `upstreamDns` |
| `vpn.enable` | the WireGuard VPN | no VPN |

On a running cluster under Argo CD, a layer or app you turn off (in `vars.nix`, or a removed `apps/` file) is removed from the cluster with what it deployed. Volumes (PVCs), CRDs, namespaces and the Gateway are kept, and Longhorn, turned off, is left in place.

`gitops.engine` picks the controller: `"argocd"` (the default, with its web UI) or `"flux"` (no UI, lighter; `flux get kustomizations` on the master). See [Architecture: Flux](./architecture.md#flux-instead-of-argo-cd). **Switching a running cluster** is this one setting: on the next deploy the master removes the engine no longer in use (its namespace, CRDs and objects), then the new one installs itself and takes over everything as it is. Nothing the old engine deployed is deleted or recreated: Argo CD's Applications lose the finalizer that would delete their resources, and Flux's Kustomizations stop pruning, before either goes. Turning `gitops.enable` off removes both, and k3s' auto-deploy takes over. (A VM test switches a running cluster both ways: `vm-gitops-switch`.) Don't delete `argocd` or `flux-system` by hand: an engine still running deletes what its objects deployed.

Some parts need others, and `nix flake check` (and every render or node build) lists any combination that can't work, e.g. `sso.enable` needs `vpn` and `certManager`; `apps.signal-proxy` needs `ingress`, `certManager` and Cloudflare; `backups.enable` needs `longhorn`.

### A minimal cluster

Just k3s on NixOS, for orchestration and nothing else:

```nix
# vars.nix
gitops.enable = false;
metallb.enable = false;
ingress.enable = false;
certManager.enable = false;
longhorn.enable = false;
pihole.enable = false;
vpn.enable = false;
cloudflare.enable = false;
```

The nodes still get everything else nixlab does for them (impermanence, SOPS, the hardened SSH and firewall, upgrades), and your `apps/` still deploy (through k3s' auto-deploy). Keep `gitops.enable = true` to have Argo CD alone manage your apps from git. Turn layers back on one at a time as you need them.

### Changing nixlab's apps

`overrides` changes anything about nixlab's own apps (their Helm values) and the nodes (NixOS settings), over nixlab's values. See [Customizing nixlab](./customizing.md#overrides-nixlabs-own-apps-and-nodes).

---

## Built-in apps

*Every setting: [Reference: Built-in apps](./options/apps.md).*

**Catalog apps** are on with one line each, `apps.<name>.enable = true`, with `host`, `node`, `runtime` and `nixos` to adjust them: see the [App Catalog](./catalog.md). Your own apps go in `apps/` ([Adding Apps](./adding-charts.md)). Nextcloud (files, calendar, contacts, only over the VPN by default) is one of them: `apps.nextcloud.enable = true`, see [Nextcloud](./nextcloud.md). The apps below are built into nixlab.

### `sso.enable`, `sso.clients`

Single sign-on with OpenID Connect at `https://auth.<domain>`, with automatic login over the VPN, for the catalog apps that have it (Nextcloud, Forgejo, Vaultwarden) and the apps in `sso.clients`. Needs the VPN and cert-manager. See [Single Sign-On](./sso.md). For a login in front of one app that has none of its own, use `auth = true` on the app, with `auth.provider` and `auth.allowedEmails` here ([Adding Apps: Requiring a login](./adding-charts.md#requiring-a-login)).

### `statusPage.enable`

[Gatus](https://github.com/TwiN/gatus) at `https://status.<domain>`, with a monitor per app, made from your apps: nothing to list. `statusPage.exposure` (`"lan"`; also `"public"`, `"vpn"`, `"none"`) says who reaches it, like an app's `exposure`. See [Adding Apps: A status page](./adding-charts.md#a-status-page-for-your-apps).

### The proxies: `apps.signal-proxy`, `apps.telegram-proxy`

They're in the [App Catalog](./catalog.md) now, off by default (`apps.signal-proxy.enable = true`). Both run on Kubernetes only: the platform routes them in ways that have no native counterpart. Both are public by nature (they're for people elsewhere), so they take no `exposure`.
- **Signal** (`signal.<domain>`): a [Signal TLS proxy](./services.md#signal-proxy) for people where Signal is blocked. Only with `cloudflare.enable`, for a publicly trusted certificate and public DNS.
- **Telegram** (`telegram.<domain>:443`): a Telegram (MTProto) proxy with fake TLS: to anyone watching, its traffic looks like HTTPS to `www.google.com`. It shares port 443 with your websites through the [edge proxy](#edge) (turned on with it), which sends it every TLS connection that isn't for one of your domains. Needs the secret `telegram_proxy_secret`, 32 hex characters (`openssl rand -hex 16`). With Cloudflare, DDNS keeps `telegram.<domain>` pointed at your public IP; forward port 443 on your router to `nginxIp`. In Telegram, add a proxy with server `telegram.<domain>`, port `443` and secret `ee` + `telegram_proxy_secret` + `7777772e676f6f676c652e636f6d`.

Before v0.33 they were `signalProxy.enable` (on by default with Cloudflare) and `telegramProxy.enable`; those settings are now ignored (with a warning that they aren't nixlab settings).

---

## Backups and monitoring

*Every setting: [Reference: Backups and monitoring](./options/operations.md).*

### `backups`

Two kinds, usable together: **Longhorn's** backups of every volume (a whole volume back after a disk failure), and **per-app** backups (`backups.apps`: restic, one app restored to any point, no Longhorn needed, so also for a single machine). Both go to the same target.

| Field | Default | |
|---|---|---|
| `enable` | `false` | Longhorn's volume backups and the databases' (`nixlab.database`) nightly dumps |
| `target` | | `s3://<bucket>@<region>/<path>` or `nfs://<host>:/<export>` |
| `s3Endpoint` | `""` | for S3 providers other than AWS (R2, B2, MinIO, ...) |
| `schedule` / `retain` | `"0 2 * * *"` / `14` | when volume backups run (the nodes' time zone; keep it outside the upgrades' reboot window), and how many are kept |
| `dumpSchedule` | `"30 1 * * *"` | the databases' dumps (`nixlab.database`); before `schedule` |
| `offsite` | off | `{ enable; target; s3Endpoint; schedule; }`: a nightly copy of an NFS store to S3 |
| `apps` | off | `{ enable; schedule; retain; volumes; }`: per-app backups |

S3 targets need `backup_s3_access_key_id` and `backup_s3_secret_access_key` (`nixlab secrets sync` asks). Choosing a target, restoring and restore drills: [Backups & Restore](./backups.md).

### `monitoring`

| Field | Default | |
|---|---|---|
| `enable` | `false` | Prometheus, Alertmanager and the alerts |
| `flavor` | `"light"` | `"light"`: a plain Prometheus (~0.75 GB); `"full"`: the Prometheus operator and Grafana at `https://grafana.<domain>` (~1.5 GB) |
| `retention` / `storage` | `"15d"` / `"20Gi"` | how long metrics are kept, and Prometheus' volume |
| `alerts.<channel>` | off | `telegram`, `discord`, `email`, `ntfy`, `webhook`, `deadMansSwitch`: each `{ enable = true; ... }` plus its secret |

Without Kubernetes, Prometheus and Alertmanager run on the master, with the alerts that don't need Kubernetes. What you're alerted about, and setting up each channel: [Monitoring & Alerts](./monitoring.md).

---

## Power, NAS and remote access

*Every setting: [Reference: Power, NAS and remote access](./options/hardware.md).*

Each of these has its own page, with what to set up outside nixlab:

| Setting | What it does | Page |
|---|---|---|
| `ups` | a UPS on one node (NUT): every node shuts down cleanly on a power cut, the UPS's own node last | [Power](./power.md) |
| `nodes.<name>.wakeOnLan` | `nixlab wake` starts the node over the network | [Power](./power.md#wake-on-lan) |
| `nas` | a ZFS pool on a node's extra disks, SMB and NFS shares, browsable snapshots; native apps can keep their data on it (`stateOn = "nas"`) | [NAS](./nas.md) |
| `tailscale` | reach the lab through Tailscale (subnet routers), no open port needed | [Remote Access](./remote-access.md#tailscale) |
| `tunnel` | a tunnel to a small VPS (rathole), for labs behind CGNAT: the VPS's ports 80 and 443 lead to your gateway | [Remote Access](./remote-access.md#a-tunnel-to-a-vps-behind-cgnat) |

---

## `mkFlake` options

What `vars.nix` doesn't cover (more NixOS modules, more app modules, your own settings, files elsewhere) goes in your `flake.nix`'s `mkFlake` call. See [Customizing nixlab](./customizing.md#mkflake-options).
