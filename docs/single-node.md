# Single Node

The whole platform on **one machine**: a mini PC, an old laptop, a Raspberry Pi 4/5 with 4 GB or more. Set it in `vars.nix`:

```nix
# vars.nix
profile = "single";

nodes.home = {
  hostname = "home";
  master = true;
  disk = "/dev/nvme0n1";
  address = "192.168.1.20"; # required: every service is reached here
};
```

It turns off, by default, the parts that only make sense across several machines:

| | On a cluster | On one machine |
|---|---|---|
| Storage | Longhorn, 3 copies of every volume on different [nodes](./glossary.md#node) | k3s' local storage, on the node's disk |
| Service addresses | MetalLB: the gateway, Pi-hole and the VPN each get a LAN address (`gateway.address`, `dns.address`, `vpn.address`) | k3s' built-in load balancer: **all on the node's address** |
| Deploying the [apps](./glossary.md#app) | Argo CD syncs from your repo | k3s applies the manifests itself; the nightly upgrade (or `nixlab upgrade`) updates them |
| k3s' state | etcd | SQLite |

Everything else is the same: the gateway with HTTPS, Pi-hole, the VPN and [single sign-on](./glossary.md#sso), the catalog's apps, monitoring, backups, the NAS, the UPS.

## What it needs

nixlab's single-node VM test measures it on every change: k3s, the gateway, cert-manager, Pi-hole, the VPN and a small app, with the OS, use about **1.3 GB of RAM** (the platform's pods ~0.3 GB of that; the rest is k3s and the OS). Leave room for your apps: 4 GB is comfortable, 8 GB is plenty. On a cluster, Longhorn (~0.5 GB per node), MetalLB and Argo CD (~0.7 GB) add up; here they aren't there.

## Things to know

- **Your router's DNS:** point it (or your devices) at the node's address to use Pi-hole, as on a cluster with `dns.address`.
- **Pi-hole's admin page** is at `http://pihole.home/admin/` (a LAN-only name that Pi-hole itself resolves to the node), through the gateway. Checked on real hardware.
- **The edge proxy** (`edge.enable`) needs an address of its own, so it isn't available here.
- **Backups:** Longhorn's backups need Longhorn. Back up your apps with per-app backups instead.
- **Argo CD back on:** `gitops.enable = true`, if you prefer deploying from git with its dashboard (about 0.7 GB more).
- **Growing into a cluster later:** no reinstall. `nixlab grow <name> root@<its IP>` adds the second machine; this one becomes the cluster's first master in place (with Kubernetes already on, k3s moves its own state from SQLite to etcd when it restarts as the cluster's founder; MetalLB and Longhorn come on by the cluster's defaults), and your apps' data comes along. See [From one machine to a cluster](./adding-nodes.md#from-one-machine-to-a-cluster).
