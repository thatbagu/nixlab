# DNS without Kubernetes: Pi-hole FTL on pihole.node
# (modules/nixos/native/pihole), every name the gateway serves as a static
# record at the gateway's node (gateway.node), a vpn app's at the VPN
# server's address (on the same node: vars/derived.nix exposure.errors).
{ lib }:

{
  name = "Pi-hole natively (static records)";

  # What the gateway's Caddy serves (modules/nixos/native/gateway, which
  # takes its routes from here): every native app with a host and a route
  # (exposure = "none": no route, no name), then the status page. `app`: the
  # native app (nixlab.nativeApps), null for the status page.
  routes =
    { nixidy, userVars, ... }:
    let
      inherit (userVars.statusPage) exposure;
    in
    map
      (a: {
        hosts = [ a.host ];
        inherit (a) exposure;
        platform = false;
        app = a;
      })
      (lib.filter (a: a.host != null && a.exposure != "none") (lib.attrValues nixidy.nixlab.nativeApps))
    ++ lib.optional (userVars.statusPage.enable && exposure != "none") {
      hosts = [ "status.${userVars.domain}" ];
      inherit exposure;
      platform = false;
      app = null;
    };

  recordsFromRoutes = false;
  gatewayAddress = derived: derived.core.gateway.address;
  server = derived: derived.core.pihole.address;
  # (No web UI route natively.)
  selfNames = _: [ ];
  # (Single sign-on is Kubernetes only.)
  vpnOnlyExtra = _: [ ];
}
