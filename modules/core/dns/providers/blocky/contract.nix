# Blocky (dns.provider = "blocky"): a DNS proxy that blocks ads, stateless
# (no database, no volume, no UI), configured entirely from the render.
# Every name the lab serves is in its config (customDNS: core/dns records,
# on both runtimes: Blocky has no ExternalDNS provider), with the lab's
# upstream and ad lists. On each runtime (over kubernetes.nix's and
# native.nix's fields):
#   kubernetes  a DaemonSet and its ConfigMap at dns.address
#               (kubernetes.nix)
#   native      nixpkgs' services.blocky on dns.node
#               (native.nix)
# `settings` is its config, the same on both (but where the lists come
# from and the ports it listens on).
{ lib }:

rec {
  title = "Blocky";
  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix), like Pi-hole's own.
  description = "A lightweight, stateless DNS proxy that blocks ads; no UI, no volume, every name from the render.";
  homepage = "https://0xerr0r.github.io/blocky/";
  # homarr-labs/dashboard-icons' svg/blocky.svg (pins/default.nix icons).
  icon = "blocky";
  # standard (docs/catalog-entries.md, "Core provider tiers"): Pi-hole is DNS's
  # core provider.
  tier = "standard";
  # (No Helm chart, no admin password.)
  overrides = [ ];
  adminSecret = _: null;
  # dns.dnssec has no effect with Blocky: it has no DNSSEC validation
  # support at all (its own `settings` below never reads it), unlike
  # Pi-hole, AdGuard Home and Technitium DNS Server (docs/choices.md, DNS
  # provider).
  dnssec = false;

  kubernetes = none // {
    name = "Blocky on Kubernetes (every name from the render)";
    # Its API and Prometheus' /metrics: the blocky-http Service.
    metrics = {
      inherit (ports) http;
      path = "/metrics";
    };
  };
  native = none // {
    name = "Blocky natively (every name from the render)";
    # On the node only (127.0.0.1).
    metrics = {
      inherit (ports) http;
      path = "/metrics";
    };
  };
  # Every name from its config, on both runtimes: no ExternalDNS, so no
  # records left behind to clean up; no UI, no volume.
  none = {
    recordsFromRoutes = false;
    selfNames = _: [ ];
    externalDns = _: _: null;
    recordsCleanup = _: null;
    backupClaim = _: null;
  };

  # Where it listens: DNS (natively 53; in its pod a port a user may open,
  # the Service maps 53 to it) and HTTP (its API and Prometheus' /metrics).
  ports = {
    dns = 53;
    podDns = 1053;
    http = 4000;
  };

  # upstreamDns as Blocky takes it: "<address>#<port>" (Pi-hole's and
  # dnsmasq's way, which upstreamDns accepts) is "<address>:<port>" (an
  # IPv6 address in brackets).
  upstream =
    s:
    let
      m = builtins.match "(.+)#([0-9]+)" s;
      address = lib.head m;
    in
    if m == null then
      s
    else
      "${if lib.hasInfix ":" address then "[${address}]" else address}:${lib.last m}";

  # Its config (https://0xerr0r.github.io/blocky/latest/configuration/), from
  # core/dns `for` (dns): the lab's records, upstream and ad lists. lists:
  # where each of dns.blocklists is read from (a URL, or a file on the
  # node); dnsPort, httpPort: where it listens (a port, or "address:port").
  settings =
    {
      dns,
      lists,
      dnsPort,
      httpPort,
    }:
    {
      upstreams = {
        groups.default = map upstream dns.upstreams;
        # Answer at once, even with the upstream not answering yet (it's
        # tried per query).
        init.strategy = "fast";
      };
      # Every name the lab serves (a name's subdomains too: Blocky's way),
      # at its address; only A records (filterUnmappedTypes: no AAAA from
      # the upstream for them).
      customDNS = {
        filterUnmappedTypes = true;
        mapping = lib.listToAttrs (map (r: lib.nameValuePair r.name r.address) dns.records);
      };
      blocking = {
        denylists.ads = lists;
        clientGroupsBlock.default = [ "ads" ];
        blockType = "zeroIp";
        # Serve at once; the lists load in the background (a list that
        # can't be downloaded is retried at the next refresh, not fatal).
        loading.strategy = "fast";
      };
      ports = {
        dns = dnsPort;
        http = httpPort;
      };
      prometheus.enable = true;
      log.level = "info";
    };
}
