# The gateway without Kubernetes (vars.nix kubernetes.enable = false): Caddy
# on the gateway's node (gateway.node, default the first master) serves
# every native app at https://<host>, proxying to the node it runs on. The
# status page and DDNS run there too. Certificates: with Cloudflare, Let's
# Encrypt over DNS-01 (security.acme, the token from the same secrets/k8s/
# file the cluster would use); otherwise Caddy's own internal CA (devices
# trust it once:
# /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt).
# (The DNS server, which points every app's name here, has its own node:
# dns.node.)
# Apps with exposure = "vpn" (it needs the VPN on this node, vpn.enable and
# vpn.node = gateway.node: vars/derived.nix exposure.errors): Caddy
# answers them only to the VPN's subnet (or their vpnGroups' users), and
# every VPN peer may reach this machine's VPN address on 80/443 for them.
# Apps with auth = true: Caddy asks the login first (forward_auth), after
# the site's own allow-list, as Traefik's middleware does on Kubernetes:
# oauth2-proxy here, at login.<domain>, with the same provider, Secret
# (secrets/k8s/auth/oauth2-proxy.yaml) and allowed emails. Without a
# session you're sent to log in; logged in as anyone else, refused. If the
# login is down, the app is unreachable (Caddy answers 502), never open.
# What it serves, to whom, with which certificates, and the public names:
# the gateway's shared values (../native.nix), the same on Kubernetes.
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  here = derived.core.gateway.node == hostname;
  inherit (derived) cloudflare;

  # The gateway's shared values (core/gateway/), its native side: what
  # Caddy serves (every routed native app, then the status page; the same
  # list the lab's DNS names), who each route lets in (lan: your LAN, the
  # VPN and this machine; vpn: its vpnGroups' users, or every VPN user),
  # the certificates, the public names.
  gw = nixlab.core.gateway.for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
    inherit (nixlab) net;
  };
  inherit (gw) routes login lanSources;
  letsencrypt = gw.tls.mode == "letsencrypt";
  # vpn apps: reached at this machine's VPN address, where every peer may
  # connect (the firewall rule below), so lan apps refuse other peers than
  # admins there: those reach lan apps only at addresses their group's
  # allowedNetworks include, as before (the LAN address, normally).
  vpnRoutes = lib.filter (r: r.exposure == "vpn") routes;
  vpnIp = derived.vpn.serverIp;
  admins = derived.vpn.addressesOf [ "admin" ];
  # The status page (statusPage.enable): Gatus here, at status.<domain>, a
  # monitor per native app, checked at its node and port; what it monitors
  # and how is the lab's status page, the same on Kubernetes (core/status/).
  status = nixlab.core.status.for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
  };
  # DDNS: the VPN's endpoint (with the VPN on), the public apps' hosts at
  # your public IP (lan ones get no record), your own (core/gateway/).
  ddnsAll = gw.ddns.records;
  # Routes with rules (routeRules: core/gateway/rules.nix): a site of their
  # own, its allow-list then its rules inside one `route` (./rules.nix).
  rulesOf = import ./rules.nix {
    inherit lib;
    inherit (nixlab.core.gateway) rules;
  };
  ruleSite =
    r:
    lib.nameValuePair r.host (
      {
        extraConfig = ''
          ${lib.optionalString (!letsencrypt) "tls internal"}
          ${rulesOf { inherit guard r; }}
        '';
      }
      // lib.optionalAttrs letsencrypt { useACMEHost = r.host; }
    );
  # Who a route lets in (its shared sources: null for anyone); lan routes
  # also refuse the VPN's other peers at this machine's VPN address.
  guard =
    r:
    if r.exposure == "lan" then
      ''
        @outside not remote_ip ${lib.concatStringsSep " " r.sources}
        respond @outside 403
        ${lib.optionalString (vpnRoutes != [ ]) ''
          @vpn_door {
            vars {http.request.local.host} ${vpnIp}
            ${lib.optionalString (admins != [ ]) "not remote_ip ${lib.concatStringsSep " " admins}"}
          }
          respond @vpn_door 403
        ''}
      ''
    else if r.exposure == "vpn" then
      if r.sources == [ ] then
        "respond 403\n"
      else
        ''
          @outside not remote_ip ${lib.concatStringsSep " " r.sources}
          respond @outside 403
        ''
    else
      "";

  # The login (gw.login: null without apps behind it): oauth2-proxy where
  # its route proxies to, on this machine - or, when the selected SSO
  # provider has its own forward-auth endpoint (core/sso/'s contract.nix
  # forwardAuth, e.g. Authelia), that instead (usingProvider), read from
  # the contract alone, never by provider name.
  loginTarget = (lib.findFirst (r: r.host == login.host) null routes).target;
  provider = nixlab.core.sso.providers.${derived.ssoProvider};
  providerForwardAuth =
    if derived.features.sso then provider.forwardAuth derived nixlab.net else null;
  usingProvider = providerForwardAuth != null;
  # Without a forward-auth endpoint of its own (usingProvider above:
  # false), the generic oauth2-proxy below may still be a client of the
  # selected provider itself (sso.clients, auth.oidcIssuer pointed at it:
  # Kanidm's own case, its per-client issuer), not only a public identity
  # provider of your own - core/sso/'s contract.nix nativeProvisioningUnit,
  # null unless a provider's own OIDC discovery can race its provisioning.
  nativeProvisioningUnit =
    if derived.features.sso then provider.nativeProvisioningUnit derived else null;
  # Caddy's forward_auth wants an upstream (host:port) and the path
  # separately: split the contract's own URL once.
  forwardAuthOf =
    url:
    let
      noScheme = lib.removePrefix "http://" (lib.removePrefix "https://" url);
      parts = lib.splitString "/" noScheme;
    in
    {
      upstream = lib.head parts;
      uri = "/" + lib.concatStringsSep "/" (lib.tail parts);
    };
  forwardAuth = if usingProvider then forwardAuthOf providerForwardAuth else null;
  # A standalone provider's own portal (auth.<domain>, the same host
  # Dex's would be, derived.sso.host): its own site too, not wrapped in
  # forward_auth (that would ask it to log in to itself) - reachable by
  # whoever can reach the apps it protects (login.exposure's own rule,
  # read from the contract alone), or "lan" with none yet. Caddy's own
  # CA: simpler than adding this host to the lab's ACME list for a
  # one-line gain (Let's Encrypt), and every device already trusts it to
  # reach any other native app.
  ssoExposure = if login != null then login.exposure else "lan";
  ssoSources =
    nixlab.core.gateway.sourcesOf
      {
        inherit derived;
        lan = lanSources;
      }
      {
        exposure = ssoExposure;
        vpnGroups = null;
      };
  # A protected site asks it first, inside `route` so its allow-list (guard)
  # still comes first: Caddy would otherwise order forward_auth before
  # respond. Logged in: on to the app, with who it is; not: its answer (to
  # the provider's login, or refused).
  # One login serves every app's host, so without X-Auth-Request-Redirect
  # (oauth2-proxy's GetRedirect only sees the path it's sent, never a
  # host) it would send a logged-in visitor back to login.<domain> instead
  # of the app they started at.
  site =
    r: body:
    if r.auth then
      ''
        route {
          ${guard r}
          forward_auth ${if usingProvider then forwardAuth.upstream else loginTarget} {
            uri ${if usingProvider then forwardAuth.uri else "/"}
            header_up X-Auth-Request-Redirect {scheme}://{host}{uri}
            copy_headers ${
              if usingProvider then
                "Remote-User Remote-Name Remote-Email Remote-Groups"
              else
                "X-Auth-Request-User X-Auth-Request-Email"
            }
          }
          ${body}
        }
      ''
    else
      ''
        ${guard r}
        ${body}
      '';
  inherit (userVars) auth;
  # provider = "oidc" with an https issuer: your own identity provider,
  # which may be one of nixlab's own standalone ones (core/sso/'s
  # Kanidm, reached at its own https site above, Caddy's internal CA
  # without Let's Encrypt) rather than a public one with its own
  # publicly-trusted certificate - never a plain http one (the VM
  # tests' own stand-in, Dex, has none to trust). Trusting that CA too
  # (never instead of the system's own) covers it, generically - the
  # same k8s/apps/auth.nix adds for the same reason.
  internalCa = !letsencrypt && auth.provider == "oidc" && lib.hasPrefix "https://" auth.oidcIssuer;
  caddyRootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  # Caddy's own directory for it (above) is locked down (its own PKI,
  # private key alongside): oauth2-proxy can't read it there, whatever
  # group it's given, so a copy of the certificate alone, world-
  # readable, in a directory of this service's own - refreshed every
  # boot, once Caddy has made its own (its first start, not before).
  oauth2ProxyCaFile = "/run/oauth2-proxy-ca/ca.crt";
  oauth2ProxyKey =
    key:
    lib.mkIf (login != null && !usingProvider && secretsDir != null) {
      sopsFile = secretsDir + "/auth/oauth2-proxy.yaml";
      format = "yaml";
      key = "stringData/${key}";
    };
