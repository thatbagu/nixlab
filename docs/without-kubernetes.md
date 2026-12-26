# Without Kubernetes

Haven't chosen yet? See [the full comparison](./choices.md#kubernetes-or-not) for every difference, side by side.

For one small machine, Kubernetes can be more than you need. With

```nix
# vars.nix
kubernetes.enable = false;
```

the [nodes](./glossary.md#node) don't run k3s at all. Every [app](./glossary.md#app) runs [natively](./glossary.md#native), as a NixOS service or a container under Podman (`nixlab.app` with `runtime = "native"`, see [Adding Apps](./adding-charts.md)), and Caddy on the (first) master serves each one at `https://<app>.<domain>`:
- **With Cloudflare,** with Let's Encrypt certificates over DNS-01, using the same Cloudflare token.
- **Without,** with Caddy's own internal certificate authority. Devices trust it once: its root is `/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt` on the master.

```nix
# apps/jellyfin.nix
{ nixlab, ... }:
nixlab.app {
  name = "jellyfin";
  port = 8096;
  image = "docker.io/jellyfin/jellyfin:10.11.0";
  state."/config" = "10Gi";
  runtime = "native";
  node = "mymaster";
}
```

Lan apps (`exposure = "lan"`, the default) answer only `lan.subnet`, `vpn.subnet` and the master itself; Caddy refuses everyone else, any global IPv6 address included, with 403. Public apps answer anyone, and with Cloudflare get a DDNS record at your public IP. See [Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure).

It works on several machines too. Each app runs on its `node`, and Caddy on the first master (or the node [you choose](#placing-the-core-services)) proxies to it; on the other machines, an app's port accepts only the gateway's address, and node-exporter (with monitoring) only the monitoring node's. There's no failover: when a machine is down, its apps are down until it's back.

## Placing the core services

The [core services](./glossary.md#core-service) run on the first master (by hostname) unless you say otherwise. Each has a setting naming its node, by its key in `nodes` or its hostname:

| Setting | What runs there | What follows it |
|---|---|---|
| `gateway.node` | Caddy (every app's route), the status page, DDNS, the tunnel's client | your router's 80/443 forwards; Pi-hole's records (every app's name); the apps' firewalls (each app's port accepts this node's address only) |
| `dns.node` | Pi-hole | your devices' DNS (point your router's DHCP DNS here); VPN clients' DNS (`vars.vpn.dns`) |
| `vpn.node` | WireGuard | your router's UDP 51820 forward |
| `monitoring.node` | Prometheus and Alertmanager | the exporters' firewalls (9100 and 9633 accept this node's address only) |

```nix
# vars.nix: Pi-hole on the small always-on box, the rest on the master
dns = {
  enable = true;
  node = "pi";
};
```

- A node you set for the gateway, Pi-hole or the VPN needs its fixed address (`nodes.<name>.address`): your router and your devices point there. A name that isn't one of your nodes is refused, with the setting's name.
- VPN clients' DNS is Pi-hole: through the tunnel at the VPN server's address (`10.0.100.1`) when both run on one node, else at Pi-hole's node's address (forwarded by the VPN node; restricted groups may reach it on port 53).
- VPN-only apps (`exposure = "vpn"`) are served by the gateway's Caddy at the VPN server's address, so they need the VPN and the gateway on one node: with `vpn.node` and `gateway.node` apart, the build stops and says so (set both to the same node, or make the apps `"lan"`). Without VPN-only apps the two can be apart: VPN users reach the gateway over the LAN, forwarded by the VPN node.
- The status page and DDNS go with the gateway (Gatus is served by its Caddy; DDNS only needs the router's public IP, from any node).
- `nixlab status` lists which node runs each.
- With Kubernetes these settings don't apply (k3s schedules the services, at the addresses `gateway.address`, `dns.address` and `vpn.address`): setting one is a warning, and it's ignored, so a [lab](./glossary.md#lab) can keep it while switching back and forth.

Unit-tested (each service moved, what follows it, the refusals); `vm-no-kubernetes-multi` runs Pi-hole on the worker: names resolve there, to the gateway on the master, which serves the app.

## What you keep

- **Your apps, routed and with certificates,** from the same app files.
- **The [App Catalog](./catalog.md):** catalog apps run natively from their NixOS modules (`apps.jellyfin.enable = true;`).
- **Their data:** kept across reboots, backed up with restic to the same target (`backups`), or on the NAS (`stateOn = "nas"`).
- **Their secrets,** from `secrets/k8s/` as usual (`secretEnv`).
- **The rest of the node side:** nightly or continuous upgrades, impermanence, disk encryption, the NAS, the UPS.

## What's not there (yet)

The platform's Kubernetes layers don't run, and have no native replacement yet:
- **Dex:** needs Kubernetes (it's the VPN pod's own). [Authelia](./sso.md#authelia) runs natively instead, with catalog apps' own single sign-on (`apps.<name>.sso`) working the same way it does on Kubernetes: the client's secret is delivered the same way (sops, never the Nix store), and a login in front of your own app (`auth = true`) works on either runtime, with either provider; see the [full comparison](./choices.md#kubernetes-or-not);
- Grafana and the Kubernetes-specific alerts (backups, certificates, Longhorn);
- ExternalDNS (public DNS records for apps; DDNS above covers the VPN's).

These are turned off by default with `kubernetes.enable = false`. An app that needs Kubernetes, such as `nixlab.webApp`, `chartApp`, `composeApp` or a native app's Kubernetes [runtime](./glossary.md#runtime), stops the build with its name, so nothing is silently skipped.

This is new and experimental. It's tested in VMs, but not yet on real labs: `vm-no-kubernetes` (one machine: no k3s, a Podman app answering over HTTPS through Caddy) and `vm-no-kubernetes-multi` (two machines: both apps through the master's Caddy, the worker's app never on its own port, Pi-hole on the worker, and with the worker down, the master's app keeps working while the worker's fails) and `vm-exposure` (from outside `lan.subnet` a public app answers and a lan app refuses; from inside, both answer). The native versions of the layers above come next.

## LAN DNS

With `dns.enable = true;`, Pi-hole runs natively on the master (or `dns.node`) as your LAN's DNS server, with ad blocking (Steven Black's list, from nixpkgs, so it updates when nixlab does), and every app's name points at the gateway. Point your router's DHCP DNS at Pi-hole's node. With `dns.provider = "blocky"`, `"adguard"` or `"technitium"`, Blocky (nixpkgs' `services.blocky`), AdGuard Home (nixpkgs' `services.adguardhome`) or Technitium DNS Server (nixpkgs' `services.technitium-dns-server`, configured through its own API after every start) runs there instead, with the same names, list and upstream ([Choosing the Core](./choices.md#dns-provider-pi-hole-blocky-adguard-home-or-technitium-dns-server)).

## The VPN

With `vpn.enable = true;`, WireGuard runs natively on the master (or `vpn.node`), from the same `wireguardUsers`, groups and keys as the cluster's VPN (`nixlab add-wg-user` works the same). As on Kubernetes, an admin may reach everything and any other peer only DNS and its group's `allowedNetworks`: the master's gateway (Caddy, the apps) only when those include the master's address (`family`'s LAN does), and VPN clients' DNS is Pi-hole, at the VPN server's address when it runs on the VPN's node, else at its own node's (`upstreamDns` without Pi-hole). Changing users or groups takes effect at the deploy: the VPN restarts with its rules rebuilt. Forward UDP 51820 on your router to the VPN's node. Both are tested in a VM: an admin reaches another peer, and a family member can't.

VPN-only apps (`exposure = "vpn"`, which needs `vpn.enable` here, on the gateway's node) are served by the gateway's Caddy only to the VPN's subnet (or, with `vpnGroups`, only to those groups' users), `403` to anyone else, the master itself included (the tunnel's traffic comes from there). Every VPN peer may reach the master's VPN address (`10.0.100.1`) on 80 and 443 for them, whatever its group, and Pi-hole (when it's on) resolves their names there. Because of that opening, lan apps answer only admins at that address: other peers reach lan apps where their group's networks allow, as before. VM-tested: both peers reach a VPN-only app through the tunnel, the LAN gets 403, and `vpnGroups` lets in only its group.

## DDNS

With Cloudflare (and `cloudflare.ddns.enable`, on by default), the gateway's node keeps `vpn.<domain>` (with the VPN on) and your `cloudflare.ddns.records` pointed at your public IP: a systemd timer, `nixlab-ddns`, every 5 minutes (hourly with a static `cloudflare.publicIp`, which it writes instead of looking up). Records pinned to an address (`ip = ...`) are written as they are. It's the same script as the cluster's CronJob (`lib/network/ddns.nix`). This is unit-tested; a live test needs a Cloudflare account.

## Monitoring

With `monitoring.enable = true;`, Prometheus and Alertmanager run on the master (or `monitoring.node`), and node-exporter on every node (answering that node only). You get the alerts that don't need Kubernetes:
- a node down;
- a filesystem almost full;
- a disk failing (with the SMART exporter);
- a failed upgrade;
- a native app that stopped;
- a failed systemd unit (a restic backup, DDNS, any service) for 15 minutes.

Notifications use the same `monitoring.alerts` settings and secrets as the cluster's (Telegram, Discord, email, webhook, ntfy, the dead man's switch). There's no Grafana in this mode: Prometheus' own UI is at `http://127.0.0.1:9090` on its node (`ssh -L 9090:127.0.0.1:9090 <node>`).

## Status page

With `statusPage.enable = true;`, Gatus runs on the gateway's node at `https://status.<domain>`, with a monitor per native app (at its `healthcheck` path, `/` by default).

## Moving an app between machines

Change an app's `node` (and push) and its data goes with it, the same [handover](./glossary.md#handover) a runtime switch uses between native and Kubernetes, here between two native nodes: per-app backups to S3 (`backups.apps.enable`) carry the data, no Kubernetes needed. The node it leaves hands its data over once the app has stopped there; the node it reaches restores it before starting the app, and never starts it empty if the old node hasn't (yet). See [Moving a native app between nodes](./catalog-entries-switching.md#moving-a-native-app-between-nodes) for what happens, the marker and conflict rules, and what to do if the old node is gone for good.

This is VM-tested (`vm-native-move`, the same shape as `vm-no-kubernetes-multi`): writing data on one machine, moving the app to the other, and checking it's there (and stopped on the first).

## Switching back

Turn `kubernetes.enable` back on and the nodes run k3s again on the next deploy. Native apps keep running natively, now routed by the Kubernetes gateway. To run one on Kubernetes, set its `runtime = "kubernetes"`: with per-app backups on, its data moves along automatically, the same way as on a running cluster (see [Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)).
