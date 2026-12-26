# The lab's DNS, one interface for both runtimes and every provider: the
# core services' pattern (docs/architecture.md, "Core services behind one
# interface"). What the lab's DNS must serve is decided here, once, from the
# evaluated settings and the render; each implementation only says how it
# gets it there. Two axes:
#   runtime   where it runs (derived.kube):
#     kubernetes.nix  in the cluster, at dns.address (the network stack's
#                     LoadBalancer address)
#     native.nix      on dns.node, at its fixed address
#   provider  which DNS server (dns.provider), each in providers/<provider>/:
#     pihole      Pi-hole: the Helm chart (kubernetes.nix), routed names
#                 published by ExternalDNS (externaldns.nix); natively
#                 Pi-hole FTL (native.nix), every name a record
#     blocky      Blocky: stateless, every name from the render (customDNS);
#                 in the cluster kubernetes.nix, natively native.nix
#     adguard     AdGuard Home: a web UI and query log like Pi-hole's, but
#                 declarative (every name from the render, like Blocky); in
#                 the cluster kubernetes.nix, natively native.nix
#     technitium  Technitium DNS Server: a web UI and query log too,
#                 configured entirely through its own HTTP API (no config
#                 file to render): a oneshot step after every start converges
#                 it (contract.nix applyScript); in the cluster
#                 kubernetes.nix, natively native.nix
# An implementation is one provider on one runtime ("<provider>-<runtime>":
# the runtime's fields, then the provider's for that runtime over them).
# A new provider is a folder in providers/ with its contract.nix (the
# `kubernetes` and `native` fields below), its entry in `providers`, the
# dns.provider value (options.nix) and its kubernetes.nix and native.nix
# deployments: each a module of the top-level evaluation, contributing to
# nixlab.modules.nixidy.dns and nixlab.modules.nixos.dns (topLevelModules
# below picks them up).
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
#   tier               "core" (the lab's default provider; exactly one) or
#                       "standard" (docs/catalog-entries.md, "Core provider tiers";
#                       the Apps page's Built-in cards, lib/build/
#                       catalog-site.nix). New providers default to
#                       "standard"
#   adminSecret        derived -> the Secret with its admin password
#                      ({ namespace; name; key; value; }), or null
#   externalDns        derived -> net (nixlab.net, its caller's own: see
#                      `of`) -> ExternalDNS' provider for it on Kubernetes
#                      ({ provider; env; extraArgs; secret; }:
#                      core/dns/records/externaldns.nix), or null (with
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
  # Every provider is a folder here (providers/<provider>/), its contract.nix
  # the interface: no hand list to keep in sync with providers/.
  # topLevelModules below derives its native.nix and kubernetes.nix from
  # this same listing.
  providers = lib.genAttrs (lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./providers)
  )) (p: import (./providers + "/${p}/contract.nix") { inherit lib; });
  # The whole DNS aspect as modules of nixlab's top-level evaluation
  # (modules/top-level.nix; docs/architecture-direction.md, step F): its
  # settings (options.nix: nixlab.modules.vars.dns), then every provider's
  # NixOS module (native.nix: nixlab.modules.nixos.dns) and nixidy module
  # (kubernetes.nix: nixlab.modules.nixidy.dns), providers/'s own lexical
  # order, then records/ - the order each class's merged module imports
  # them in. Nothing
  # else imports these files: node.nix, nixidy.nix and
  # modules/vars/options.nix each import their class's collected modules,
  # whichever features they come from.
  topLevelModules =
    let
      filesNamed =
        file:
        lib.concatMap (
          p:
          lib.optional (builtins.pathExists (./providers + "/${p}/${file}")) (./providers + "/${p}/${file}")
        ) (lib.attrNames providers);
    in
    [ ./options.nix ]
    ++ filesNamed "native.nix"
    ++ filesNamed "kubernetes.nix"
    # Where names reach DNS servers outside the lab's own: ExternalDNS
    # (Pi-hole's records, Cloudflare's) and Cloudflare DDNS, nixidy modules
    # too (nixlab.modules.nixidy.dns).
    ++ [
      ./records/externaldns.nix
      ./records/ddns.nix
    ];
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
            tier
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
    "tier"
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
        how = "change dns.provider and deploy: the new server takes the same address (dns.address, or dns.node's), with the same names, lists and upstream; nothing is moved. Pi-hole's, AdGuard's and Technitium's UI edits and query log don't carry over (docs/choices.md, DNS provider).";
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
      # Pi-hole's own externalDns (below): only its real caller
      # (core/dns/records/externaldns.nix) has it, so this merges in a null
      # one elsewhere, same as before.
      net ? null,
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
    // ofImpl impl derived net;

  # What the lab's DNS server needs around it, from the settings alone (no
  # render): for the Secrets, the backups, the leftovers' cleanup, the
  # tools' messages (`for` has them too).
  ofImpl = impl: derived: net: {
    inherit (impl) title overrides metrics;
    adminSecret = impl.adminSecret derived;
    externalDns = impl.externalDns derived net;
    recordsCleanup = impl.recordsCleanup derived;
    backupClaim = impl.backupClaim derived;
  };
  of =
    {
      derived,
      net ? null,
    }:
    ofImpl (selected derived) derived net;
}