in
{
  config = lib.mkIf here {
    assertions = [
      {
        # rathole hands everything from the tunnel to Caddy from this
        # machine's own address: Caddy can't tell the internet from your LAN.
        assertion = !userVars.tunnel.enable || !(lib.any (r: r.exposure == "lan") routes);
        message = "nixlab: exposure = \"lan\" (${
          lib.concatMapStringsSep ", " (r: r.host) (lib.filter (r: r.exposure == "lan") routes)
        }) can't be enforced with the tunnel (tunnel.enable): everything that comes through it reaches the gateway from this machine's own address, so the internet looks like your LAN. Set those to \"public\" or \"none\" (statusPage.exposure for the status page), or turn the tunnel off.";
      }
    ]
    # The login's settings, as on Kubernetes (k8s/apps/auth.nix). Not with
    # a provider's own forward-auth (usingProvider): its own users, not
    # auth.allowedEmails or auth.provider.
    ++ lib.optionals (login != null && !usingProvider) [
      {
        assertion = auth.allowedEmails != [ ];
        message = "nixlab: apps use auth = true (${lib.concatStringsSep ", " login.protects}), but auth.allowedEmails is empty: list who may log in.";
      }
      {
        assertion = auth.provider != "oidc" || auth.oidcIssuer != "";
        message = "nixlab: auth.provider = \"oidc\" needs auth.oidcIssuer (your provider's issuer URL, e.g. https://accounts.example.com).";
      }
    ];
    services.caddy = {
      enable = true;
      virtualHosts =
        lib.listToAttrs (
          map (
            r:
            lib.nameValuePair r.host (
              {
                extraConfig = ''
                  ${lib.optionalString (!letsencrypt) "tls internal"}
                  ${lib.optionalString (r.responseHeaders != { }) ''
                    header {
                      defer
                      ${lib.concatStrings (lib.mapAttrsToList (n: v: "${n} ${builtins.toJSON v}\n") r.responseHeaders)}
                    }
                  ''}
                  ${site r "reverse_proxy ${r.target}\n"}
                '';
              }
              // lib.optionalAttrs letsencrypt { useACMEHost = r.host; }
            )
          ) (lib.filter (r: r.rules == null) routes)
          ++ map ruleSite (lib.filter (r: r.rules != null) routes)
        )
        // lib.optionalAttrs usingProvider {
          ${derived.sso.host} = {
            extraConfig = ''
              tls internal
              ${guard {
                exposure = ssoExposure;
                sources = ssoSources;
              }}
              reverse_proxy ${forwardAuth.upstream}
            '';
          };
        };
    };

    # The login: oauth2-proxy as Kubernetes runs it (k8s/apps/auth.nix):
    # answers 202 to Caddy for a session of an allowed email, sends anyone
    # else to the provider, refuses the other emails it vouches for (only
    # the list: no email domain, which "*" would open to every account).
    # One for every protected app: the session cookie is for .<domain>, set
    # by the login at login.<domain>, sent back by every app's host.
    services.oauth2-proxy = lib.mkIf (login != null && !usingProvider) {
      enable = true;
      inherit (auth) provider;
      oidcIssuerUrl = if auth.provider == "oidc" then auth.oidcIssuer else null;
      keyFile = config.sops.templates."nixlab-oauth2-proxy.env".path;
      httpAddress = "http://${loginTarget}";
      redirectURL = "https://${login.host}/oauth2/callback";
      cookie = {
        domain = ".${userVars.domain}";
        secure = true;
      };
      email.addresses = lib.concatMapStrings (e: "${e}\n") auth.allowedEmails;
      upstream = [ "static://202" ];
      reverseProxy = true;
      setXauthrequest = true;
      passBasicAuth = false;
      # Without this, oauth2-proxy asks for approval_prompt=force, so an
      # OIDC provider that already skips its own approval screen (Dex's
      # skipApprovalScreen) shows "Grant access" at every login anyway
      # (modules/k8s/platform/core/web-uis.nix has the same fix).
      approvalPrompt = "auto";
      extraConfig = {
        whitelist-domain = ".${userVars.domain}";
        skip-provider-button = true;
      }
      // lib.optionalAttrs (auth.provider == "oidc") {
        # Kanidm (and any provider of your own) requires PKCE for every
        # client (docs/sso.md): harmless, and still correct, with a
        # provider that doesn't.
        code-challenge-method = "S256";
      }
      // lib.optionalAttrs internalCa {
        provider-ca-file = oauth2ProxyCaFile;
        use-system-trust-store = true;
      };
    };
    # (An OIDC provider it can't reach yet at boot: tried again, not given
    # up on after systemd's five quick restarts.)
    systemd.services.oauth2-proxy.serviceConfig.RestartSec = lib.mkIf (
      login != null && !usingProvider
    ) "5s";
    # A provider whose own OIDC discovery depends on this client already
    # existing there (nativeProvisioningUnit, above: Kanidm's per-client
    # issuer) must have provisioned it before oauth2-proxy's first
    # discovery call, not just eventually (RestartSec's five quick
    # restarts, above, are gone in under a minute: discovery that fails
    # once is fatal to oauth2-proxy itself, not retried internally) - this
    # waits instead of racing it.
    systemd.services.oauth2-proxy.after = lib.mkIf (
      login != null && !usingProvider && nativeProvisioningUnit != null
    ) [ nativeProvisioningUnit ];
    systemd.services.oauth2-proxy.wants = lib.mkIf (
      login != null && !usingProvider && nativeProvisioningUnit != null
    ) [ nativeProvisioningUnit ];
    # internalCa's own copy of Caddy's certificate (above): its own
    # directory (/var/lib/caddy's is locked down, its own PKI's private
    # key alongside) is never reachable otherwise, whichever group
    # oauth2-proxy is given - a copy, world-readable, is simpler than
    # loosening that. Caddy makes its own CA on its own first start
    # (services.caddy, above): after it, not before, and oauth2-proxy
    # waits on this rather than racing it (RestartSec, above, covers the
    # issuer itself being slow, not this).
    systemd.services.oauth2-proxy-ca = lib.mkIf (login != null && !usingProvider && internalCa) {
      description = "A world-readable copy of Caddy's own internal CA, for oauth2-proxy";
      after = [ "caddy.service" ];
      requires = [ "caddy.service" ];
      before = [ "oauth2-proxy.service" ];
      requiredBy = [ "oauth2-proxy.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "oauth2-proxy-ca";
      };
      script = ''
        set -eu
        for _ in $(seq 1 120); do [ -s ${caddyRootCa} ] && break; sleep 1; done
        install -D -m 0644 ${caddyRootCa} ${oauth2ProxyCaFile}
      '';
    };
    # Its Secret, the file the cluster would get (`nixlab secrets`).
    sops.secrets.nixlab-oauth2-proxy-client-id = oauth2ProxyKey "client-id";
    sops.secrets.nixlab-oauth2-proxy-client-secret = oauth2ProxyKey "client-secret";
    sops.secrets.nixlab-oauth2-proxy-cookie-secret = oauth2ProxyKey "cookie-secret";
    sops.templates."nixlab-oauth2-proxy.env" = lib.mkIf (login != null && !usingProvider) {
      content = ''
        OAUTH2_PROXY_CLIENT_ID=${config.sops.placeholder.nixlab-oauth2-proxy-client-id}
        OAUTH2_PROXY_CLIENT_SECRET=${config.sops.placeholder.nixlab-oauth2-proxy-client-secret}
        OAUTH2_PROXY_COOKIE_SECRET=${config.sops.placeholder.nixlab-oauth2-proxy-cookie-secret}
      '';
      restartUnits = [ "oauth2-proxy.service" ];
    };

    services.gatus = lib.mkIf status.enable {
      enable = true;
      settings = status.gatus;
    };

    security.acme = lib.mkIf letsencrypt {
      acceptTerms = true;
      defaults.email =
        if (userVars.acmeEmail or null) != null then userVars.acmeEmail else "admin@${userVars.domain}";
      certs = lib.listToAttrs (
        map (
          r:
          lib.nameValuePair r.host {
            dnsProvider = "cloudflare";
            environmentFile = config.sops.templates."nixlab-acme-cloudflare.env".path;
            inherit (config.services.caddy) group;
          }
        ) routes
      );
    };
    sops.secrets.nixlab-cloudflare-token = lib.mkIf (cloudflare && secretsDir != null) {
      sopsFile = secretsDir + "/${derived.namespaces.dns}/cloudflare-api-token.yaml";
      format = "yaml";
      key = "stringData/api-token";
    };
    sops.templates."nixlab-acme-cloudflare.env" = lib.mkIf letsencrypt {
      content = "CF_DNS_API_TOKEN=${config.sops.placeholder.nixlab-cloudflare-token}\n";
    };

    # DDNS with Cloudflare: the VPN's endpoint (vpn.<domain>, with the VPN on)
    # and your ddns.records, at your public IP (or their own address, or
    # cloudflare.publicIp): the same script as the cluster's (lib/ddns.nix).
    systemd.services.nixlab-ddns = lib.mkIf (derived.ddns.enable && ddnsAll != [ ]) {
      description = "Keep the public DNS records at the public IP (Cloudflare)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.curl
        pkgs.jq
      ];
      script = nixlab.ddns.script {
        records = ddnsAll;
        inherit (derived.ddns) publicIp;
        inherit (userVars) domain;
        writer = "native";
        tokenFile = "$CREDENTIALS_DIRECTORY/token";
      };
      # The token (root's) handed to the unit's own user.
      serviceConfig = {
        Type = "oneshot";
        # Stopped if still running after 4 minutes, as the cluster's
        # CronJob (core/dns/records/ddns.nix): the timer starts it again.
        TimeoutStartSec = "4min";
        DynamicUser = true;
        LoadCredential = "token:${config.sops.secrets.nixlab-cloudflare-token.path}";
      };
    };
    systemd.timers.nixlab-ddns = lib.mkIf (derived.ddns.enable && ddnsAll != [ ]) {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitActiveSec = "${toString (nixlab.ddns.minutes derived.ddns.publicIp)}min";
      };
    };

    networking.firewall.allowedTCPPorts = [
      80
      443
    ];
    # vpn apps: every VPN peer reaches them at this machine's VPN address
    # (Caddy decides who gets in).
    # lib.mkOrder (config.nixlab.order.native + 3): explicit merge order
    # (lib/helpers/order.nix, given as a config option: lib/build/mk-nixlab.nix)
    # for extraInputRules, written from several files; this one runs after
    # native/vpn's.
    networking.firewall.extraInputRules = lib.mkIf (vpnRoutes != [ ]) (
      lib.mkOrder (config.nixlab.order.native + 3) ''
        iifname "wg0" ip daddr ${vpnIp} tcp dport { 80, 443 } accept
      ''
    );
    # Caddy's state (its internal CA, certificates) and ACME's, across reboots.
    nixlab.persist.directories = lib.genAttrs (
      [ "/var/lib/caddy" ] ++ lib.optional letsencrypt "/var/lib/acme"
    ) (_: { });
  };
}
