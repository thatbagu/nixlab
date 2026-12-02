# DNS on Kubernetes: Pi-hole's Helm chart at piholeIp
# (modules/k8s/platform/dns/pihole.nix). Routed names reach it through
# ExternalDNS (externaldns.nix), which watches the gateway's HTTPRoutes and
# writes each name at the address Kubernetes gives the gateway (nginxIp, or
# lanGatewayIp for lan apps): dynamic, so Pi-hole's own records are only the
# names no route publishes, the VPN-only ones.
{ lib }:

{
  name = "Pi-hole on Kubernetes (names from ExternalDNS)";

  # The gateway's routes (core/gateway/: every route's exposure, as
  # lib/apps/common.nix exposeRoute registers them); nixlab's own pages
  # (Pi-hole's, Grafana's, ...) are platform ones.
  routes =
    args:
    map (r: {
      hosts = [ r.host ];
      inherit (r) exposure platform;
    }) ((import ../gateway { inherit lib; }).implementations.kubernetes.routes args);

  recordsFromRoutes = true;
  gatewayAddress = _: null;
  server = derived: derived.ipPools.pihole;
  # Its web UI, routed by the gateway (http://pihole.home, http://pihole.test)
  # and in its own hosts file.
  selfNames = derived: [
    "pihole.home"
    "pihole.test"
    "pihole.${derived.domain}"
  ];
  # Single sign-on is served only by the VPN proxy.
  vpnOnlyExtra = derived: lib.optional derived.features.sso derived.sso.host;
}
