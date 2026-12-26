# Technitium DNS Server (dns.provider = "technitium"): a web UI, query log
# and DHCP-capable authoritative server like AdGuard's and Pi-hole's, but
# configured entirely through its own HTTP API (it has no config file of
# its own to render): a oneshot step after every start (natively
# ExecStartPost on technitium-dns-server.service, on Kubernetes a sidecar
# in the same pod) logs in as its admin user and calls the API to converge
# it to the lab's settings - the same script on both runtimes
# (applyScript below; native.nix, kubernetes.nix). Every name the lab serves
# becomes its own Primary zone with one A record (flat, the same shape as
# AdGuard's rewrites and Blocky's customDNS); any Primary zone the script
# doesn't recognize from the render is deleted, so a change in vars.nix
# converges fully, and a UI edit outside it (an extra zone, a changed
# record, a forwarder, a block list) is undone at the next apply, same as
# AdGuard's own UI edits don't survive its next deploy. On each runtime
# (over kubernetes.nix's and native.nix's fields):
#   kubernetes  a Deployment (one replica: its config dir is a volume, like
#               AdGuard's work dir) and a sidecar container running the
#               apply script against its own pod-local API (kubernetes.nix)
#   native      nixpkgs' services.technitium-dns-server on dns.node
#               (native.nix)
{ lib }:

