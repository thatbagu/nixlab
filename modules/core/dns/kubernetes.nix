# DNS on Kubernetes, whichever provider: the server at dns.address (the
# network stack's LoadBalancer address), the gateway's routes as Kubernetes
# has them. Pi-hole takes routed names from ExternalDNS (pihole.nix:
# recordsFromRoutes), every other provider as records here: at the address
# Kubernetes gives the gateway (gateway.address, or lanGatewayIp for lan
# apps on Cilium's lan Gateway), the VPN-only ones at the VPN's proxy.
{ lib }:

{
  # The gateway's routes (core/gateway/: every route's exposure, as
  # lib/apps/common.nix exposeRoute registers them); nixlab's own pages
  # (Pi-hole's, Grafana's, ...) are platform ones.
  routes =
    args:
    map (r: {
      hosts = [ r.host ];
      inherit (r) exposure platform;
    }) ((import ../gateway { inherit lib; }).implementations.kubernetes.routes args);

  # The gateway's address (the edge proxy's, with edge.enable: in front of
  # it at the same address); none without the gateway.
  gatewayAddress = derived: if derived.layers.ingress then derived.ipPools.gateway else null;
  # With Cilium's gateway, lan apps are on a Gateway of their own
  # (modules/k8s/platform/core/gateway.nix lanGateway).
  lanGatewayAddress =
    derived:
    if derived.layers.ingress && derived.gatewayImplementation == "cilium" then
      derived.ipPools.lanGateway
    else
      null;
  server = derived: derived.ipPools.dns;
  # Single sign-on is served only by the VPN proxy.
  vpnOnlyExtra = derived: lib.optional derived.features.sso derived.sso.host;
}
