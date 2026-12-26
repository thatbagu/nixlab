# The gateway, one interface for both runtimes: the core services' pattern
# (docs/architecture.md, "Core services behind one interface"), the fifth
# and last. Which routes the lab serves, to whom, with which certificates,
# and which names are public is decided here, once, from the evaluated
# settings and the render; each runtime only says how its gateway runs:
#   kubernetes.nix  Traefik or Cilium's gateway (./dispatcher.nix):
#                   HTTPRoutes, a listener and a certificate
#                   per host, the lan allow-list (a middleware, or the lan
#                   Gateway), the edge proxy (edge.nix)
#   native.nix      Caddy on gateway.node (./caddy): a site per route, its
#                   matcher for who it lets in
#
# Every implementation provides (a test checks each does):
#   name        what it's called in messages
#   enable      derived -> whether this runtime's gateway runs
#   routes      { derived, nixidy, userVars, net } -> the routes, one per host:
#               [{ host; app; exposure; vpnGroups; responseHeaders; auth;
#               setting; platform; upstream; target; }] (upstream, logical:
#               { app; port; }, the Service's or the native app's; target:
#               where this runtime proxies to; auth: behind a login
#               (an app's auth = true: the login at login.<domain>, a
#               route itself; on Kubernetes also a web UI behind
#               adminLogin); platform: one of nixlab's own pages,
#               Kubernetes only; setting: where its level is changed, null
#               for a fixed platform page: a web UI has one)
#   lanSources  derived -> { lan; vpn; } -> what "lan" lets in: the shared
#               ranges (sharedRanges) and where this runtime's own callers
#               come from, in the order its config lists them
#   tls         derived -> whether it serves HTTPS
#   edge        derived -> whether the edge proxy (SNI routing, edge.tcp)
#               runs in front of it (Kubernetes only)
#   rules       { derived, nixidy, userVars, net } -> route -> its rules
#               (rules.nix normalize, each backend with `target`: where
#               this runtime proxies it to), or null for one plain rule
#               (rules.nix plain): routeRules, Kubernetes' as the
#               HTTPRoute has them, native apps' served by Caddy
#
# `for` puts the shared values together (the interface's other side: what
# both runtimes' gateway is given):
#   routes       the routes, each with `sources`: who it lets in (lan:
#                lanSources; vpn: its vpnGroups' users, or every VPN user;
#                public: null, anyone) and `rules` (the runtime's rules)
#   hosts        the names the gateway itself serves (lan and public), sorted
#   vpnHosts     the names only the VPN serves (exposure = "vpn"), sorted
#   publicHosts  the names with a public record (exposure = "public"), sorted
#   login        null without apps behind the login, else { host;
#                exposure; protects; provider; oidcIssuer; emails; }: the
#                login (oauth2-proxy) at host, the app routes it guards
#                (protects: hosts, sorted), who logs in where (vars.nix
#                auth: provider, oidcIssuer) and who gets in (emails:
#                auth.allowedEmails, nobody else), the same on both sides
#   lanSources   what "lan" lets in on this runtime
#   tls          { enable; mode; }: mode "letsencrypt" (Let's Encrypt over
#                Cloudflare's DNS: cloudflare.enable), "internal" (the
#                lab's own CA), or null (plain HTTP)
#   redirect     whether plain HTTP redirects to HTTPS (with TLS)
#   ddns         { records; }: what DDNS keeps at your public IP
#                (lib/ddns.nix): the VPN's endpoint, the catalog's
#                proxies', every public host (in the zone it's under), your
#                cloudflare.ddns.records
#   edge         { enable; domains; tcp; }: the edge proxy, the domains whose
#                HTTPS it hands to the gateway (also what makes an app public
#                by default: vars/derived.nix exposure.default) and its raw
#                TCP ports
{ lib }:

