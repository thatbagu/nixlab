# WireGuard VPN

nixlab includes a WireGuard VPN server running as a Kubernetes pod (without Kubernetes, [natively](./glossary.md#native) on the master: see [Without Kubernetes](./without-kubernetes.md#the-vpn)). It provides encrypted remote access to your cluster, VPN-only [apps](./glossary.md#app), and with [single sign-on](./sso.md) automatic login by your VPN address. It needs a port forwarded on your router; if that's not possible, see [Remote Access](./remote-access.md) for Tailscale.

The VPN uses its own `/24`, `vpn.subnet` in `vars.nix` (default `10.0.100.0/24`): the server is `.1`, users get `.2` to `.254`. The examples on this page use the default; with another subnet, everything (server address, DNS records, `nixlab add-wg-user`) follows it. Pick one that doesn't overlap your LAN or networks your devices roam on.

## How it works

The WireGuard pod runs two containers (three with [SSO](./sso.md), which adds Dex):

- **wireguard**: the VPN server on UDP port 51820 (`vars.vpn.address`)
- **caddy sidecar** (with [single sign-on](./glossary.md#sso) or a VPN-only app): an HTTPS proxy on TCP port 443 (`10.0.100.1`), the only way into your [VPN-only apps](#vpn-only-apps) and into single sign-on

## VPN-only apps

Any app can be VPN-only: `exposure = "vpn"` (on `nixlab.webApp`, `nixlab.app`, `nixlab.composeApp`, `nixlab.chartApp`, or `apps.<name>.exposure` for a catalog app; the catalog's Vaultwarden and Nextcloud are VPN-only by default). Without the VPN, such an app is unreachable (Nextcloud's public share links included). Such an app gets no route through the gateway and no public DNS record. Instead:

- Caddy in the WireGuard pod serves its host on `10.0.100.1:443`, with a certificate of its own (a cert-manager `Certificate` named `vpn-<host with dashes>` in `wireguard-system`, picked by the TLS server name; Caddy restarts when any of its certificates is renewed), proxying to the app's Service inside the cluster. The app's Service stays, so your other apps still reach it.
- Pi-hole resolves its host to `10.0.100.1`; ExternalDNS leaves it alone, and the [edge proxy](./remote-access.md) refuses it.
- Caddy answers only VPN addresses (`vpn.subnet`); anyone else gets `403`. Reaching Caddy is not forwarding, so every peer can connect to it whatever its group: the address check is what decides.

`vpnGroups` lets in only some groups' users, by their VPN addresses; every other peer gets `403`:

```nix
nixlab.webApp {
  name = "photos";
  # ...
  exposure = "vpn";
  vpnGroups = [ "family" ]; # alice (admin) and the friends get 403
}
# or, for a catalog app, in vars.nix:
apps.vaultwarden.vpnGroups = [ "admin" "family" ];
```

An unknown group name is a configuration error, and so is `exposure = "vpn"` with the VPN off (`vpn.enable = false`). The device needs `10.0.100.1` in its `AllowedIPs` (the VPN's `/24` covers it) and must use the tunnel's DNS (Pi-hole). Without Kubernetes, the master's Caddy serves VPN-only apps the same way, only to the VPN, at the master's VPN address (see [Without Kubernetes](./without-kubernetes.md#the-vpn)).

## VPN subnet

The VPN uses `10.0.100.0/24`:
- `10.0.100.1` - WireGuard server (caddy sidecar also listens here)
- `10.0.100.2` and up - clients (assigned per user in `vars.wireguardUsers`)

DNS for VPN clients is `vars.dns.address` - Pi-hole blocks ads and resolves local hostnames for VPN users the same as LAN users. With Pi-hole off, it's `upstreamDns`. Without Kubernetes, Pi-hole runs on the master and VPN clients reach it at the VPN server's address (`10.0.100.1`).

## Adding a user

```bash
nixlab add-wg-user alice                  # group family, the next free address
nixlab add-wg-user alice --group admin    # another group
nixlab add-wg-user alice --ip 10.0.100.9  # an address of your choosing
```

It does the whole job (`tools/secrets/add-wg-user.nix`):

1. Adds `alice` to `wireguardUsers` in `vars.nix`, with the next free address of `vpn.subnet` (or `--ip`) and her group (`--group`, `family` by default).
2. Makes her key pair and stores it: the public key in the VPN server's Secret (`secrets/k8s/wireguard-system/wireguard-secrets.yaml`), the private key in `secrets.yaml`. If those files don't exist yet, it creates them first (`nixlab secrets sync`, or your keys and secrets as `nixlab doctor --fix` would).
3. Commits those three files and pushes them. CI re-renders, Argo CD (or Flux) delivers her public key (the `nixlab-secrets` app syncs first), updates the WireGuard ConfigMap, and the pod restarts on its own (its template carries a checksum of the config). Add `--no-commit` to review the change first and commit it yourself.
4. Prints her client config and a QR code, and saves the config as `./alice.conf`, readable only by you. Inside the repository, git ignores the file.

It refuses to edit `vars.nix` when it can't do it safely, and changes nothing: `alice` is already there, or `wireguardUsers` isn't laid out the way nixlab writes it (a line `  wireguardUsers = {` and its closing `  };`). Then edit it by hand.

The entry it writes:

```nix
# vars.nix
wireguardUsers = {
  "alice" = {
    ip              = "10.0.100.2";
    group           = "admin";          # admin | family | friends | guests
    publicKeySecret = "alice_wg_public_key";
    allowedIPs      = "10.0.100.0/24, 192.168.1.250/32";
    description     = "";
    enabled         = true;
  };
};
```

Change it as you like afterwards, for example `description`, or `ssoUser = "alice";` (the single sign-on identity, by default the user's name; her other devices can share it). A user takes only these settings (the [Settings Reference](./options/network.md#wireguardusers) lists them): a misspelled one (`enable` for `enabled`) is refused, not ignored. Each user needs an address of their own, `.2` to `.254` of `vpn.subnet` (`.1` is the server).

The config is a **split tunnel** for home services: only the VPN subnet and Pi-hole go through the tunnel. See [Choosing AllowedIPs](#choosing-allowedips) before changing it.

Send the config to the user privately: the private key in it **is** the user's identity. Anyone with the file can connect as them.

## Showing a user's config again

```bash
nixlab add-wg-user --show alice
```

It prints the config and QR code again, from the private key in `secrets.yaml`, and saves `./alice.conf` again.

## Disabling a user

Set `enabled = false` in `vars.nix`:

```nix
# vars.nix, in wireguardUsers
"alice" = {
  # ...
  enabled = false;
};
```

Commit and push.

The user's peer is removed from the WireGuard server config. Their keys are left in place (the public key in `secrets/k8s/wireguard-system/wireguard-secrets.yaml`, the private key in `secrets.yaml`), so re-enabling the user needs no new key.

## Removing a user entirely

```bash
nixlab add-wg-user --remove alice
```

It takes her entry out of `vars.nix`, her keys out of `secrets.yaml` and the VPN server's Secret, deletes `./alice.conf`, and commits and pushes. Once deployed, she can't connect any more.

## Client setup

`nixlab add-wg-user` saves the config as `<name>.conf`; send that file to the user.

### Linux (wg-quick)

```bash
sudo install -D -m 600 alice.conf /etc/wireguard/nixlab.conf

# Connect
sudo wg-quick up nixlab

# Disconnect
sudo wg-quick down nixlab

# Auto-start on boot
sudo systemctl enable wg-quick@nixlab
```

### macOS

Install the [WireGuard app](https://apps.apple.com/app/wireguard/id1451685025) from the App Store. Click the `+` button and import the `.conf` file.

### iOS / Android

Install the WireGuard app from the App Store or Google Play, add a tunnel and scan the QR code `nixlab add-wg-user` printed (`nixlab add-wg-user --show <name>` prints it again). Or use the app's "Import from file" option.

### Windows

Install [WireGuard for Windows](https://www.wireguard.com/install/). Use "Import tunnel(s) from file" and select the `.conf` file.

## Access groups

The `group` field decides what a peer may reach through the tunnel, and the WireGuard server **enforces** it (the `NIXLAB-WG-PEERS` iptables chain, in the WireGuard pod, or without Kubernetes on the master; emptied and refilled whenever the VPN restarts, so a removed or demoted user loses their access at the deploy):

- `admin` - unrestricted: LAN, cluster, internet egress through home, other peers (any group's: a restricted peer can answer an admin, but not start a connection itself). Its `allowedNetworks` isn't used: to restrict a peer, put it in another group.
- every other group - only DNS (port 53, at the clients' DNS server), the Caddy proxy (the VPN server address, port 443: single sign-on and the VPN-only apps) and the group's `allowedNetworks`. Everything else, including other peers and internet egress, is dropped. The gateway too, unless the group's networks include its address (`gateway.address`; without Kubernetes, the master's address, where Caddy serves the apps): `family`'s LAN does, `friends` and `guests` reach no apps until you give them its address.

A `group` that isn't one of these (or of `vpn.groups`) is a configuration error.

The default groups:

| Group | allowedNetworks |
|---|---|
| `family` | `lan.subnet` (your whole LAN) |
| `friends` | nothing beyond DNS and home services through the VPN proxy |
| `guests` | the same as friends |

Change them, or add groups, in `vars.nix`:

```nix
# vars.nix
vpn.groups = {
  friends.allowedNetworks = [ "192.168.1.50/32" ]; # one host on your LAN
  media = {
    description = "TV boxes";
    allowedNetworks = [ "192.168.1.60/32" ];
  };
};
```

### Choosing AllowedIPs

`AllowedIPs` in the client config decides what the device sends into the tunnel; the group decides what the server lets through.

- **Non-admin peers**: route only what the group allows, e.g. `10.0.100.0/24, <dns.address>/32` plus the group's networks. A full tunnel (`0.0.0.0/0`) on a non-admin peer sends all its internet traffic into the VPN, where it is dropped: the device loses internet while the VPN is on.
- **Admin peers**: a full tunnel (`0.0.0.0/0, ::/0`) works and protects you on untrusted Wi-Fi, at the cost of your home upload bandwidth.
- Don't add a `/24` that's commonly used by other networks (e.g. your LAN's `192.168.1.0/24`) to a device that travels: on a hotel or friend's network using the same range, its local traffic would go into the tunnel. Prefer single addresses (`/32`) for what it needs.

VPN-only names (`auth.<domain>`, apps with `exposure = "vpn"`) have no public DNS record: only Pi-hole resolves them, so make sure VPN devices really use the tunnel's DNS (turn off the browser's DNS over HTTPS, or add an exception for your domain; Windows may ask another adapter's DNS first).

Use **one config per device**: WireGuard follows one location per key, so two devices sharing a config keep knocking each other offline.