rec {
  title = "Technitium DNS Server";
  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix), like Pi-hole's own.
  description = "A DNS server with a web UI and query log, configured entirely through its own HTTP API.";
  homepage = "https://technitium.com/dns/";
  # homarr-labs/dashboard-icons' svg/technitium.svg (pins/default.nix icons).
  icon = "technitium";
  # standard (docs/catalog-entries.md, "Core provider tiers"): Pi-hole is DNS's
  # core provider.
  tier = "standard";
  # (No Helm chart, no overrides.<app> of its own.)
  overrides = [ ];
  # dns.dnssec maps to its own dnssecValidation (`settings` and
  # `applyScript` below): already wired, the first of the four providers to
  # read it.
  dnssec = true;
  # Its admin password: the same Secret shape as AdGuard's and Pi-hole's,
  # generated as plain text (nixlab secrets get reads it, to log in). Unlike
  # AdGuard's, it's never hashed or templated into a config file: it's read
  # as is, by the DNS server itself on its first start
  # (DNS_SERVER_ADMIN_PASSWORD_FILE, below) and by the apply script's own
  # login call on every start (native.nix, kubernetes.nix): both read the
  # same file, never the plain value at eval time.
  adminSecret = derived: {
    namespace = derived.namespaces.technitium;
    name = "technitium-admin";
    key = "password";
    value = "technitium_admin_password";
  };

  kubernetes = none // {
    name = "Technitium DNS Server on Kubernetes (every name from the render)";
    # Its web UI, routed by the gateway (http://technitium.home,
    # http://technitium.test) and in its own hosts file, behind nixlab's
    # login (kubernetes.nix): it's an admin tool, like AdGuard's.
    selfNames = derived: [
      "technitium.home"
      "technitium.test"
      "technitium.${derived.domain}"
    ];
    # Its config dir (zones, block lists, query log, stats): a volume,
    # backed up per app.
    backupClaim = derived: {
      namespace = derived.namespaces.technitium;
      claim = "technitium-work";
    };
  };
  native = none // {
    name = "Technitium DNS Server natively (every name from the render)";
    # (No web UI route natively, as AdGuard's and Pi-hole's aren't.)
    selfNames = _: [ ];
    # (Its state is the node's: /persist.)
    backupClaim = _: null;
  };
  # Every name from its config, on both runtimes: no ExternalDNS, so no
  # records left behind to clean up; no Prometheus endpoint of its own
  # (nixpkgs has no exporter to pin, and faking one isn't worth it, the
  # same call as AdGuard's and Blocky's lack of one).
  none = {
    recordsFromRoutes = false;
    externalDns = _: _: null;
    recordsCleanup = _: null;
    metrics = null;
  };

  # Where it listens: DNS (natively 53, its own default; in its pod a port
  # a user may open, the Service maps 53 to it, as AdGuard's and Blocky's
  # pods do) and HTTP (its web console and API, also 5380 by default).
  ports = {
    dns = 53;
    podDns = 1053;
    http = 5380;
  };

  # upstreamDns and Technitium's own forwarder address format both take a
  # plain "<address>:<port>" (Pi-hole's and dnsmasq's "<address>#<port>"
  # way, which upstreamDns accepts, with an IPv6 address in brackets): the
  # same conversion as Blocky's and AdGuard's.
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

  # The desired state the apply script converges Technitium to (not a
  # config file: it has none, see this file's header). lists: where each
  # of dns.blocklists is read from, resolved by the caller the same way
  # Blocky's and AdGuard's `lists` are (a file:// path to nixpkgs' copy
  # natively - Technitium's block list zone manager reads a file:// list
  # straight off disk, the same hosts-file format as its http(s)
  # downloads - or the URL itself in the cluster); webAddress: where its
  # web console (and API) listens, "0.0.0.0" in the cluster (behind its
  # own Service, as AdGuard's httpAddress is in the cluster) or "127.0.0.1"
  # natively (on the node only, as Blocky's API and AdGuard's console are
  # natively); dnsEndpoint: its DNS protocol's own bind address and port
  # ("address:port", one or several comma separated) - always given
  # explicitly, so the apply script always declares it: Technitium's own
  # default (0.0.0.0:53,[::]:53) natively, the pod's unprivileged podDns in
  # the cluster. dnssecValidation: dns.dnssec (core/dns/default.nix's
  # `for`; on by default), declared explicitly for the same reason as
  # dnsEndpoint and blockingType below: Technitium's own factory default is
  # also true, but relying on that would leave it to whichever version
  # happens to ship it, not nixlab's own default. Pi-hole and AdGuard Home
  # map the same setting to their own validation (../pihole/contract.nix,
  # ../adguard/contract.nix); Blocky has none to map it to. Left on against
  # an upstream that doesn't itself support DNSSEC (EDNS, DS/DNSKEY), it
  # fails every forwarded lookup, signed or not (DNSSEC validation support, the
  # project's own wiki: it validates independently even behind a forwarder,
  # never just trusting its AD bit) - turn dns.dnssec off if upstreamDns
  # doesn't support it.
  settings =
    {
      dns,
      lists,
      webAddress,
      httpPort,
      dnsEndpoint,
    }:
    {
      inherit (dns) records;
      forwarders = map upstream dns.upstreams;
      dnssecValidation = dns.dnssec;
      blockListUrls = lists;
      webServiceLocalAddresses = webAddress;
      webServiceHttpPort = httpPort;
      dnsServerLocalEndPoints = dnsEndpoint;
    };

  # The oneshot step that converges Technitium to `settings` above, through
  # its own HTTP API (this file's header): the exact same script text,
  # natively (ExecStartPost, native.nix) and on
  # Kubernetes (a sidecar container sharing the pod's network namespace,
  # kubernetes.nix) - both reach it the same way
  # (127.0.0.1, its web console's own port, never remapped: unlike the DNS
  # port, it isn't privileged). Everything that differs between the two
  # runtimes is supplied from outside the script: `settings` above
  # (Nix-rendered into it here, as Blocky's and AdGuard's own settings are
  # rendered into their config), and $NIXLAB_TECHNITIUM_PASSWORD_FILE
  # (its environment, set by the caller) - a path readable by whichever
  # process runs this (natively LoadCredential's $CREDENTIALS_DIRECTORY,
  # on Kubernetes the admin Secret mounted as a file) holding the admin
  # password in plain text, the same file Technitium itself reads at its
  # own first start (DNS_SERVER_ADMIN_PASSWORD_FILE): the password is
  # never a Nix value here, so it's never in the Nix store or git. Needs
  # curl and jq on $PATH (native: systemd.services.<unit>.path;
  # Kubernetes: nixlab.images.curl-jq, the same image ddns.nix runs its
  # own script in).
  applyScript =
    settings:
    let
      csv = xs: lib.concatStringsSep "," xs;
      recordsJson = builtins.toJSON settings.records;
    in
    ''
      set -eu

      base="http://127.0.0.1:${toString settings.webServiceHttpPort}"
      pass="$(cat "$NIXLAB_TECHNITIUM_PASSWORD_FILE")"

      # The DNS server has just started: its web service may not be up yet.
      # Each try logs in fresh (Technitium has no "am I up" call that needs
      # no auth besides this one).
      token=""
      i=0
      while [ "$i" -lt 60 ]; do
        resp="$(curl -fsS --data-urlencode "user=admin" --data-urlencode "pass=$pass" --data-urlencode includeInfo=false "$base/api/user/login" 2>/dev/null || true)"
        token="$(printf '%s' "$resp" | jq -r '.token // empty' 2>/dev/null || true)"
        [ -n "$token" ] && break
        i=$((i + 1))
        sleep 1
      done
      if [ -z "$token" ]; then
        echo "nixlab: Technitium's API never answered a login" >&2
        exit 1
      fi

      # Technitium's API answers every call with HTTP 200 (APIDOCS.md,
      # "API Response Format"): curl -f only ever catches a transport or
      # HTTP-level failure, never a rejected call (an unready DNS engine,
      # a malformed field, an expired token) - that one's own "status"
      # field is the only signal, and a caller silently going on past an
      # "error" response (settings/set never actually applied, a record
      # never actually added) is exactly how the DNS server ends up not
      # answering at all. Checked here, once, for every call; a caller
      # that means to tolerate a failure (zones/create against a zone
      # that already exists) still wraps it in its own `|| true`.
      api() {
        path="$1"
        shift
        # The token goes both ways: as the Authorization header (every
        # version since 15.0, APIDOCS.md) and as its own form field (the
        # one every version, including nixpkgs' own 14.x natively,
        # accepts - APIDOCS.md calls it kept "for backward compatibility
        # reasons", not that it's required on anything recent). Native
        # and the cluster run different versions of Technitium (this
        # file's own header) off the exact same script, so it has to
        # work on both: header-only came back "Parameter 'token'
        # missing." against 14.x.
        #
        # The `|| return 1` on this line (not plain `set -e`) is
        # deliberate: callers that tolerate a failure (zones/create
        # against a zone that already exists, the readiness retries
        # below) wrap their own call in `|| true`, and a bare failing
        # command substitution here would abort the whole script before
        # any of them got the chance.
        resp="$(curl -fsS -H "Authorization: Bearer $token" --data-urlencode "token=$token" "$base$path" "$@")" || return 1
        status="$(printf '%s' "$resp" | jq -r '.status // empty' 2>/dev/null || true)"
        if [ "$status" != "ok" ]; then
          echo "nixlab: Technitium's API $path: ''${status:-no status in response} ($resp)" >&2
          return 1
        fi
        printf '%s' "$resp"
      }

      # The server's own settings: where its console listens, the DNS
      # port in the pod (Technitium's own default natively), the upstream
      # and the ad lists (a comma separated list of forwarders or URLs:
      # dns.upstreams and dns.blocklists are never empty in nixlab today).
      # blockingType: Technitium's own factory default is "NxDomain"
      # (DnsServerBlockingType's own field initializer - APIDOCS.md's
      # "AnyAddress is default" is wrong for every version this runs:
      # confirmed blocking a domain, in its own totalBlocked stat, while
      # still answering it NXDOMAIN - empty from `dig +short`, so a sinkhole
      # check waiting for an address, as Pi-hole's, AdGuard's and Blocky's
      # all return, never matches). Declared explicitly, the same reason
      # dnsEndpoint already is: for the one answer every other provider
      # already gives a blocked domain, not whichever Technitium version
      # happens to default to.
      api /api/settings/set \
        --data-urlencode "webServiceLocalAddresses=${settings.webServiceLocalAddresses}" \
        --data-urlencode "webServiceHttpPort=${toString settings.webServiceHttpPort}" \
        --data-urlencode "dnsServerLocalEndPoints=${settings.dnsServerLocalEndPoints}" \
        --data-urlencode "forwarders=${csv settings.forwarders}" \
        --data-urlencode "forwarderProtocol=Udp" \
        --data-urlencode "dnssecValidation=${if settings.dnssecValidation then "true" else "false"}" \
        --data-urlencode "enableBlocking=true" \
        --data-urlencode "blockingType=AnyAddress" \
        --data-urlencode "blockListUrls=${csv settings.blockListUrls}" \
        >/dev/null

      # blockListUrls above only schedules Technitium's own block list
      # zone for its next automatic update (APIDOCS.md: every 24 hours
      # by default) - it's never downloaded and built into the block
      # list zone just from being set, file:// included, so nothing is
      # actually blocked until the schedule catches up, hours later, far
      # outside anything nixlab's own tests (or an apply, meant to
      # converge now) wait for. Forced here instead, every run, the same
      # as Pi-hole's own nixlab-pihole-blocklist calls `pihole -g` after
      # loading its lists rather than waiting for FTL's own schedule.
      api /api/settings/forceUpdateBlockLists >/dev/null
      ${lib.optionalString (settings.blockListUrls != [ ]) ''

        # forceUpdateBlockLists above only queues the download-and-parse
        # job (APIDOCS.md: it answers "ok" the moment the job is queued,
        # not once it's done) - blocking isn't actually in effect until it
        # finishes, same gap as blockListUrls itself above, so waited out
        # the same way: the dashboard's own stats call (APIDOCS.md, "Get
        # Stats": blockListZones, the count of domains actually loaded
        # into the block zone), which is zero until the job completes,
        # whatever the lists, rather than guessed with a sleep. Not fatal
        # if it doesn't finish in time (round 9: it never does when a
        # list's own host is unreachable - an offline VM test's stand-in
        # upstream, or a transient outage against a real one - and failing
        # the whole apply over it took the listener move above down with
        # it too, every time Kubernetes retried this script from
        # scratch): blocking catches up once the list is reachable, same
        # as Blocky's and AdGuard's own "fast, not fatal" loading.
        loaded=0
        i=0
        while [ "$i" -lt 60 ]; do
          loaded="$(api /api/dashboard/stats/get --data-urlencode "type=LastHour" 2>/dev/null | jq -r '.response.stats.blockListZones // 0' 2>/dev/null || true)"
          [ "''${loaded:-0}" -gt 0 ] 2>/dev/null && break
          i=$((i + 1))
          sleep 1
        done
        if ! [ "''${loaded:-0}" -gt 0 ] 2>/dev/null; then
          echo "nixlab: Technitium's block list zone hasn't loaded yet (not fatal: it'll catch up)" >&2
        fi
      ''}

      # settings/set above just told Technitium's own DNS engine (not
      # only the web/login API, already confirmed up above) to rebind its
      # listener and reload its zone manager: on a server that's either
      # still coming up for the first time or mid-rebind from that same
      # call, the zone list below can come back without a "zones" field
      # for a moment (a bare `.response.zones[]`, with none, is a jq
      # error, "Cannot iterate over null"). Retried within the same kind
      # of bound as the login above, rather than trusted on the first
      # try; a fresh server always has its own built-in zones (localhost,
      # the reverse zones), so a real, ready response is never empty.
      zones=""
      i=0
      while [ "$i" -lt 60 ]; do
        zones="$(api /api/zones/list 2>/dev/null | jq -c '.response.zones // empty' 2>/dev/null || true)"
        [ -n "$zones" ] && break
        i=$((i + 1))
        sleep 1
      done
      if [ -z "$zones" ]; then
        echo "nixlab: Technitium's zones API never came up" >&2
        exit 1
      fi

      # Every name the lab serves (dns.records): a Primary zone of its own
      # (flat, like AdGuard's rewrites and Blocky's customDNS), its A
      # record overwritten every time (idempotent: re-running converges,
      # and recreates one that's missing).
      records=${lib.escapeShellArg recordsJson}
      printf '%s' "$records" | jq -c '.[]' | while IFS= read -r rec; do
        name="$(printf '%s' "$rec" | jq -r .name)"
        address="$(printf '%s' "$rec" | jq -r .address)"
        api /api/zones/create --data-urlencode "zone=$name" --data-urlencode "type=Primary" >/dev/null 2>&1 || true
        api /api/zones/records/add --data-urlencode "domain=$name" --data-urlencode "zone=$name" \
          --data-urlencode "type=A" --data-urlencode "ipAddress=$address" --data-urlencode overwrite=true >/dev/null
      done

      # A Primary zone nixlab no longer declares (vars.nix changed, or a
      # route went): removed, the same "declarative, nothing left behind"
      # model as AdGuard's full rewrite replacement. Never an internal zone
      # (Technitium's own built-ins: localhost, the reverse zones). Lists
      # again (zone creation above can have added one that $zones, listed
      # before it, wouldn't have yet).
      declared="$(printf '%s' "$records" | jq -r '.[].name')"
      api /api/zones/list | jq -r '.response.zones // [] | .[] | select(.internal==false and .type=="Primary") | .name' | \
      while IFS= read -r zone; do
        [ -z "$zone" ] && continue
        if printf '%s\n' "$declared" | grep -qxF "$zone"; then
          continue
        fi
        api /api/zones/delete --data-urlencode "zone=$zone" >/dev/null
      done

      api /api/user/logout >/dev/null 2>&1 || true
    '';
}
