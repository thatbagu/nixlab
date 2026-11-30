# The WireGuard VPN without Kubernetes (kubernetes.enable = false,
# vpn.enable = true): wg0 on the (first) master, the same users, groups and
# keys as the cluster's VPN (wireguardUsers, vpn.groups, the Secret
# wireguard-secrets in secrets/k8s/). The config is a sops template, so the
# keys never reach the Nix store. As on Kubernetes, an admin peer may reach
# everything; any other peer only DNS and its group's allowedNetworks (the
# master's gateway too, when they include its address).
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  userVars,
  secretsDir ? null,
  ...
}:

let
  vars = import ../../../vars/derive.nix userVars;
  masters = nixlab.nodes.masters userVars;
  here =
    vars.nativeVpn && masters != [ ] && (lib.head masters).hostname == hostname && secretsDir != null;

  usersCfg = import ../../../k8s/platform/vpn/users.nix {
    inherit lib vars;
    config = null;
  };
  users = lib.filterAttrs (_: u: u.enabled) usersCfg.wireguardUsers;
  groups = usersCfg.wireguardGroups;
  file = secretsDir + "/${vars.namespaces.wireguard}/wireguard-secrets.yaml";
  secret = key: {
    sopsFile = file;
    format = "yaml";
    key = "stringData/${key}";
  };
  port = 51820;

  admins = lib.filterAttrs (_: u: u.group == "admin") users;
  restricted = lib.filterAttrs (_: u: u.group != "admin") users;
  # (An unknown group is a vars.nix error: vars/derived.nix vpn.errors.)
  netsOf = u: groups.${u.group}.allowedNetworks;

  # Forwarding through the tunnel: a chain of its own, emptied and refilled
  # whenever wg0 comes up, so a removed or demoted peer loses what it had.
  # Replies first: an allowed peer's connection gets its answers back, even
  # from a peer that may not start one itself. Restricted peers reach DNS
  # (vpn.dns: the router's, when it isn't on this machine) and their
  # group's networks; admins anything.
  chain = "NIXLAB-WG-PEERS";
  peerRules = lib.concatStrings (
    [
      "iptables -A ${chain} -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT\n"
    ]
    ++ lib.mapAttrsToList (_: u: "iptables -A ${chain} -s ${u.ip}/32 -j ACCEPT\n") admins
    ++ lib.mapAttrsToList (
      _: u:
      lib.concatMapStrings
        (proto: "iptables -A ${chain} -s ${u.ip}/32 -d ${vars.vpn.dns} -p ${proto} --dport 53 -j ACCEPT\n")
        [
          "udp"
          "tcp"
        ]
      + lib.concatMapStrings (net: "iptables -A ${chain} -s ${u.ip}/32 -d ${net} -j ACCEPT\n") (netsOf u)
    ) restricted
    ++ [ "iptables -A ${chain} -j DROP\n" ]
  );

  # This machine's gateway (80/443, on any of its addresses): admins, and
  # restricted peers whose networks include the address they ask for, as
  # on Kubernetes (where the gateway is elsewhere, behind FORWARD). Kept in
  # the NixOS firewall's own chain, which it rebuilds on every change.
  gatewayRules = lib.concatStrings (
    lib.mapAttrsToList (
      _: u:
      "iptables -A nixos-fw -i wg0 -s ${u.ip}/32 -p tcp -m multiport --dports 80,443 -j nixos-fw-accept\n"
    ) admins
    ++ lib.mapAttrsToList (
      _: u:
      lib.concatMapStrings (
        net:
        "iptables -A nixos-fw -i wg0 -s ${u.ip}/32 -d ${net} -p tcp -m multiport --dports 80,443 -j nixos-fw-accept\n"
      ) (netsOf u)
    ) restricted
  );
in
{
  config = lib.mkIf here {
    sops.secrets = {
      nixlab-wg-server-key = secret "server-private-key";
    }
    // lib.mapAttrs' (
      name: u: lib.nameValuePair "nixlab-wg-peer-${name}" (secret u.publicKeySecret)
    ) users;

    sops.templates."nixlab-wg0.conf" = {
      # wg-quick reads this file at a fixed path, so its unit doesn't change
      # with the peers: restart it when the file does, or a removed peer (a
      # lost phone) keeps its access until a reboot.
      restartUnits = [ "wg-quick-wg0.service" ];
      content = ''
        [Interface]
        Address = ${vars.vpn.serverIp}/24
        ListenPort = ${toString port}
        PrivateKey = ${config.sops.placeholder.nixlab-wg-server-key}
        PostUp = ${pkgs.writeShellScript "nixlab-wg-up" ''
          PATH=${lib.makeBinPath [ pkgs.iptables ]}:$PATH
          iptables -N ${chain} 2>/dev/null || iptables -F ${chain}
          ${peerRules}
          iptables -C FORWARD -i wg0 -j ${chain} 2>/dev/null || iptables -I FORWARD 1 -i wg0 -j ${chain}
          iptables -t nat -C POSTROUTING -s ${vars.vpn.subnet} ! -o wg0 -j MASQUERADE 2>/dev/null \
            || iptables -t nat -A POSTROUTING -s ${vars.vpn.subnet} ! -o wg0 -j MASQUERADE
        ''}
        PostDown = ${pkgs.writeShellScript "nixlab-wg-down" ''
          PATH=${lib.makeBinPath [ pkgs.iptables ]}:$PATH
          iptables -D FORWARD -i wg0 -j ${chain} || true
          iptables -F ${chain} || true
          iptables -X ${chain} || true
          iptables -t nat -D POSTROUTING -s ${vars.vpn.subnet} ! -o wg0 -j MASQUERADE || true
        ''}
        ${lib.concatStrings (
          lib.mapAttrsToList (name: u: ''

            # ${name} (${u.group})
            [Peer]
            PublicKey = ${config.sops.placeholder."nixlab-wg-peer-${name}"}
            AllowedIPs = ${u.ip}/32
          '') users
        )}
      '';
    };

    networking.wg-quick.interfaces.wg0.configFile = config.sops.templates."nixlab-wg0.conf".path;
    boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
    networking.firewall.allowedUDPPorts = [ port ];
    # The master's DNS (Pi-hole, when it's on: VPN clients' DNS then), for
    # every peer; its gateway as gatewayRules say.
    networking.firewall.interfaces.wg0.allowedTCPPorts = [ 53 ];
    networking.firewall.interfaces.wg0.allowedUDPPorts = [ 53 ];
    # Pings from VPN clients (nodes don't answer them on the LAN): to check
    # a tunnel is up.
    networking.firewall.extraCommands = ''
      iptables -A nixos-fw -i wg0 -p icmp --icmp-type echo-request -j nixos-fw-accept
      ${gatewayRules}
    '';
  };
}
