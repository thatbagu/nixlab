# The VPN pod's iptables: forwarding and NAT for the tunnel, and the
# per-peer chain. Who may reach what is the VPN's (core/vpn/: admins
# everything, every other peer only DNS and its group's allowedNetworks),
# rendered the same as natively; here, as wg0.conf's PostUp and PostDown
# lines.
{ vars, vpn }:

let
  inherit (vpn) chain;
  # The chain decides everything in from wg0 (FORWARD jumps to it first):
  # replies, admins anything, non-admin peers only Pi-hole DNS and their
  # group's allowedNetworks; everything else they send is dropped, including
  # traffic to other peers, the LAN and cluster services. Caddy (SSO, vpn
  # apps) runs inside this pod, so reaching it is INPUT, not FORWARD, and
  # stays allowed.
  peerFirewall = builtins.concatStringsSep "\n" (map (rule: "PostUp = ${rule}") vpn.rules);
in
{
  # wg0.conf's rules, after its [Interface] settings.
  rules = ''
    # Fixed PostUp/PostDown rules for container networking. Each added only if
    # missing: a container restarted in the same pod (same network namespace,
    # PostDown never ran) finds the last run's rules still there.
    PostUp = echo 1 > /proc/sys/net/ipv4/ip_forward
    PostUp = iptables -C FORWARD -i wg0 -j ACCEPT 2>/dev/null || iptables -A FORWARD -i wg0 -j ACCEPT
    PostUp = iptables -C FORWARD -o wg0 -j ACCEPT 2>/dev/null || iptables -A FORWARD -o wg0 -j ACCEPT
    PostUp = iptables -t nat -C POSTROUTING -s ${vars.vpn.subnet} ! -d ${vars.vpn.subnet} -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s ${vars.vpn.subnet} ! -d ${vars.vpn.subnet} -j MASQUERADE
    PostUp = iptables -C INPUT -p udp --dport ${toString vpn.port} -j ACCEPT 2>/dev/null || iptables -A INPUT -p udp --dport ${toString vpn.port} -j ACCEPT

    # Per-peer restrictions (see peerFirewall): the chain, emptied if it's
    # left from a run before.
    PostUp = iptables -N ${chain} 2>/dev/null || iptables -F ${chain}
    PostUp = iptables -C FORWARD -i wg0 -j ${chain} 2>/dev/null || iptables -I FORWARD 1 -i wg0 -j ${chain}
    ${peerFirewall}

    PostDown = iptables -D FORWARD -i wg0 -j ACCEPT
    PostDown = iptables -D FORWARD -o wg0 -j ACCEPT
    PostDown = iptables -t nat -D POSTROUTING -s ${vars.vpn.subnet} ! -d ${vars.vpn.subnet} -j MASQUERADE
    PostDown = iptables -D INPUT -p udp --dport ${toString vpn.port} -j ACCEPT
    PostDown = iptables -D FORWARD -i wg0 -j ${chain}
    PostDown = iptables -F ${chain}
    PostDown = iptables -X ${chain}
  '';
}
