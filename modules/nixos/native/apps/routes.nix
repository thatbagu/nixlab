# The gateway reaches a native app over the pod network, which the nodes
# trust, or from another node's address: the port is opened to the nodes
# only, not your LAN. (A container's published port is forwarded by Podman
# before the firewall's input rules see it: a forward rule here keeps it to
# the lab's own machines.)
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  shared = import ./common.nix {
    inherit
      lib
      nixlab
      config
      pkgs
      hostname
      nixidyEnv
      userVars
      derived
      secretsDir
      ;
  };
  inherit (shared)
    mine
    containerApps
    gatewayAddress
    thisAddress
    nodeAddresses
    ;
in
{
  config = lib.mkIf (mine != [ ]) {
    # Without Kubernetes the gateway is Caddy on its node (gateway.node):
    # an app on another node accepts its port from that address only.
    networking.firewall.extraInputRules = lib.mkMerge [
      (lib.mkIf (!userVars.kubernetes.enable && gatewayAddress != null && gatewayAddress != thisAddress) (
        lib.concatMapStrings (a: ''
          ip saddr ${gatewayAddress} tcp dport ${toString a.port} accept
        '') (lib.filter (a: a.host != null) mine)
      ))
      # With Kubernetes, the gateway's pods reach a NixOS-module app's port:
      # from this node over the pod network (trusted), but from another
      # node masqueraded as that node's address, which the input rules
      # accept from the nodes' fixed addresses. (A node without one
      # can't be listed: give every node its address.) A container's
      # published port is forward's (below).
      (lib.mkIf (userVars.kubernetes.enable && nodeAddresses != [ ]) (
        lib.concatMapStrings (a: ''
          ip saddr { ${lib.concatStringsSep ", " nodeAddresses} } tcp dport ${toString a.port} accept
        '') (lib.filter (a: a.nixos != null) mine)
      ))
    ];
    # Podman forwards a container's published port (DNAT) on every
    # address, so its traffic goes through forward, not the input rules:
    # from anywhere but the lab's own machines (the nodes, the pod
    # network, localhost), connections to it are dropped there. A table
    # of nixlab's own: nftables removes it with the last container app.
    networking.nftables.tables.nixlab-native = lib.mkIf (containerApps != [ ]) {
      family = "inet";
      content = ''
        chain forward {
          type filter hook forward priority filter; policy accept;
          meta l4proto tcp ct status dnat ct direction original ct original proto-dst { ${
            lib.concatMapStringsSep ", " (a: toString a.port) containerApps
          } } jump restrict
        }
        chain restrict {
          ip saddr 127.0.0.0/8 return
          ${lib.optionalString userVars.kubernetes.enable "ip saddr ${derived.gateway.podCidr} return"}
          ${lib.concatMapStrings (addr: "ip saddr ${addr} return\n") nodeAddresses}
          ip6 saddr ::1 return
          drop
        }
      '';
    };
  };
}
