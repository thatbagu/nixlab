# The VPN on Kubernetes: a pod in the wireguard namespace
# (modules/k8s/platform/vpn/), at wireguardIp. Its init container fills in
# wg0.conf (the peers whose key is in wireguard-secrets); its PostUp puts
# the per-peer rules in WG-PEERS, a filter in front of FORWARD's accept. Its
# Caddy serves the VPN-only sites at the VPN server's address, proxying to
# the apps' Services, and single sign-on (Dex, in the same pod).
{ lib }:

{
  name = "WireGuard on Kubernetes (its pod's Caddy for the VPN-only sites)";

  enable = derived: derived.layers.vpn;

  firewall = {
    chain = "WG-PEERS";
    style = "filter";
    sourceSuffix = "";
  };

  # Each host of a route with exposure = "vpn" (lib/apps/common.nix
  # exposeRoute): no gateway route, its Service as the upstream.
  sites =
    { nixidy, ... }:
    lib.concatMap (
      e:
      map (host: {
        inherit host;
        inherit (e) upstream vpnGroups;
      }) e.hosts
    ) (lib.filter (e: e.exposure == "vpn") (lib.attrValues nixidy.nixlab.gateway.exposures));

  sso = derived: derived.features.sso;
}
