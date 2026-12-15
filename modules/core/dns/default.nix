# The lab's DNS (Pi-hole), one interface for both runtimes: the core
# services' pattern (docs/architecture.md, "Core services behind one
# interface"). What the lab's DNS must serve is decided here, once, from the
# evaluated settings and the render; each runtime only says how it gets it
# there:
#   kubernetes.nix  Pi-hole's Helm chart (modules/k8s/platform/dns/pihole.nix),
#                   routed names published by ExternalDNS (externaldns.nix)
#   native.nix      Pi-hole FTL on pihole.node (modules/nixos/native/pihole),
#                   every name as a static record
#
# Every implementation provides (a test checks each does):
#   name               what it's called in messages
#   routes             { derived, nixidy, userVars } -> the routes the gateway
#                      serves on that runtime: [{ hosts; exposure; platform; }]
#                      (platform: one of nixlab's own pages, Kubernetes only)
#   recordsFromRoutes  whether routed names reach Pi-hole by themselves
#                      (ExternalDNS watching the routes, at the address
#                      Kubernetes gives the gateway) instead of as records
#   gatewayAddress     derived -> the address routed names point at, or null
#                      (recordsFromRoutes: Kubernetes' own)
#   server             derived -> Pi-hole's address on your LAN
#   selfNames          derived -> Pi-hole's own names (its web UI), at server
#   vpnOnlyExtra       derived -> VPN-only names that aren't app routes
#                      (single sign-on's, Kubernetes only)
#
# `for` puts the shared values together (the interface's other side: what
# both runtimes' Pi-hole serve):
#   routes, vpnHosts   the routes; the vpn apps' names (sorted)
#   vpnOnly            every name served only through the VPN
#   records            [{ name; address; }]: what Pi-hole serves as its own
#                      records: every route (lan/public at the gateway, vpn at
#                      the VPN server), or with recordsFromRoutes, the
#                      VPN-only names alone (ExternalDNS keeps out of them)
#   upstreams          where Pi-hole forwards the rest (upstreamDns)
#   blocklists         its ad lists: [{ id; title; }]
#   vpnDns             the DNS server VPN clients get (vars/derived.nix vpn.dns)
#   adminSecret        the Secret with Pi-hole's admin password (adminSecret
#                      below)
{ lib }:

rec {
  implementations = {
    kubernetes = import ./kubernetes.nix { inherit lib; };
    native = import ./native.nix { inherit lib; };
  };
  interface = [
    "name"
    "routes"
    "recordsFromRoutes"
    "gatewayAddress"
    "server"
    "selfNames"
    "vpnOnlyExtra"
  ];

  # Prose for docs generated from this interface later
  # (tests/unit/docs-fields.nix checks it has both).
  docs = {
    summary = "The lab's DNS (Pi-hole): the names it serves, decided once, on Kubernetes or natively.";
    switch = {
      kind = "downtime";
      how = "turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, Pi-hole's native records give way to ExternalDNS at the next deploy.";
      test = null;
    };
  };

  selected = derived: implementations.${if derived.kube then "kubernetes" else "native"};

  # The vpn apps' names (exposure = "vpn"), sorted, once each.
  vpnHostsOf =
    routes:
    lib.unique (
      lib.sort lib.lessThan (lib.concatMap (r: r.hosts) (lib.filter (r: r.exposure == "vpn") routes))
    );

  # Steven Black's unified hosts list: Pi-hole's own default, which the
  # chart's Pi-hole downloads; natively, nixpkgs' copy of it.
  blocklists = [
    {
      id = "stevenblack";
      title = "Steven Black";
    }
  ];

  # The Secret with Pi-hole's admin password, the same on both runtimes:
  # generated (`value`: pihole_password, modules/k8s/secrets/values.nix) into
  # secrets/k8s/<namespace>/<name>.yaml, read by the chart in the cluster
  # (modules/k8s/platform/dns/pihole.nix) and natively by sops-nix on
  # Pi-hole's node (modules/nixos/native/pihole).
  adminSecret = derived: {
    namespace = derived.namespaces.pihole;
    name = "pihole-admin";
    key = "password";
    value = "pihole_password";
  };

  # The shared values, for the settings (derived: the evaluated settings'
  # _nixlab.derived; userVars: the typed settings) and the render (nixidy:
  # its evaluated config).
  for =
    {
      derived,
      nixidy,
      userVars ? null,
    }:
    let
      impl = selected derived;
      routes = impl.routes { inherit derived nixidy userVars; };
      gatewayAddress = impl.gatewayAddress derived;
      vpnAddress = derived.vpn.serverIp;
      vpnHosts = vpnHostsOf routes;
      vpnOnly = impl.vpnOnlyExtra derived ++ vpnHosts;
      record = address: name: { inherit name address; };
    in
    {
      inherit (impl) name recordsFromRoutes;
      inherit
        routes
        vpnHosts
        vpnOnly
        gatewayAddress
        vpnAddress
        blocklists
        ;
      server = impl.server derived;
      selfNames = impl.selfNames derived;
      records =
        if impl.recordsFromRoutes then
          map (record vpnAddress) vpnOnly
        else
          lib.concatMap (
            r: map (record (if r.exposure == "vpn" then vpnAddress else gatewayAddress)) r.hosts
          ) routes;
      upstreams = [ derived.upstreamDns ];
      vpnDns = derived.vpn.dns;
      adminSecret = adminSecret derived;
    };
}
