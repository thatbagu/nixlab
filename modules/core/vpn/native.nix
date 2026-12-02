# The VPN without Kubernetes: wg0 on vpn.node (modules/nixos/native/vpn),
# from a sops template (the keys never reach the Nix store); its PostUp puts
# the per-peer rules in NIXLAB-WG-PEERS, which decides what's forwarded. The
# VPN-only sites are the gateway's Caddy's (modules/nixos/native/gateway),
# on the same node (vars/derived.nix exposure.errors), at the VPN server's
# address, proxying to the apps' nodes.
{ lib }:

let
  gateway = import ../gateway { inherit lib; };
in
{
  name = "WireGuard natively (the gateway's Caddy for the VPN-only sites)";

  enable = derived: derived.nativeVpn;

  firewall = {
    chain = "NIXLAB-WG-PEERS";
    style = "verdict";
    sourceSuffix = "/32";
  };

  # The gateway's routes with exposure = "vpn" (core/gateway/: the native
  # apps', the status page's), proxied to where the gateway's node reaches
  # them.
  sites =
    args:
    map (r: {
      inherit (r) host vpnGroups;
      upstream = r.target;
    }) (lib.filter (r: r.exposure == "vpn") (gateway.implementations.native.routes args));

  # (Single sign-on is Kubernetes only.)
  sso = _: false;
}
