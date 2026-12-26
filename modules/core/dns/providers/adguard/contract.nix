# AdGuard Home (dns.provider = "adguard"): a DNS server with a web UI and
# query log, like Pi-hole, but declarative (nixpkgs' services.adguardhome
# with mutableSettings = false; the chart-less Kubernetes Deployment below
# the same): its config is rendered from the lab's settings every start, so
# changes made in its own UI (lists, local records, allow and deny lists)
# don't persist past the next deploy. Every name the lab serves is in its
# config (`rewrites`: core/dns records, on both runtimes: AdGuard has no
# ExternalDNS provider, same as Blocky), with the lab's upstream and ad
# lists. On each runtime (over kubernetes.nix's and native.nix's fields):
#   kubernetes  a Deployment (one replica: its work dir, query log and
#               stats, is a volume) and its ConfigMap, copied into a
#               writable volume at start by an init container, which also
#               hashes its admin password into it (kubernetes.nix)
#   native      nixpkgs' services.adguardhome on dns.node
#               (native.nix)
# `settings` is its config (https://github.com/AdguardTeam/AdGuardHome/
# wiki/Configuration), the same on both (but where the lists come from, and
# the ports it listens on): its admin user's password is always the
# placeholder below, replaced by the real bcrypt hash at deploy time (never
# in the Nix store or git in plain text). schema_version isn't set here:
# nixpkgs' services.adguardhome defaults it to its own package's version
# natively; the Kubernetes deployment, which renders the config by itself
# (no NixOS module), sets it next to the image it pins.
{ lib }:

rec {
  title = "AdGuard Home";
  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix), like Pi-hole's above.
  description = "Network-wide DNS and ad blocking with a web UI and query log, declarative (every setting from the render).";
  homepage = "https://adguard.com/en/adguard-home/overview.html";
  # homarr-labs/dashboard-icons' svg/adguard-home.svg (pins/default.nix icons).
  icon = "adguard-home";
  # standard (docs/catalog-entries.md, "Core provider tiers"): Pi-hole is DNS's
  # core provider.
  tier = "standard";
  # (No Helm chart, no overrides.<app> of its own.)
  overrides = [ ];
  # dns.dnssec maps to AdGuard Home's own dns.enable_dnssec (`settings`
  # below, the one builder native and Kubernetes share).
  dnssec = true;
  # Its admin password: the same Secret shape as Pi-hole's (pihole-admin),
  # generated as plain text (nixlab secrets get reads it, to log in), never
  # stored hashed: AdGuard's config needs a bcrypt hash instead, computed
  # from it at deploy time (native.nix, kubernetes.nix), not here.
  adminSecret = derived: {
    namespace = derived.namespaces.adguard;
    name = "adguard-admin";
    key = "password";
    value = "adguard_admin_password";
  };

  kubernetes = none // {
    name = "AdGuard Home on Kubernetes (every name from the render)";
    # Its web UI, routed by the gateway (http://adguard.home,
    # http://adguard.test) and in its own hosts file, behind nixlab's login
    # (kubernetes.nix): it's an admin tool.
    selfNames = derived: [
      "adguard.home"
      "adguard.test"
      "adguard.${derived.domain}"
    ];
    # Its work dir (query log, stats): a volume, backed up per app.
    backupClaim = derived: {
      namespace = derived.namespaces.adguard;
      claim = "adguard-work";
    };
  };
  native = none // {
    name = "AdGuard Home natively (every name from the render)";
    # (No web UI route natively, as Pi-hole's.)
    selfNames = _: [ ];
    # (Its state is the node's: /persist.)
    backupClaim = _: null;
  };
  # No ExternalDNS provider (every name from its own config, like Blocky),
  # and no Prometheus endpoint of its own: nothing scrapes it (nixpkgs has
  # no exporter to pin, and faking one isn't worth it).
  none = {
    recordsFromRoutes = false;
    externalDns = _: _: null;
    recordsCleanup = _: null;
    metrics = null;
  };

  # Where it listens: DNS (natively 53; in its pod a port a user may open,
  # the Service maps 53 to it, as Blocky's) and HTTP (its web UI).
  ports = {
    dns = 53;
    podDns = 1053;
    http = 3000;
  };

  # upstreamDns and bootstrap_dns as AdGuard takes them: "<address>:<port>"
  # (Pi-hole's and dnsmasq's "<address>#<port>" way, which upstreamDns
  # accepts, with an IPv6 address in brackets) or an address alone.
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

  # Its web user's password in `settings` below (never the real one: no
  # secret is read at eval time), replaced with the real bcrypt hash by the
  # deployment that renders the config (natively or on Kubernetes) before
  # AdGuard starts.
  adminPasswordPlaceholder = "__NIXLAB_ADGUARD_ADMIN_PASSWORD_HASH__";

  # Its config, from core/dns `for` (dns): the lab's records, upstream and
  # ad lists. lists: where each of dns.blocklists is read from (a URL, or a
  # file on the node, as Blocky takes them); httpAddress: where its web UI
  # listens ("host:port"). Its admin user's password is always
  # adminPasswordPlaceholder: the deployment that renders this (natively or
  # on Kubernetes) replaces it with the real bcrypt hash at start, never
  # here (no secret is read at eval time).
  settings =
    {
      dns,
      lists,
      dnsPort,
      httpAddress,
      # Patterns a local (no scheme, plain path) filter's `url` must match
      # (AdGuard's own safe_fs_patterns): every list dns.blocklists gives
      # is a real URL, so this only ever matters for one added after the
      # fact (the native deployment's own store path; the Kubernetes
      # deployment's work dir, kubernetes.nix).
      safeFsPatterns ? [ ],
    }:
    {
      http.address = httpAddress;
      users = [
        {
          name = "admin";
          password = adminPasswordPlaceholder;
        }
      ];
      dns = {
        bind_hosts = [ "0.0.0.0" ];
        port = dnsPort;
        upstream_dns = map upstream dns.upstreams;
        # Only used to resolve a DoH/DoT upstream's own hostname; our
        # upstreams are plain addresses, but AdGuard still needs the list
        # (non-empty, nixpkgs' services.adguardhome asserts it with
        # mutableSettings = false): the same upstreams again.
        bootstrap_dns = map upstream dns.upstreams;
        # dns.dnssec (core/dns/default.nix `for`): AdGuard's own validation
        # setting (internal/dnsforward: EnableDNSSEC, yaml `enable_dnssec`).
        enable_dnssec = dns.dnssec;
      };
      filtering = {
        filtering_enabled = true;
        protection_enabled = true;
        # Every name the lab serves (core/dns records): the same source
        # Blocky's customDNS takes. enabled: AdGuard's own rewrite schema
        # has it (default false, same as a filter's): without it, the
        # rewrite is saved but never applied.
        rewrites = map (r: {
          domain = r.name;
          answer = r.address;
          enabled = true;
        }) dns.records;
        # A local filter's path (above) must match one of these (AdGuard's
        # own safe_fs_patterns, under `filtering`, not top-level).
        safe_fs_patterns = safeFsPatterns;
      };
      # Its ad lists (dns.blocklists), by `lists` (a URL, or a plain path on
      # the node, allowed above by safeFsPatterns: AdGuard's fetcher has no
      # file:// scheme, only "no scheme at all" for a local file): a name
      # of its own isn't needed for blocking, so it's the list's own
      # address.
      filters = lib.imap1 (i: l: {
        enabled = true;
        id = i;
        name = l;
        url = l;
      }) lists;
      log.level = "info";
    };
}
