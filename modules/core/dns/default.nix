# The lab's DNS, one interface for both runtimes and every provider: the
# core services' pattern (docs/architecture.md, "Core services behind one
# interface"). What the lab's DNS must serve is decided here, once, from the
# evaluated settings and the render; each implementation only says how it
# gets it there. Two axes:
#   runtime   where it runs (derived.kube):
#     kubernetes.nix  in the cluster, at piholeIp (the network stack's
#                     LoadBalancer address)
#     native.nix      on pihole.node, at its fixed address
#   provider  which DNS server (dns.provider):
#     pihole.nix      Pi-hole: the Helm chart (modules/k8s/platform/dns/
#                     pihole.nix), routed names published by ExternalDNS
#                     (externaldns.nix); natively Pi-hole FTL
#                     (modules/nixos/native/pihole), every name a record
#     blocky.nix      Blocky: stateless, every name from the render
#                     (customDNS); in the cluster modules/k8s/platform/dns/
#                     blocky.nix, natively modules/nixos/native/blocky
#     adguard.nix     AdGuard Home: a web UI and query log like Pi-hole's,
#                     but declarative (every name from the render, like
#                     Blocky); in the cluster modules/k8s/platform/dns/
#                     adguard.nix, natively modules/nixos/native/adguard
#     technitium.nix  Technitium DNS Server: a web UI and query log too,
#                     configured entirely through its own HTTP API (no
#                     config file to render): a oneshot step after every
#                     start converges it (modules/core/dns/technitium.nix
#                     applyScript); in the cluster modules/k8s/platform/
#                     dns/technitium.nix, natively modules/nixos/native/
#                     technitium
# An implementation is one provider on one runtime ("<provider>-<runtime>":
# the runtime's fields, then the provider's for that runtime over them).
# A new provider is a file here with its `kubernetes` and `native` fields
# (below), its entry in `providers`, the dns.provider value (modules/vars/
# options.nix) and its two deployments.
#
# Every implementation provides (a test checks each does):
#   name               what it's called in messages
#   provider, runtime  its place on the two axes
#   routes             { derived, nixidy, userVars } -> the routes the gateway
#                      serves on that runtime: [{ hosts; exposure; platform; }]
#                      (platform: one of nixlab's own pages, Kubernetes only)
#   recordsFromRoutes  whether routed names reach the DNS server by
#                      themselves (ExternalDNS watching the routes, at the
#                      address Kubernetes gives the gateway: Pi-hole's
#                      provider) instead of as records
#   gatewayAddress     derived -> the address routed names point at, or null
#                      (recordsFromRoutes: Kubernetes' own; no gateway)
#   lanGatewayAddress  derived -> where lan routes point instead, when
#                      they're on a gateway of their own (Cilium's lan
#                      Gateway, lanGatewayIp), or null
#   server             derived -> the DNS server's address on your LAN
#   selfNames          derived -> its own names (Pi-hole's web UI), at server
#   vpnOnlyExtra       derived -> VPN-only names that aren't app routes
#                      (single sign-on's, Kubernetes only)
# and what the rest of nixlab asks of it, instead of asking which it is:
#   title              its name in messages ("Pi-hole")
#   overrides          the apps whose Helm values vars.nix overrides.<app>
#                      changes (refused with another provider)
#   dnssec             whether it can validate DNSSEC on upstream lookups at
#                       all (a capability, not dns.dnssec's value): true for
#                       Pi-hole, AdGuard Home and Technitium DNS Server, false
#                       for Blocky (it has no support for it) - what docs/
#                       status read instead of hardcoding which provider that
#                       is
#   adminSecret        derived -> the Secret with its admin password
#                      ({ namespace; name; key; value; }), or null
#   externalDns        derived -> ExternalDNS' provider for it on Kubernetes
#                      ({ provider; env; extraArgs; secret; }: modules/k8s/
#                      platform/dns/externaldns.nix), or null (with
#                      recordsFromRoutes, never null)
#   recordsCleanup     derived -> { namespace; }: ExternalDNS' records it
#                      keeps after their route goes, removed hourly
#                      (nixlab-dns-records), or null
#   backupClaim        derived -> its volume, backed up per app
#                      ({ namespace; claim; }), or null
#   metrics            { http; path; }: Prometheus' endpoint, or null
#
# `for` puts the shared values together (the interface's other side: what
# every implementation serves, whichever provider):
#   provider           dns.provider
#   routes, vpnHosts   the routes; the vpn apps' names (sorted)
#   vpnOnly            every name served only through the VPN
#   records            [{ name; address; }]: what the DNS server serves as
#                      its own records: every route (lan/public at the
#                      gateway, vpn at the VPN server) and the VPN-only names
#                      that aren't routes, or with recordsFromRoutes, the
#                      VPN-only names alone (ExternalDNS keeps out of them)
#   upstreams          where it forwards the rest (upstreamDns)
#   dnssec             dns.dnssec: validate DNSSEC on upstreams, on by
#                       default - what each implementation maps it to is its
#                       own `dnssec` capability above, not asked here
#   blocklists         its ad lists: [{ id; title; url; }]
#   vpnDns             the DNS server VPN clients get (vars/derived.nix vpn.dns)
#   title, overrides, metrics, adminSecret, externalDns, recordsCleanup,
#   backupClaim        the implementation's (`of` gives them without a
#                      render)
{ lib }:

