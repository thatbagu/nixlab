# The VPN on Kubernetes: a pod in the wireguard namespace
# (modules/k8s/platform/vpn/), at wireguardIp. Its init container fills in
# wg0.conf (the peers whose key is in wireguard-secrets); its PostUp puts
# the per-peer rules in WG-PEERS, a filter in front of FORWARD's accept. Its
# Caddy serves the VPN-only sites at the VPN server's address, proxying to
# the apps' Services, and single sign-on (Dex, in the same pod).
{ lib }:

let
  gateway = import ../gateway { inherit lib; };
in
{
  name = "WireGuard on Kubernetes (its pod's Caddy for the VPN-only sites)";

  enable = derived: derived.layers.vpn;

  firewall = {
    chain = "WG-PEERS";
    style = "filter";
    sourceSuffix = "";
  };

  # The gateway's routes with exposure = "vpn" (core/gateway/): no gateway
  # route, its Service as the upstream.
  sites =
    args:
    map (r: {
      inherit (r) host vpnGroups;
      upstream = r.target;
    }) (lib.filter (r: r.exposure == "vpn") (gateway.implementations.kubernetes.routes args));

  sso = derived: derived.features.sso;
}
