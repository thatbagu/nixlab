# The gateway behind one interface (modules/core/gateway): the routes, who
# each lets in, the certificates, the redirect and the public names are
# computed once, and each runtime provides the interface. Parity: a lab
# rendered on Kubernetes and the same lab natively serve the same hosts at
# the same exposure levels to the same sources, with the same public
# records (DDNS) and the same TLS mode; and each side's rendered config
# (HTTPRoutes and their middlewares, or Caddy's sites) holds exactly the
# routes the shared list says.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  variants,
}:

let
  coreGateway = import ../../modules/core/gateway { inherit lib; };
  gwOf =
    lab:
    coreGateway.for {
      inherit (lab.vars._nixlab) derived;
      nixidy = lab.nixidyEnv.config;
      userVars = lab.vars;
    };
  derivedOf = lab: lab.vars._nixlab.derived;

  # What each runtime renders.
  objects = lab: lib.concatMap (a: a.objects) (lib.attrValues lab.nixidyEnv.config.applications);
  # exposeRoute's HTTPRoutes (they carry their level).
  httpRoutes =
    lab:
    lib.filter (o: o.kind == "HTTPRoute" && (o.metadata.annotations or { }) ? "nixlab.dev/exposure") (
      objects lab
    );
  middlewares = lab: lib.filter (o: o.kind == "Middleware") (objects lab);
  listeners =
    lab: lib.concatMap (o: o.spec.listeners) (lib.filter (o: o.kind == "Gateway") (objects lab));
  vhosts = lab: (master lab).services.caddy.virtualHosts;
  ddnsScripts = {
    kube =
      lab:
      lib.concatStrings
        (lib.head
          (object lab "cloudflare-ddns" "CronJob" "cloudflare-ddns")
          .spec.jobTemplate.spec.template.spec.containers
        ).args;
    native = lab: (master lab).systemd.services.nixlab-ddns.script;
  };

  # A pair with every exposure level: two machines' native apps (lan, one on
  # each), a public one, one under an edge.domains entry (public by default,
  # with a response header), a VPN-only one for the family group, and the
  # status page; Cloudflare on (Let's Encrypt, DDNS). Natively and with
  # kubernetes.enable flipped (Kubernetes' gateway routes native apps too).
  native =
    name: extra:
    { nixlab, ... }:
    nixlab.app (
      {
        inherit name;
        port = 8090;
        image = "docker.io/traefik/whoami:v1.11.0";
        runtime = "native";
        node = "tmaster";
      }
      // extra
    );
  gwLab = lib.recursiveUpdate variants.no-kubernetes-multi {
    overrides = {
      pihole.enable = true;
      edge.domains = [ "example.org" ];
    };
    extraAppModules = variants.no-kubernetes-multi.extraAppModules ++ [
      (native "open" {
        port = 8091;
        exposure = "public";
      })
      (native "site" {
        port = 8092;
        host = "blog.example.org";
        responseHeaders."Cache-Control" = "no-store";
      })
      (native "vault" {
        port = 8093;
        exposure = "vpn";
        vpnGroups = [ "family" ];
      })
    ];
  };
  gwNative = mkTestLab gwLab;
  gwKube = mkTestLab (lib.recursiveUpdate gwLab { overrides.kubernetes.enable = true; });
  # ...and the catalog's apps on one machine (Vaultwarden VPN-only), without
  # Cloudflare: the internal CA on both sides.
  catalogKube = mkTestLab (
    lib.recursiveUpdate variants.catalog {
      overrides = {
        kubernetes.enable = true;
        apps =
          lib.genAttrs
            [
              "jellyfin"
              "uptime-kuma"
              "vaultwarden"
            ]
            (_: {
              nixosImage = true;
              fresh = true;
            });
      };
    }
  );
  pairs = {
    exposures = {
      native = gwNative;
      kube = gwKube;
      ddns = true;
    };
    catalog = {
      native = labs.catalog;
      kube = catalogKube;
      ddns = false;
    };
  };

  # The routes that are the lab's own (not nixlab's pages, which only
  # Kubernetes has), by host: what both sides must agree on. lan's sources
  # are compared apart (each runtime adds its own callers).
  byHost =
    routes:
    lib.listToAttrs (
      map (
        r:
        lib.nameValuePair r.host {
          inherit (r)
            exposure
            vpnGroups
            responseHeaders
            auth
            ;
          sources = if r.exposure == "lan" then "lan" else r.sources;
        }
      ) (lib.filter (r: !r.platform) routes)
    );
  ownHosts = levels: routes: coreGateway.hostsAt levels (lib.filter (r: !r.platform) routes);
  routeOf = gw: host: lib.findFirst (r: r.host == host) null gw.routes;

  # Each side's rendered config holds exactly the shared routes.
  kubeRendered =
    name: lab:
    let
      g = gwOf lab;
      routes = httpRoutes lab;
      rendered = lib.unique (lib.sort lib.lessThan (lib.concatMap (o: o.spec.hostnames) routes));
      issuer = if g.tls.mode == "letsencrypt" then "letsencrypt-prod" else "homelab-ca";
      gateway = object lab "traefik" "Gateway" "nixlab";
    in
    [
      (is (
        rendered == g.hosts && g.hosts != [ ]
      ) "${name}: Kubernetes renders an HTTPRoute for exactly the gateway's hosts (lan and public)")
      (is (lib.all (
        o:
        let
          r = routeOf g (lib.head o.spec.hostnames);
          backend = lib.head (lib.head o.spec.rules).backendRefs;
        in
        o.metadata.annotations."nixlab.dev/exposure" == r.exposure
        && backend.name == r.upstream.app
        && backend.port == r.upstream.port
      ) routes) "${name}: each HTTPRoute at its route's exposure, to its upstream")
      (is (lib.all (
        r:
        !(lib.any (o: lib.elem r (o.spec.hostnames or [ ])) (
          lib.filter (o: o.kind == "HTTPRoute") (objects lab)
        ))
      ) g.vpnHosts) "${name}: no gateway route for a VPN-only host")
      (is (lib.all (
        o:
        let
          r = routeOf g (lib.head o.spec.hostnames);
        in
        r.exposure != "lan"
        || lib.any (
          m:
          m.metadata.namespace == o.metadata.namespace
          && m.spec.ipAllowList.sourceRange == r.sources
          && (lib.head (lib.head o.spec.rules).filters).extensionRef.name == m.metadata.name
        ) (middlewares lab)
      ) routes) "${name}: each lan route goes through an allow-list of the lan sources first")
      # (Pi-hole's LAN names, pihole.home and .test, stay on plain HTTP.)
      (is (lib.all (
        o:
        lib.all (
          p:
          p.sectionName == "http"
          || lib.any (l: l.name == p.sectionName && lib.elem l.hostname o.spec.hostnames) (listeners lab)
        ) o.spec.parentRefs
      ) routes) "${name}: each route attaches to its host's HTTPS listener (or to plain HTTP)")
      (is (lib.all (h: lib.elem h (map (l: l.hostname or null) (listeners lab))) (
        lib.subtractLists [ "pihole.home" "pihole.test" ] g.hosts
      )) "${name}: every other host has its HTTPS listener")
      (is (
        g.tls.enable && gateway.metadata.annotations."cert-manager.io/cluster-issuer" == issuer
      ) "${name}: cert-manager issues them with the TLS mode's issuer")
      (is (
        g.redirect && object lab "traefik" "HTTPRoute" "https-redirect" != null
      ) "${name}: plain HTTP redirects to HTTPS")
    ];
  nativeRendered =
    name: lab:
    let
      g = gwOf lab;
      v = vhosts lab;
      le = g.tls.mode == "letsencrypt";
    in
    [
      (is (
        lib.attrNames v == lib.sort lib.lessThan (g.hosts ++ g.vpnHosts)
      ) "${name}: natively Caddy has a site for exactly the shared routes (lan, public, vpn)")
      (is (lib.all (
        r:
        let
          c = v.${r.host}.extraConfig;
        in
        lib.hasInfix "reverse_proxy ${r.target}\n" c
        && (
          if r.sources == null then
            !(lib.hasInfix "@outside" c)
          else if r.sources == [ ] then
            lib.hasInfix "respond 403\n" c
          else
            lib.hasInfix "@outside not remote_ip ${lib.concatStringsSep " " r.sources}\n" c
        )
        && lib.all (h: lib.hasInfix "${h} ${builtins.toJSON r.responseHeaders.${h}}" c) (
          lib.attrNames r.responseHeaders
        )
      ) g.routes) "${name}: each site proxies to its target, lets in its sources, sets its headers")
      (is (lib.all (
        r:
        if le then
          v.${r.host}.useACMEHost == r.host && (master lab).security.acme.certs ? ${r.host}
        else
          lib.hasInfix "tls internal" v.${r.host}.extraConfig
      ) g.routes) "${name}: natively each site's certificate as the TLS mode says")
      # Caddy redirects HTTP to HTTPS by itself, unless told not to.
      (is (
        g.redirect && !(lib.hasInfix "auto_https" (master lab).services.caddy.globalConfig)
      ) "${name}: natively plain HTTP redirects to HTTPS (Caddy's own)")
    ];

  parity =
    name:
    {
      native,
      kube,
      ddns,
    }:
    let
      n = gwOf native;
      k = gwOf kube;
      shared = lib.attrValues (coreGateway.sharedRanges (derivedOf native));
    in
    [
      (is (
        n.name == coreGateway.implementations.native.name
        && k.name == coreGateway.implementations.kubernetes.name
      ) "${name}: natively and on Kubernetes, each its own implementation")
      (is (n.enable && k.enable) "${name}: the gateway runs on both sides")
      (is (byHost n.routes == byHost k.routes && byHost n.routes != { })
        "${name}: the same hosts, at the same exposure levels, to the same sources, with the same headers"
      )
      (is (
        ownHosts [ "lan" "public" ] n.routes == ownHosts [ "lan" "public" ] k.routes
        # (nixlab's own vpn pages, Longhorn's UI without single sign-on, are
        # Kubernetes' only.)
        && ownHosts [ "vpn" ] n.routes == ownHosts [ "vpn" ] k.routes
        && n.publicHosts == k.publicHosts
      ) "${name}: the same routed, VPN-only and public hosts")
      (is (
        lib.subtractLists shared n.lanSources == [
          "127.0.0.1/8"
          "::1"
        ]
        && lib.subtractLists shared k.lanSources == [ (derivedOf kube).gateway.podCidr ]
        && lib.all (s: lib.elem s n.lanSources && lib.elem s k.lanSources) shared
      ) "${name}: lan lets in the same LAN and VPN, plus each runtime's own callers")
      (is (n.ddns.records == k.ddns.records) "${name}: the same public records (DDNS)")
      (is (n.tls == k.tls && n.redirect == k.redirect) "${name}: the same TLS mode and redirect")
      (is (n.edge.domains == k.edge.domains) "${name}: the same edge domains")
    ]
    ++ lib.optionals ddns [
      (is (lib.all (
        r:
        lib.hasInfix "\"${r.name}\" ${lib.boolToString r.proxied}" (ddnsScripts.native native)
        && lib.hasInfix "\"${r.name}\" ${lib.boolToString r.proxied}" (ddnsScripts.kube kube)
      ) n.ddns.records) "${name}: the DDNS job keeps every record, natively and on Kubernetes")
    ]
    ++ kubeRendered name kube
    ++ nativeRendered name native;

  exposure = gwOf labs.exposure;
  host = name: "${name}.yourdomain.example.com";
  sourcesOf = gw: name: (routeOf gw (host name)).sources;
  gwPair = gwOf gwNative;
  noTls = mkTestLab { overrides.certManager.enable = false; };
