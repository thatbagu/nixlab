{
  lib,
  pkgs,
  config,
  userVars,
  ...
}:

let
  vars = userVars;
in
{
  # Prometheus (in the cluster) scrapes every node's exporters (node-exporter
  # 9100, SMART 9633; with Cilium its agent's metrics, 9962:
  # NetworkPolicyDrops) at the node's address. Only its own node's arrive over
  # the trusted pod network; the others' come masqueraded from another node's
  # LAN address: so from the nodes' addresses, or the LAN when a node has none
  # (found by mDNS). Without Kubernetes, the master scrapes them
  # (native-monitoring allows its address only).
  #
  # lib.mkOrder config.nixlab.order.base: explicit merge order
  # (lib/helpers/order.nix, given as a config option: lib/build/mk-nixlab.nix,
  # not the `nixlab` module argument, which VM tests' extra nodes give only
  # as _module.args, unusable by a module reached through `imports`) for
  # extraInputRules, written from several files; this one is
  # configuration.nix's own (not a separate import), so it concatenates
  # last. (Nested inside mkIf, not the other way round: the module system
  # only discharges mkIf's condition before reaching the mkOrder wrapper.)
  networking.firewall.extraInputRules =
    let
      nodes = lib.attrValues vars.nodes;
      sources =
        if lib.all (n: (n.address or null) != null) nodes then
          map (n: n.address) nodes
        else
          [ vars.lan.subnet ];
      ports = lib.concatStringsSep ", " (
        [
          "9100"
          "9633"
        ]
        ++ lib.optional (vars.network.stack == "cilium") "9962"
      );
    in
    lib.mkIf (vars.monitoring.enable && vars.kubernetes.enable) (
      lib.mkOrder config.nixlab.order.base ''
        ip saddr { ${lib.concatStringsSep ", " sources} } tcp dport { ${ports} } accept
      ''
    );
  # Once, when a node moves from an older nixlab's iptables firewall: its
  # chains and nixlab's own (the NodePort and container-port guards), which
  # stopping the old firewall leaves behind (until a reboot). Every jump to
  # them goes, then the chain; nothing else is touched. (A no-op since.)
  systemd.services.nftables = {
    path = [
      pkgs.iptables
      pkgs.gnused
    ];
    preStart = ''
      gone() {
        for t in iptables ip6tables; do
          $t -w -t "$1" -S 2>/dev/null \
            | sed -n "s/^-A \(.* -j $2\)$/-D \1/p" \
            | while read -r rule; do $t -w -t "$1" $rule || true; done
          $t -w -t "$1" -F "$2" 2>/dev/null || true
          $t -w -t "$1" -X "$2" 2>/dev/null || true
        done
      }
      for c in nixos-drop nixos-fw nixos-fw-accept nixos-fw-log-refuse nixos-fw-refuse nixlab-native; do
        gone filter "$c"
      done
      gone mangle nixos-fw-rpfilter
      gone mangle nixlab-nodeports
    '';
  };

  networking = {
    networkmanager.enable = true;
    # The firewall in nftables, in a table of its own (inet nixos-fw), which
    # nothing else writes: k3s' network policy controller (kube-router)
    # rewrites the whole iptables filter table, which undid an iptables
    # firewall's changes mid-reload. (iptables here is iptables-nft, so k3s,
    # flannel and Podman's rules sit beside it in the same nf_tables.)
    # Modules add rules with firewall.extraInputRules or a table of their
    # own (nftables.tables), never iptables commands.
    nftables.enable = true;
    firewall = {
      enable = true;
      allowedTCPPorts = [
        80
        443
      ];
      allowedUDPPorts = [
        80
        443
      ];
      allowPing = false;
      # The iptables command (iptables-nft) stays on the nodes, as with the
      # iptables firewall: k3s, flannel, kube-router and the native VPN's
      # peer chain (NIXLAB-WG-PEERS) keep their rules in iptables, and it
      # reads them (`iptables -S`). The nftables firewall only brings nft.
      extraPackages = [ pkgs.iptables ];
    };
  };
}
