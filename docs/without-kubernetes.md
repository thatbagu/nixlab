# Without Kubernetes

For one small machine, Kubernetes can be more than you need. With

```nix
# vars.nix
kubernetes.enable = false;
```

the nodes don't run k3s at all. Every app runs natively, as a NixOS service or a container under Podman (`nixlab.app` with `runtime = "native"`, see [Adding Apps](./adding-charts.md)), and Caddy on the (first) master serves each one at `https://<app>.<domain>`:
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

It works on several machines too. Each app runs on its `node`, and Caddy on the first master proxies to it; on the other machines, an app's port and node-exporter (with monitoring) accept only the master's address. There's no failover: when a machine is down, its apps are down until it's back.

## What you keep

- **Your apps, routed and with certificates,** from the same app files.
- **The [App Catalog](./catalog.md):** catalog apps run natively from their NixOS modules (`apps.jellyfin.enable = true;`).
- **Their data:** kept across reboots, backed up with restic to the same target (`backups`), or on the NAS (`stateOn = "nas"`).
- **Their secrets,** from `secrets/k8s/` as usual (`secretEnv`).
- **The rest of the node side:** nightly or continuous upgrades, impermanence, disk encryption, the NAS, the UPS.

## LAN DNS

With `pihole.enable = true;`, Pi-hole runs natively on the master as your LAN's DNS server, with ad blocking (Steven Black's list, from nixpkgs, so it updates when nixlab does), and every app's name points at the gateway. Point your router's DHCP DNS at the master.

## The VPN

With `vpn.enable = true;`, WireGuard runs natively on the master, from the same `wireguardUsers`, groups and keys as the cluster's VPN (`nixlab add-wg-user` works the same). As on Kubernetes, an admin may reach everything and any other peer only DNS and its group's `allowedNetworks`: the master's gateway (Caddy, the apps) only when those include the master's address (`family`'s LAN does), and VPN clients' DNS is Pi-hole on the master, at the VPN server's address (`upstreamDns` without Pi-hole). Changing users or groups takes effect at the deploy: the VPN restarts with its rules rebuilt. Forward UDP 51820 on your router to the master. Both are tested in a VM: an admin reaches another peer, and a family member can't.

VPN-only apps (`exposure = "vpn"`, which needs `vpn.enable` here) are served by the master's Caddy only to the VPN's subnet (or, with `vpnGroups`, only to those groups' users), `403` to anyone else, the master itself included (the tunnel's traffic comes from there). Every VPN peer may reach the master's VPN address (`10.0.100.1`) on 80 and 443 for them, whatever its group, and Pi-hole (when it's on) resolves their names there. Because of that opening, lan apps answer only admins at that address: other peers reach lan apps where their group's networks allow, as before. VM-tested: both peers reach a VPN-only app through the tunnel, the LAN gets 403, and `vpnGroups` lets in only its group.

## DDNS

With Cloudflare (and `cloudflare.ddns.enable`, on by default), the master keeps `vpn.<domain>` (with the VPN on) and your `cloudflare.ddns.records` pointed at your public IP: a systemd timer, `nixlab-ddns`, every 5 minutes (hourly with a static `cloudflare.publicIp`, which it writes instead of looking up). Records pinned to an address (`ip = ...`) are written as they are. It's the same script as the cluster's CronJob (`lib/ddns.nix`). This is unit-tested; a live test needs a Cloudflare account.

## Monitoring

With `monitoring.enable = true;`, Prometheus and Alertmanager run on the master, and node-exporter on every node (answering the master only). You get the alerts that don't need Kubernetes:
- a node down;
- a filesystem almost full;
- a disk failing (with the SMART exporter);
- a failed upgrade;
- a native app that stopped;
- a failed systemd unit (a restic backup, DDNS, any service) for 15 minutes.

Notifications use the same `monitoring.alerts` settings and secrets as the cluster's (Telegram, Discord, email, webhook, ntfy, the dead man's switch). There's no Grafana in this mode: Prometheus' own UI is at `http://127.0.0.1:9090` on the master (`ssh -L 9090:127.0.0.1:9090 <master>`).

## Status page

With `statusPage.enable = true;`, Gatus runs on the master at `https://status.<domain>`, with a monitor per native app (at its `healthcheck` path, `/` by default).

## What's not there (yet)

The platform's Kubernetes layers don't run, and have no native replacement yet:
- single sign-on;
- Grafana and the Kubernetes-specific alerts (backups, certificates, Longhorn);
- ExternalDNS (public DNS records for apps; DDNS above covers the VPN's).

These are turned off by default with `kubernetes.enable = false`. An app that needs Kubernetes, such as `nixlab.webApp`, `chartApp`, `composeApp` or a native app's Kubernetes runtime, stops the build with its name, so nothing is silently skipped.

This is new and experimental. It's tested in VMs, but not yet on real labs: `vm-no-kubernetes` (one machine: no k3s, a Podman app answering over HTTPS through Caddy) and `vm-no-kubernetes-multi` (two machines: both apps through the master's Caddy, the worker's app never on its own port, and with the worker down, the master's app keeps working while the worker's fails) and `vm-exposure` (from outside `lan.subnet` a public app answers and a lan app refuses; from inside, both answer). The native versions of the layers above come next.

## Switching back

Turn `kubernetes.enable` back on and the nodes run k3s again on the next deploy. Native apps keep running natively, now routed by the Kubernetes gateway. To run one on Kubernetes, set its `runtime = "kubernetes"` (its data doesn't move along yet: restore it from its backup).
