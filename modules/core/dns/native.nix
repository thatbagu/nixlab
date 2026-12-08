# DNS without Kubernetes: Pi-hole FTL on pihole.node
# (modules/nixos/native/pihole), every name the gateway serves as a static
# record at the gateway's node (gateway.node), a vpn app's at the VPN
# server's address (on the same node: vars/derived.nix exposure.errors).
{ lib }:

{
  name = "Pi-hole natively (static records)";

  # What the gateway's Caddy serves (core/gateway/: every native app with a
  # host and a route, then the status page).
  routes =
    args:
    map (r: {
      hosts = [ r.host ];
      inherit (r) exposure platform;
    }) ((import ../gateway { inherit lib; }).implementations.native.routes args);

  recordsFromRoutes = false;
  gatewayAddress = derived: derived.core.gateway.address;
  server = derived: derived.core.pihole.address;
  # (No web UI route natively.)
  selfNames = _: [ ];
  # (Single sign-on is Kubernetes only.)
  vpnOnlyExtra = _: [ ];
}
