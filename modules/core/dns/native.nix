# DNS without Kubernetes, whichever provider: the server on pihole.node,
# every name the gateway serves as a static record at the gateway's node
# (gateway.node), a vpn app's at the VPN server's address (on the same node:
# vars/derived.nix exposure.errors).
{ lib }:

{
  # What the gateway's Caddy serves (core/gateway/: every native app with a
  # host and a route, then the status page).
  routes =
    args:
    map (r: {
      hosts = [ r.host ];
      inherit (r) exposure platform;
    }) ((import ../gateway { inherit lib; }).implementations.native.routes args);

  gatewayAddress = derived: derived.core.gateway.address;
  # (One gateway natively.)
  lanGatewayAddress = _: null;
  server = derived: derived.core.pihole.address;
  # (Single sign-on is Kubernetes only.)
  vpnOnlyExtra = _: [ ];
}
