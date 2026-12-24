# The WireGuard VPN without Kubernetes (kubernetes.enable = false,
# vpn.enable = true): wg0 on the VPN's node (vpn.node, default the first
# master), the same users, groups and
# keys as the cluster's VPN (wireguardUsers, vpn.groups, the Secret
# wireguard-secrets in secrets/k8s/). The config is a sops template, so the
# keys never reach the Nix store. As on Kubernetes, an admin peer may reach
# everything; any other peer only DNS and its group's allowedNetworks (the
# gateway too, when they include its address): the peers and their rules are
# the VPN's (core/vpn/), the same on Kubernetes; here, how wg0 runs.
{
  lib,
  config,
  pkgs,
  hostname,
  derived,
  userVars,
  nixidyEnv,
  nixlab,
  secretsDir ? null,
  ...
}:

let
  here = derived.core.vpn.node == hostname && secretsDir != null;

  # The VPN's shared values (core/vpn/).
  vpn = nixlab.core.vpn.for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
  };
  inherit (vpn) port;
  file = secretsDir + "/${derived.namespaces.wireguard}/${vpn.keySecret}.yaml";
  secret = key: {
    sopsFile = file;
    format = "yaml";
    key = "stringData/${key}";
  };

  # Forwarding through the tunnel: a chain of its own, emptied and refilled
  # whenever wg0 comes up, so a removed or demoted peer loses what it had.
  # Replies first: an allowed peer's connection gets its answers back, even
  # from a peer that may not start one itself. Restricted peers reach DNS
  # (vpn.dns: Pi-hole, on this machine or another; the router's without
  # it) and their
  # group's networks; admins anything.
  inherit (vpn) chain;
  peerRules = lib.concatMapStrings (rule: rule + "\n") vpn.rules;

  # This machine's gateway (80/443, on any of its addresses): admins, and
  # restricted peers whose networks include the address they ask for, as
  # on Kubernetes (where the gateway is elsewhere, behind FORWARD). Kept in
  # the NixOS firewall's own chain, which it rebuilds on every change.
  gatewayRules = lib.concatStrings (
    map (u: "iifname \"wg0\" ip saddr ${u.address} tcp dport { 80, 443 } accept\n") vpn.firewall.admins
    ++ map (
      u:
      lib.concatMapStrings (
        net: "iifname \"wg0\" ip saddr ${u.address} ip daddr ${net} tcp dport { 80, 443 } accept\n"
      ) u.networks
    ) vpn.firewall.restricted
  );
in
{
  config = lib.mkIf here {
    sops.secrets = {
      nixlab-wg-server-key = secret "server-private-key";
    }
    // lib.listToAttrs (
      map (p: lib.nameValuePair "nixlab-wg-peer-${p.name}" (secret p.key.key)) vpn.peers
    );

    sops.templates."nixlab-wg0.conf" = {
      # wg-quick reads this file at a fixed path, so its unit doesn't change
      # with the peers: restart it when the file does, or a removed peer (a
      # lost phone) keeps its access until a reboot.
      restartUnits = [ "wg-quick-wg0.service" ];
      content = ''
        [Interface]
        Address = ${vpn.serverIp}/24
        ListenPort = ${toString port}
        PrivateKey = ${config.sops.placeholder.nixlab-wg-server-key}
        PostUp = ${pkgs.writeShellScript "nixlab-wg-up" ''
          PATH=${lib.makeBinPath [ pkgs.iptables ]}:$PATH
          iptables -N ${chain} 2>/dev/null || iptables -F ${chain}
          ${peerRules}
          iptables -C FORWARD -i wg0 -j ${chain} 2>/dev/null || iptables -I FORWARD 1 -i wg0 -j ${chain}
          iptables -t nat -C POSTROUTING -s ${derived.vpn.subnet} ! -o wg0 -j MASQUERADE 2>/dev/null \
            || iptables -t nat -A POSTROUTING -s ${derived.vpn.subnet} ! -o wg0 -j MASQUERADE
        ''}
        PostDown = ${pkgs.writeShellScript "nixlab-wg-down" ''
          PATH=${lib.makeBinPath [ pkgs.iptables ]}:$PATH
          iptables -D FORWARD -i wg0 -j ${chain} || true
          iptables -F ${chain} || true
          iptables -X ${chain} || true
          iptables -t nat -D POSTROUTING -s ${derived.vpn.subnet} ! -o wg0 -j MASQUERADE || true
        ''}
        ${lib.concatStrings (
          map (p: ''

            # ${p.name} (${p.group})
            [Peer]
            PublicKey = ${config.sops.placeholder."nixlab-wg-peer-${p.name}"}
            AllowedIPs = ${p.allowedIPs}
          '') vpn.peers
        )}
      '';
    };

    networking.wg-quick.interfaces.wg0.configFile = config.sops.templates."nixlab-wg0.conf".path;
    boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
    networking.firewall.allowedUDPPorts = [ port ];
    # This machine's DNS (Pi-hole, when it runs here: VPN clients' DNS
    # then), for every peer; its gateway as gatewayRules say.
    networking.firewall.interfaces.wg0.allowedTCPPorts = [ 53 ];
    networking.firewall.interfaces.wg0.allowedUDPPorts = [ 53 ];
    # Pings from VPN clients (nodes don't answer them on the LAN): to check
    # a tunnel is up.
    # lib.mkOrder (config.nixlab.order.native + 2): explicit merge order
    # (lib/helpers/order.nix, given as a config option: lib/build/mk-nixlab.nix)
    # for extraInputRules, written from several files; this one runs after
    # native/monitoring's.
    networking.firewall.extraInputRules = lib.mkOrder (config.nixlab.order.native + 2) ''
      iifname "wg0" icmp type echo-request accept
      ${gatewayRules}
    '';
  };
}