rec {
  runtimes = {
    kubernetes = import ./kubernetes.nix { inherit lib; };
    native = import ./native.nix { inherit lib; };
  };
  providers = {
    pihole = import ./pihole.nix { inherit lib; };
    blocky = import ./blocky.nix { inherit lib; };
    adguard = import ./adguard.nix { inherit lib; };
    technitium = import ./technitium.nix { inherit lib; };
  };
  # Every provider on every runtime: pihole-kubernetes, pihole-native, ...
  implementations = lib.concatMapAttrs (
    provider: p:
    lib.mapAttrs' (
      runtime: r:
      lib.nameValuePair "${provider}-${runtime}" (
        r
        // p.${runtime}
        // {
          inherit provider runtime;
          inherit (p)
            title
            overrides
            adminSecret
            dnssec
            ;
        }
      )
    ) runtimes
  ) providers;
  interface = [
    "name"
    "title"
    "provider"
    "runtime"
    "routes"
    "recordsFromRoutes"
    "gatewayAddress"
    "lanGatewayAddress"
    "server"
    "selfNames"
    "vpnOnlyExtra"
    "overrides"
    "dnssec"
    "adminSecret"
    "externalDns"
    "recordsCleanup"
    "backupClaim"
    "metrics"
  ];

  # Prose for docs generated from this interface later
  # (tests/unit/docs-fields.nix checks it has both). `provider`: the second
  # axis, its own switch.
  docs = {
    summary = "The lab's DNS (Pi-hole, Blocky, AdGuard Home, or Technitium DNS Server): the names it serves, decided once, on Kubernetes or natively.";
    switch = {
      kind = "downtime";
      how = "turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, the native DNS server's records give way to the cluster's (Pi-hole: ExternalDNS) at the next deploy.";
      test = null;
    };
    provider = {
      setting = "dns.provider";
      summary = "Which DNS server: Pi-hole, AdGuard Home, or Technitium DNS Server (a web UI, query log) or Blocky (stateless, every name from the render).";
      switch = {
        kind = "config-only";
        how = "change dns.provider and deploy: the new server takes the same address (piholeIp, or pihole.node's), with the same names, lists and upstream; nothing is moved. Pi-hole's, AdGuard's and Technitium's UI edits and query log don't carry over (docs/choices.md, DNS provider).";
        test = "vm-dns-provider-switch";
      };
    };
  };

  runtimeOf = derived: if derived.kube then "kubernetes" else "native";
  selected = derived: implementations."${derived.dnsProvider}-${runtimeOf derived}";

  # The vpn apps' names (exposure = "vpn"), sorted, once each.
  vpnHostsOf =
    routes:
    lib.unique (
      lib.sort lib.lessThan (lib.concatMap (r: r.hosts) (lib.filter (r: r.exposure == "vpn") routes))
    );

  # Steven Black's unified hosts list: Pi-hole's own default, which the
  # chart's Pi-hole downloads; natively, nixpkgs' copy of it (both
  # providers); Blocky in the cluster downloads it from url.
  blocklists = [
    {
      id = "stevenblack";
      title = "Steven Black";
      url = "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts";
    }
  ];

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
      lanGatewayAddress = impl.lanGatewayAddress derived;
      vpnAddress = derived.vpn.serverIp;
      vpnHosts = vpnHostsOf routes;
      vpnOnly = impl.vpnOnlyExtra derived ++ vpnHosts;
      record = address: name: { inherit name address; };
      addressOf =
        exposure:
        if exposure == "vpn" then
          vpnAddress
        else if exposure == "lan" && lanGatewayAddress != null then
          lanGatewayAddress
        else
          gatewayAddress;
    in
    {
      inherit (impl) name provider recordsFromRoutes;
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
          # (A name with nowhere to point, no gateway serving it: none.)
          lib.filter (r: r.address != null) (
            lib.concatMap (r: map (record (addressOf r.exposure)) r.hosts) routes
            ++ map (record vpnAddress) (impl.vpnOnlyExtra derived)
          );
      upstreams = [ derived.upstreamDns ];
      # dns.dnssec: on by default; impl.dnssec (this provider's own
      # capability, above) says whether it actually does anything here -
      # Pi-hole, AdGuard Home and Technitium DNS Server each map it to
      # their own setting (their own files), Blocky doesn't read it at all.
      inherit (derived) dnssec;
      vpnDns = derived.vpn.dns;
    }
    // ofImpl impl derived;

  # What the lab's DNS server needs around it, from the settings alone (no
  # render): for the Secrets, the backups, the leftovers' cleanup, the
  # tools' messages (`for` has them too).
  ofImpl = impl: derived: {
    inherit (impl) title overrides metrics;
    adminSecret = impl.adminSecret derived;
    externalDns = impl.externalDns derived;
    recordsCleanup = impl.recordsCleanup derived;
    backupClaim = impl.backupClaim derived;
  };
  of = derived: ofImpl (selected derived) derived;
}