rec {
  # Route rules, both runtimes' reading of them (rules.nix).
  rules = import ./rules.nix { inherit lib; };
  implementations = {
    kubernetes = import ./kubernetes.nix { inherit lib; };
    native = import ./native.nix { inherit lib; };
  };
  # The whole gateway aspect as modules of nixlab's top-level evaluation
  # (modules/top-level.nix; docs/architecture-direction.md, step F): its
  # settings (options.nix: nixlab.modules.vars.gateway), the native Caddy
  # gateway (./caddy: nixlab.modules.nixos.gateway; the one native
  # implementation, not selectable, so no provider listing of its own) and
  # the Kubernetes dispatcher (dispatcher.nix: nixlab.modules.nixidy.gateway,
  # which merges providers/'s own functions itself). Nothing else imports
  # these files: node.nix, nixidy.nix and modules/vars/options.nix each
  # import their class's collected modules, whichever features they come
  # from.
  topLevelModules = [
    ./options.nix
    ./caddy
    ./dispatcher.nix
  ];
  # What serves the Gateway API on Kubernetes (gateway.implementation),
  # its catalog-facing data only (title, description, homepage, icon:
  # providers/<name>/meta.nix): the same providers/ folder pattern as
  # core/dns's and core/sso's, so a new one appears on the website and in
  # gateway.implementation's enum (modules/core/gateway/options.nix) by
  # itself. Its functional side (the dispatcher's own
  # providers/<name>/default.nix, merged by lib.mkMerge: dispatcher.nix)
  # is separate, untouched by this list - and, unlike core/dns's
  # providers, never a nixidy module of its own: see the dispatcher's own
  # comment on why.
  providers = lib.genAttrs (lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./providers)
  )) (p: import (./providers + "/${p}/meta.nix") { inherit lib; });
  # Caddy's own tier (native.nix's implementation, never a `providers/`
  # folder: it isn't selectable), read as data instead of hardcoded in the
  # test that checks it (tests/unit/core-gateway.nix).
  nativeMeta = import ./caddy/meta.nix { inherit lib; };
  interface = [
    "name"
    "enable"
    "routes"
    "lanSources"
    "tls"
    "edge"
    "rules"
  ];
  runtimeOf = derived: if derived.kube then "kubernetes" else "native";

  # Prose for docs generated from this interface later
  # (tests/unit/docs-fields.nix checks it has both).
  docs = {
    summary = "Routes, certificates and who reaches each app, decided once; Traefik (or Cilium's gateway) on Kubernetes, Caddy natively.";
    switch = {
      kind = "downtime";
      how = "turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, Caddy's routes give way to the Kubernetes gateway at the next deploy. Traefik or Cilium's gateway, within Kubernetes, is a separate live switch (docs/choices.md, Gateway: Traefik or Cilium's).";
      test = null;
    };
    provider = {
      setting = "gateway.implementation";
      summary = "What serves the Gateway API on Kubernetes: Traefik (the default) or Cilium's own gateway.";
      switch = {
        kind = "live";
        how = "change gateway.implementation and deploy: the Gateway, its listeners and every route move to the new provider; nothing is moved (docs/choices.md, Gateway: Traefik or Cilium's).";
        test = null;
      };
    };
  };

  selected = derived: implementations.${runtimeOf derived};

  # The login in front of apps with auth = true (login.nix).
  loginHost = (import ./login.nix { inherit lib; }).host;
  loginExposure = (import ./login.nix { inherit lib; }).exposure;

  # What "lan" lets in on both sides: your LAN and the VPN's subnet.
  sharedRanges = derived: {
    lan = derived.lan.subnet;
    vpn = derived.vpn.subnet;
  };
  # ...and on `runtime` ("kubernetes" or "native"), with its own callers.
  lanSources = runtime: derived: implementations.${runtime}.lanSources derived (sharedRanges derived);

  # Who a route lets in: null for anyone.
  sourcesOf =
    { derived, lan }:
    r:
    if r.exposure == "lan" then
      lan
    else if r.exposure == "vpn" then
      derived.exposure.vpnSources r.vpnGroups
    else
      null;

  # The names of the routes at `level`, sorted, once each.
  hostsAt =
    levels: routes:
    lib.unique (
      lib.sort lib.lessThan (map (r: r.host) (lib.filter (r: lib.elem r.exposure levels) routes))
    );

  # The public names that aren't routes: the VPN's endpoint (with the VPN
  # on), the catalog's Signal and Telegram proxies (Kubernetes only).
  ownPublicNames =
    derived:
    lib.optional (derived.layers.vpn || derived.nativeVpn) "vpn.${derived.domain}"
    ++ lib.optional derived.features.signalProxy "signal.${derived.domain}"
    ++ lib.optional derived.features.telegramProxy "telegram.${derived.domain}";

  # The shared values, for the settings (derived: the evaluated settings'
  # _nixlab.derived; userVars: the typed settings) and the render (nixidy:
  # its evaluated config).
  for =
    {
      derived,
      nixidy,
      userVars ? null,
      # net (nixlab.net, at its real call sites): this loads before nixlab
      # is built (lib/default.nix core), so it can't reach lib/ itself
      # (tests/unit/repo.nix no-cross-imports). Only kubernetes.nix's
      # `routes` and `rules` read it (a route's Service target), so a
      # caller that never looks at `target` (or runs native only) needs
      # none.
      net ? null,
    }:
    let
      impl = selected derived;
      lan = lanSources (runtimeOf derived) derived;
      routes =
        map
          (
            r:
            r
            // {
              sources = sourcesOf { inherit derived lan; } r;
              rules = impl.rules {
                inherit
                  derived
                  nixidy
                  userVars
                  net
                  ;
              } r;
            }
          )
          (
            impl.routes {
              inherit
                derived
                nixidy
                userVars
                net
                ;
            }
          );
      tls = impl.tls derived;
      publicHosts = hostsAt [ "public" ] routes;
      # The app routes behind the login (not nixlab's own pages, whose
      # login on Kubernetes is adminLogin's).
      protected = lib.filter (r: r.auth && !r.platform) routes;
    in
    {
      inherit (impl) name;
      enable = impl.enable derived;
      inherit routes publicHosts;
      hosts = hostsAt [
        "lan"
        "public"
      ] routes;
      vpnHosts = hostsAt [ "vpn" ] routes;
      lanSources = lan;
      login =
        if protected == [ ] then
          null
        else
          {
            host = loginHost derived;
            exposure = loginExposure (map (r: r.exposure) protected);
            protects = lib.unique (lib.sort lib.lessThan (map (r: r.host) protected));
          }
          // lib.optionalAttrs (userVars != null) {
            inherit (userVars.auth) provider oidcIssuer;
            emails = userVars.auth.allowedEmails;
          };
      tls = {
        enable = tls;
        mode =
          if !tls then
            null
          else if derived.cloudflare then
            "letsencrypt"
          else
            "internal";
      };
      redirect = tls;
      ddns.records = derived.ddns.merge (
        map (name: {
          inherit name;
          proxied = false;
          zone = derived.domain;
        }) (ownPublicNames derived)
        ++ map derived.ddns.recordFor publicHosts
      );
      edge = {
        enable = impl.edge derived;
        inherit (derived.edge) domains tcp;
      };
    };
}