in
{
  core-gateway = expect "core-gateway" (
    [
      (is (lib.all (impl: lib.all (f: impl ? ${f}) coreGateway.interface) (
        lib.attrValues coreGateway.implementations
      )) "every gateway implementation provides the whole interface (core/gateway/default.nix)")
      (is (
        (gwOf labs.default).name == coreGateway.implementations.kubernetes.name
        && (gwOf labs.catalog).name == coreGateway.implementations.native.name
      ) "the runtime picks the implementation: Kubernetes, or natively")

      # The shared values.
      (is
        (
          sourcesOf exposure "private" == [
            "192.168.1.0/24"
            "10.42.0.0/16"
            "10.0.100.0/24"
          ]
          && sourcesOf exposure "open" == null
          && sourcesOf exposure "vault" == [ "10.0.100.0/24" ]
          && sourcesOf exposure "fam" == [ "10.0.100.3" ]
          && routeOf exposure (host "hidden") == null
        )
        "who each route lets in: lan the LAN, the pod network and the VPN; public anyone; vpn its groups' users (every VPN user without); none has no route"
      )
      (is (
        sourcesOf gwPair "whoami" == [
          "192.168.1.0/24"
          "10.0.100.0/24"
          "127.0.0.1/8"
          "::1"
        ]
      ) "natively lan lets in the LAN, the VPN and the gateway's machine")
      (is (
        (routeOf exposure "blog.example.org").exposure == "public"
        && (routeOf gwPair "blog.example.org").exposure == "public"
        && lib.elem "blog.example.org" exposure.publicHosts
        && lib.elem {
          name = "blog.example.org";
          proxied = false;
          ip = null;
          zone = "example.org";
        } gwPair.ddns.records
      ) "a host under edge.domains is public by default, with its record in that zone (both sides)")
      (is (
        map (r: r.name) gwPair.ddns.records == [
          "vpn.yourdomain.example.com"
          "blog.example.org"
          "open.yourdomain.example.com"
        ]
      ) "DDNS: the VPN's endpoint, then the public hosts, sorted")
      (is (
        (routeOf gwPair "blog.example.org").responseHeaders == {
          "Cache-Control" = "no-store";
        }
        &&
          (routeOf (gwOf gwKube) "blog.example.org").responseHeaders == {
            "Cache-Control" = "no-store";
          }
      ) "response headers: the app's, on both sides")
      (is (
        (routeOf (gwOf labs.auth) (host "private")).auth && !(routeOf (gwOf labs.auth) (host "public")).auth
      ) "a route behind the login says so (Kubernetes only)")
      (is
        (
          (routeOf exposure (host "vault")).target == "http://vault.vault.svc.cluster.local:80"
          && (routeOf gwPair (host "vault")).target == "127.0.0.1:8093"
          && (routeOf gwPair (host "echo")).target == "192.168.1.11:8081"
        )
        "where each runtime proxies to: the Service; the app's node and port (localhost on the gateway's own)"
      )
      (is
        (
          (gwOf labs.default).tls.mode == "letsencrypt"
          && (gwOf labs.no-cloudflare).tls.mode == "internal"
          && (gwOf labs.catalog).tls.mode == "internal"
          && (gwOf noTls).tls.mode == null
          && !(gwOf noTls).redirect
          && object noTls "traefik" "HTTPRoute" "https-redirect" == null
        )
        "TLS: Let's Encrypt with Cloudflare, the internal CA without, none without cert-manager (and no redirect)"
      )
      (is (
        (gwOf labs.edge).edge.enable
        && !gwPair.edge.enable
        && lib.all (
          d:
          lib.hasInfix "req.ssl_sni -m end .${d}"
            (object labs.edge "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg"
        ) (gwOf labs.edge).edge.domains
      ) "the edge proxy (Kubernetes only) hands every edge domain's HTTPS to the gateway")

      # Who consumes them.
      (is (
        (object labs.cilium-gateway "cilium-gateway" "CiliumGatewayClassConfig" "nixlab-lan")
        .spec.service.loadBalancerSourceRanges == (gwOf labs.cilium-gateway).lanSources
      ) "Cilium's lan Gateway lets in the lan sources")
      (is (
        labs.exposure.nixidyEnv.config.nixlab.gateway.vpnHosts == exposure.vpnHosts
        &&
          exposure.vpnHosts == [
            (host "fam")
            # Longhorn's UI, without single sign-on (web-uis.nix).
            (host "longhorn")
            (host "natvpn")
            (host "vault")
          ]
      ) "the VPN-only hosts the platform keeps out of the gateway (ExternalDNS, the edge proxy)")
    ]
    ++ kubeRendered "exposure" labs.exposure
    ++ lib.concatLists (lib.mapAttrsToList parity pairs)
  );
}
