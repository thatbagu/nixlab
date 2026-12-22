# Power, NAS and remote access

A UPS, file shares on a node's disks, and reaching the lab from outside. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


<a id="ups"></a>
## `ups`

A UPS on one node: clean shutdown on a power cut (docs: Power). More in the [guide](../power.md).

<a id="ups.driver"></a>
- **`ups.driver`**: NUT's driver for the UPS (NUT's hardware list names it): usbhid-ups covers most USB UPSes.
  <br>*string*, default `"usbhid-ups"`
<a id="ups.enable"></a>
- **`ups.enable`**: Watch the UPS.
  <br>*boolean*, default `false`
<a id="ups.node"></a>
- **`ups.node`**: The node it's plugged into: its key in nodes, or its hostname.
  <br>*null or string*, default `null`
<a id="ups.port"></a>
- **`ups.port`**: NUT's port for the driver (auto: find the USB UPS).
  <br>*string*, default `"auto"`
<a id="ups.shutdownAtCharge"></a>
- **`ups.shutdownAtCharge`**: Shut down at this battery charge (%), instead of when the UPS says the battery is low (often only a minute or two before it's empty).
  <br>*null or integer between 1 and 100 (both inclusive)*, default `null`


<a id="nas"></a>
## `nas`

File shares on one node's disks (docs: NAS). More in the [guide](../nas.md).

<a id="nas.enable"></a>
- **`nas.enable`**: Run the NAS.
  <br>*boolean*, default `false`
<a id="nas.node"></a>
- **`nas.node`**: The node with the NAS disks: its key in nodes, or its hostname.
  <br>*null or string*, default `null`
<a id="nas.pool"></a>
- **`nas.pool`**: The ZFS pool on its disks.
<a id="nas.pool.disks"></a>
- **`nas.pool.disks`**: Its disks (erased), by /dev/disk/by-id/.
  <br>*list of string*, default `[ ]`
<a id="nas.pool.layout"></a>
- **`nas.pool.layout`**: single, mirror, raidz1 or raidz2.
  <br>*string*, default `"mirror"`
<a id="nas.pool.name"></a>
- **`nas.pool.name`**: The pool's name: mounted at /&lt;name&gt;, a folder per share.
  <br>*string*, default `"tank"`
<a id="nas.shares"></a>
- **`nas.shares`**: The shares, by name.
  <br>*attribute set of (submodule)*, default `{ }`
<a id="nas.shares.<name>.nfs"></a>
- **`nas.shares.<name>.nfs`**: Also export it over NFS: every machine on your LAN gets read and write access, without a password.
  <br>*boolean*, default `false`
<a id="nas.shares.<name>.readOnlyUsers"></a>
- **`nas.shares.<name>.readOnlyUsers`**: Of nas.users, who may only read it.
  <br>*list of string*, default `[ ]`
<a id="nas.shares.<name>.users"></a>
- **`nas.shares.<name>.users`**: Of nas.users, who may read and write it.
  <br>*list of string*, default `[ ]`
<a id="nas.snapshots"></a>
- **`nas.snapshots`**: How many automatic snapshots of the shares are kept.
<a id="nas.snapshots.daily"></a>
- **`nas.snapshots.daily`**: Daily ones.
  <br>*unsigned integer, meaning &gt;=0*, default `30`
<a id="nas.snapshots.hourly"></a>
- **`nas.snapshots.hourly`**: Hourly ones.
  <br>*unsigned integer, meaning &gt;=0*, default `24`
<a id="nas.snapshots.monthly"></a>
- **`nas.snapshots.monthly`**: Monthly ones.
  <br>*unsigned integer, meaning &gt;=0*, default `6`
<a id="nas.users"></a>
- **`nas.users`**: Who may use the shares: lowercase letters, digits and - (not root).
  <br>*list of string*, default `[ ]`


<a id="tailscale"></a>
## `tailscale`

Remote access through Tailscale (docs: Remote Access). More in the [guide](../remote-access.md).

<a id="tailscale.advertiseRoutes"></a>
- **`tailscale.advertiseRoutes`**: The networks the routers advertise to the tailnet.
  <br>*list of string*, default `[ lan.subnet ]`
<a id="tailscale.enable"></a>
- **`tailscale.enable`**: Join the tailnet.
  <br>*boolean*, default `false`
<a id="tailscale.loginServer"></a>
- **`tailscale.loginServer`**: Your own Headscale's URL, instead of Tailscale's service.
  <br>*null or string*, default `null`
<a id="tailscale.routers"></a>
- **`tailscale.routers`**: The nodes that join it and route to your LAN: their keys in nodes, or hostnames.
  <br>*list of string*, default `lib.attrNames (lib.filterAttrs (_: n: n.master) nodes)`


<a id="tunnel"></a>
## `tunnel`

A tunnel to a VPS you rent, for a lab behind CGNAT: the VPS's ports 443 and 80 reach your gateway (docs: Remote Access).

<a id="tunnel.enable"></a>
- **`tunnel.enable`**: Run the tunnel's client on the master (without Kubernetes: on the gateway's node, gateway.node).
  <br>*boolean*, default `false`
<a id="tunnel.server"></a>
- **`tunnel.server`**: The VPS's address and the tunnel's control port (its NixOS config: nixlab.nixosModules.tunnel-server).
  <br>*string*, default `""`


