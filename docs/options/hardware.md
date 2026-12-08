# Power, NAS and remote access

A UPS, file shares on a node's disks, and reaching the lab from outside. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


## `ups`

A UPS on one node: clean shutdown on a power cut (docs: Power). More in the [guide](../power.md).

- **`ups.driver`**: NUT's driver for the UPS (NUT's hardware list names it): usbhid-ups covers most USB UPSes.
  <br>*string*, default `"usbhid-ups"`
- **`ups.enable`**: Watch the UPS.
  <br>*boolean*, default `false`
- **`ups.node`**: The node it's plugged into: its key in nodes, or its hostname.
  <br>*null or string*, default `null`
- **`ups.port`**: NUT's port for the driver (auto: find the USB UPS).
  <br>*string*, default `"auto"`
- **`ups.shutdownAtCharge`**: Shut down at this battery charge (%), instead of when the UPS says the battery is low (often only a minute or two before it's empty).
  <br>*null or integer between 1 and 100 (both inclusive)*, default `null`


## `nas`

File shares on one node's disks (docs: NAS). More in the [guide](../nas.md).

- **`nas.enable`**: Run the NAS.
  <br>*boolean*, default `false`
- **`nas.node`**: The node with the NAS disks: its key in nodes, or its hostname.
  <br>*null or string*, default `null`
- **`nas.pool`**: The ZFS pool on its disks.
- **`nas.pool.disks`**: Its disks (erased), by /dev/disk/by-id/.
  <br>*list of string*, default `[ ]`
- **`nas.pool.layout`**: single, mirror, raidz1 or raidz2.
  <br>*string*, default `"mirror"`
- **`nas.pool.name`**: The pool's name: mounted at /&lt;name&gt;, a folder per share.
  <br>*string*, default `"tank"`
- **`nas.shares`**: The shares, by name.
  <br>*attribute set of (submodule)*, default `{ }`
- **`nas.shares.<name>.nfs`**: Also export it over NFS: every machine on your LAN gets read and write access, without a password.
  <br>*boolean*, default `false`
- **`nas.shares.<name>.readOnlyUsers`**: Of nas.users, who may only read it.
  <br>*list of string*, default `[ ]`
- **`nas.shares.<name>.users`**: Of nas.users, who may read and write it.
  <br>*list of string*, default `[ ]`
- **`nas.snapshots`**: How many automatic snapshots of the shares are kept.
- **`nas.snapshots.daily`**: Daily ones.
  <br>*unsigned integer, meaning &gt;=0*, default `30`
- **`nas.snapshots.hourly`**: Hourly ones.
  <br>*unsigned integer, meaning &gt;=0*, default `24`
- **`nas.snapshots.monthly`**: Monthly ones.
  <br>*unsigned integer, meaning &gt;=0*, default `6`
- **`nas.users`**: Who may use the shares: lowercase letters, digits and - (not root).
  <br>*list of string*, default `[ ]`


## `tailscale`

Remote access through Tailscale (docs: Remote Access). More in the [guide](../remote-access.md).

- **`tailscale.advertiseRoutes`**: The networks the routers advertise to the tailnet.
  <br>*list of string*, default `[ lan.subnet ]`
- **`tailscale.enable`**: Join the tailnet.
  <br>*boolean*, default `false`
- **`tailscale.loginServer`**: Your own Headscale's URL, instead of Tailscale's service.
  <br>*null or string*, default `null`
- **`tailscale.routers`**: The nodes that join it and route to your LAN: their keys in nodes, or hostnames.
  <br>*list of string*, default `lib.attrNames (lib.filterAttrs (_: n: n.master) nodes)`


## `tunnel`

A tunnel to a VPS you rent, for a lab behind CGNAT: the VPS's ports 443 and 80 reach your gateway (docs: Remote Access).

- **`tunnel.enable`**: Run the tunnel's client on the master (without Kubernetes: on the gateway's node, gateway.node).
  <br>*boolean*, default `false`
- **`tunnel.server`**: The VPS's address and the tunnel's control port (its NixOS config: nixlab.nixosModules.tunnel-server).
  <br>*string*, default `""`


