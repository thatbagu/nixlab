# Power, NAS and remote access

A UPS, file shares on a node's disks, and reaching the lab from outside. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


## `ups`

A UPS on one node: clean shutdown on a power cut (docs: Power). More in the [guide](../power.md), including settings not listed here.

- **`ups.enable`**: Watch the UPS.
  <br>*boolean*, default `false`
- **`ups.node`**: The node it's plugged into: its key in nodes, or its hostname.
  <br>*null or string*, default `null`


## `nas`

File shares on one node's disks (docs: NAS). More in the [guide](../nas.md), including settings not listed here.

- **`nas.enable`**: Run the NAS.
  <br>*boolean*, default `false`
- **`nas.node`**: The node with the NAS disks: its key in nodes, or its hostname.
  <br>*null or string*, default `null`
- **`nas.pool.disks`**: Its disks (erased), by /dev/disk/by-id/.
  <br>*list of string*, default `[ ]`
- **`nas.pool.layout`**: single, mirror, raidz1 or raidz2.
  <br>*string*, default `"mirror"`
- **`nas.shares`**: The shares, by name.
  <br>*attribute set of (open submodule of attribute set of anything)*, default `{ }`
- **`nas.shares.<name>.readOnlyUsers`**: Of nas.users, who may only read it.
  <br>*list of string*, default `[ ]`
- **`nas.shares.<name>.users`**: Of nas.users, who may read and write it.
  <br>*list of string*, default `[ ]`
- **`nas.users`**: Who may use the shares: lowercase letters, digits and - (not root).
  <br>*list of string*, default `[ ]`


## `tailscale`

Remote access through Tailscale (docs: Remote Access). More in the [guide](../remote-access.md), including settings not listed here.

- **`tailscale.enable`**: Join the tailnet.
  <br>*boolean*, default `false`
- **`tailscale.routers`**: The nodes that join it and route to your LAN: their keys in nodes, or hostnames.
  <br>*list of string*, default `lib.attrNames (lib.filterAttrs (_: n: n.master) nodes)`


## `tunnel`

A tunnel to a VPS you rent, for a lab behind CGNAT: the VPS's ports 443 and 80 reach your gateway (docs: Remote Access).

- **`tunnel.enable`**: Run the tunnel's client on the master (without Kubernetes: on the gateway's node, gateway.node).
  <br>*boolean*, default `false`
- **`tunnel.server`**: The VPS's address and the tunnel's control port (its NixOS config: nixlab.nixosModules.tunnel-server).
  <br>*string*, default `""`


