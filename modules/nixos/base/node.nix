{
  lib,
  hostname,
  userVars,
  nodeVars,
  ...
}:

let
  vars = userVars;
  node = nodeVars;
in
{
  imports = [
    ./configuration.nix
    ../native/apps
    ../native/gateway
    ../../core/dns/providers/pihole/native.nix
    ../../core/dns/providers/blocky/native.nix
    ../../core/dns/providers/adguard/native.nix
    ../../core/dns/providers/technitium/native.nix
    ../native/vpn
    ../native/monitoring
    ../extras/tunnel
  ];

  config = {
    # Every node finds the others by name without mDNS or router DNS, for the
    # nodes with a fixed address (nodes.<name>.address).
    networking.hosts = lib.listToAttrs (
      map (n: lib.nameValuePair n.address [ n.hostname ]) (
        lib.filter (n: n ? address) (lib.attrValues vars.nodes)
      )
    );

    modules = {
      # Without Kubernetes (kubernetes.enable = false), no k3s and no
      # cluster setup: apps run natively (native-apps, native-gateway).
      k3s = {
        inherit (vars.kubernetes) enable;
        inherit (node) master;
      };
      k8s.enable = node.master && vars.kubernetes.enable;
    };
  };
}
