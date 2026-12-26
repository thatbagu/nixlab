# The gateway behind one interface (modules/core/gateway): the routes, who
# each lets in, the certificates, the redirect and the public names are
# computed once, and each runtime provides the interface. Parity: a lab
# rendered on Kubernetes and the same lab natively serve the same hosts at
# the same exposure levels to the same sources, with the same public
# records (DDNS) and the same TLS mode; and each side's rendered config
# (HTTPRoutes and their middlewares, or Caddy's sites) holds exactly the
# routes the shared list says. The login (auth = true) too: both sides
# guard exactly the same hosts with the same login, letting in the same
# emails.
{
  catalogKube,
  coreInputs,
  coreParity,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  nativeApp,
  object,
  pkgs,
  refused,
  twins,
  variants,
}:

let
  coreGateway = import ../../modules/core/gateway { inherit lib; };
  # net (nixlab.net, at its real call sites): tests/ aren't scanned by
  # no-cross-imports, so this is the direct import.
  net = import ../../lib/network/net.nix { inherit lib; };
  gwOf = lab: coreGateway.for (coreInputs lab // { inherit net; });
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
  # An HTTPRoute behind the login (an app's auth = true).
  behindLogin =
    o:
    lib.any (
      r: lib.any (f: (f.extensionRef.name or null) == "nixlab-auth") (r.filters or [ ])
    ) o.spec.rules;
  kubeLoginEnv =
    lab: name:
    (lib.findFirst (e: e.name == name) { }
      (lib.head (object lab "oauth2-proxy" "Deployment" "oauth2-proxy").spec.template.spec.containers).env
    ).value or null;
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
  # status page, and a lan one behind the login (auth = true); Cloudflare
  # on (Let's Encrypt, DDNS). Natively and with kubernetes.enable flipped
  # (Kubernetes' gateway routes native apps too).
  native = name: extra: { nixlab, ... }: nativeApp nixlab name 8090 extra;
  gwLab = lib.recursiveUpdate variants.no-kubernetes-multi {
    overrides = {
      dns.enable = true;
      edge.domains = [ "example.org" ];
      auth = {
        provider = "oidc";
        oidcIssuer = "https://accounts.example.com";
        allowedEmails = [
          "alice@example.com"
          "bob@example.com"
        ];
      };
    };
    extraAppModules = variants.no-kubernetes-multi.extraAppModules ++ [
      # Route rules: a redirect, a path behind a header to two backends with
      # header changes and a rewrite, an exact path rewritten, the rest to
      # the app; its second backend (in the same namespace, as Gateway API
      # needs without a ReferenceGrant) has no route of its own.
      (native "routed" {
        port = 8096;
        inherit routeRules;
      })
      (native "other" {
        port = 8097;
        exposure = "none";
        namespace = "routed";
      })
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
      (native "guarded" {
        port = 8094;
        auth = true;
      })
    ];
  };
  routeRules = [
    {
      matches = [
        {
          path = {
            type = "PathPrefix";
            value = "/old";
          };
        }
      ];
      filters = [
        {
          type = "RequestRedirect";
          requestRedirect = {
            path = {
              type = "ReplacePrefixMatch";
              replacePrefixMatch = "/new";
            };
            statusCode = 301;
          };
        }
      ];
    }
    {
      matches = [
        {
          path = {
            type = "PathPrefix";
            value = "/api/";
          };
          headers = [
            {
              name = "X-Version";
              value = "2";
            }
          ];
        }
      ];
      filters = [
        {
          type = "RequestHeaderModifier";
          requestHeaderModifier = {
            set = [
              {
                name = "X-From";
                value = "nixlab";
              }
            ];
            remove = [ "X-Drop" ];
          };
        }
        {
          type = "ResponseHeaderModifier";
          responseHeaderModifier.add = [
            {
              name = "X-Rule";
              value = "api";
            }
          ];
        }
        {
          type = "URLRewrite";
          urlRewrite.path = {
            type = "ReplacePrefixMatch";
            replacePrefixMatch = "/";
          };
        }
      ];
      backendRefs = [
        {
          name = "routed";
          port = 80;
          weight = 3;
        }
        {
          name = "other";
          port = 80;
          weight = 1;
        }
      ];
    }
    {
      matches = [
        {
          path = {
            type = "Exact";
            value = "/exact";
          };
          method = "GET";
        }
      ];
      filters = [
        {
          type = "URLRewrite";
          urlRewrite = {
            hostname = "inner.example";
            path = {
              type = "ReplaceFullPath";
              replaceFullPath = "/full";
            };
          };
        }
      ];
    }
    { }
  ];
  routedHost = "routed.yourdomain.example.com";
  # The rules as both runtimes have them, without where each proxies to.
  logical = map (r: r // { backends = map (b: removeAttrs b [ "target" ]) r.backends; });
  # Natively each of these is refused (Caddy can't serve it exactly):
  # Kubernetes' gateway takes them.
  refusedRules = {
    "a regular expression path" = [
      {
        matches = [
          {
            path = {
              type = "RegularExpression";
              value = "/a.*";
            };
          }
        ];
      }
    ];
    "a regular expression header" = [
      {
        matches = [
          {
            headers = [
              {
                type = "RegularExpression";
                name = "X-A";
                value = "b.*";
              }
            ];
          }
        ];
      }
    ];
    "a header value Caddy reads as a wildcard" = [
      {
        matches = [
          {
            headers = [
              {
                name = "X-A";
                value = "b*";
              }
            ];
          }
        ];
      }
    ];
    "a placeholder in a header value" = [
      {
        filters = [
          {
            type = "RequestHeaderModifier";
            requestHeaderModifier.set = [
              {
                name = "X-A";
                value = "{host}";
              }
            ];
          }
        ];
      }
    ];
    "mirroring" = [
      {
        filters = [
          {
            type = "RequestMirror";
            requestMirror.backendRef = {
              name = "other";
              port = 80;
            };
          }
        ];
      }
    ];
    "a Traefik middleware" = [
      {
        filters = [
          {
            type = "ExtensionRef";
            extensionRef = {
              group = "traefik.io";
              kind = "Middleware";
              name = "mine";
            };
          }
        ];
      }
    ];
    "timeouts" = [ { timeouts.request = "10s"; } ];
    "a backend's own filters" = [
      {
        backendRefs = [
          {
            name = "other";
            port = 80;
            filters = [ ];
          }
        ];
      }
    ];
    "a backend that isn't a native app" = [
      {
        backendRefs = [
          {
            name = "grafana";
            port = 80;
          }
        ];
      }
    ];
    "a backend at another port" = [
      {
        backendRefs = [
          {
            name = "other";
            port = 8097;
          }
        ];
      }
    ];
    "ReplacePrefixMatch on an Exact path" = [
      {
        matches = [
          {
            path = {
              type = "Exact";
              value = "/a";
            };
          }
        ];
        filters = [
          {
            type = "URLRewrite";
            urlRewrite.path = {
              type = "ReplacePrefixMatch";
              replacePrefixMatch = "/b";
            };
          }
        ];
      }
    ];
  };
  nativeErrorsOf =
    rules:
    coreGateway.rules.nativeErrors {
      name = "routed";
      namespace = "routed";
      routeRules = rules;
      apps = gw.native.nixidyEnv.config.nixlab.nativeApps;
    };
  withRules =
    rules:
    lib.recursiveUpdate variants.no-kubernetes-multi {
      extraAppModules = variants.no-kubernetes-multi.extraAppModules ++ [
        (native "routed" {
          port = 8096;
          routeRules = rules;
        })
        (native "other" {
          port = 8097;
          exposure = "none";
          namespace = "routed";
        })
      ];
    };
  gw = twins gwLab;
  # ...and the catalog's apps on one machine (Vaultwarden VPN-only), without
  # Cloudflare: the internal CA on both sides.
  pairs = {
    exposures = gw // {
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
          rules = if r.rules == null then null else logical r.rules;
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
      (is (lib.all (
        o:
        let
          r = routeOf g (lib.head o.spec.hostnames);
        in
        r.platform || behindLogin o == lib.elem r.host (g.login.protects or [ ])
      ) routes) "${name}: exactly the login's hosts go through its middleware (nixlab-auth)")
    ]
    ++ lib.optionals (g.login != null) [
      (is
        (
          lib.all (
            o:
            !(behindLogin o)
            || lib.any (
              m:
              m.metadata.name == "nixlab-auth"
              && m.metadata.namespace == o.metadata.namespace
              &&
                m.spec.forwardAuth.address == net.serviceUrl {
                  name = "oauth2-proxy";
                  namespace = "auth";
                  path = "/";
                }
            ) (middlewares lab)
          ) routes
          &&
            (object lab "oauth2-proxy" "ConfigMap" "oauth2-proxy-emails").data.emails
            == lib.concatMapStrings (e: "${e}\n") g.login.emails
          && kubeLoginEnv lab "OAUTH2_PROXY_PROVIDER" == g.login.provider
        )
        "${name}: the middleware asks the login, which lets in exactly the login's emails, from its provider"
      )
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
        (
          if r.rules == null then
            lib.hasInfix "reverse_proxy ${r.target}\n" c
          else
            lib.all (rule: lib.all (b: lib.hasInfix b.target c) rule.backends) r.rules
        )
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
      (is (lib.all
        (
          r:
          let
            c = v.${r.host}.extraConfig;
            forward = "forward_auth ${(routeOf g g.login.host).target} {";
          in
          if lib.elem r.host (g.login.protects or [ ]) then
            lib.hasInfix forward c
            # (Its allow-list first: outsiders get 403, not a login page.)
            && (r.sources == null || lib.hasInfix "respond @outside 403" (lib.head (lib.splitString forward c)))
          else
            !(lib.hasInfix "forward_auth" c)
        )
        g.routes
      ) "${name}: natively exactly the login's hosts ask it first (forward_auth), after their allow-list")
    ]
    ++ lib.optionals (g.login != null) [
      (is (
        let
          o = (master lab).services.oauth2-proxy;
        in
        o.enable
        && o.email.addresses == lib.concatMapStrings (e: "${e}\n") g.login.emails
        && o.email.domains == [ ]
        && o.provider == g.login.provider
        && o.redirectURL == "https://${g.login.host}/oauth2/callback"
        && o.httpAddress == "http://${(routeOf g g.login.host).target}"
      ) "${name}: natively the login lets in exactly the login's emails, from its provider")
    ]
    ++ [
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
        "${name}: the same hosts, at the same exposure levels, to the same sources, with the same headers and rules"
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
      (is (
        n.login == k.login
      ) "${name}: the same login: host, level, the hosts it guards, provider, emails")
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
  gwPair = gwOf gw.native;
  noTls = mkTestLab { overrides.certManager.enable = false; };

  # The gateway's lower-level modules reach the lab only through the
  # top-level evaluation (step F, after DNS's pilot): its settings
  # (options.nix), the native Caddy gateway (caddy/) and the Kubernetes
  # dispatcher (dispatcher.nix) are nixlab.modules.{vars,nixos,nixidy}.gateway
  # there, and none of the files that used to import them
  # (modules/nixos/base/node.nix, modules/k8s/nixidy.nix through its
  # platform/core/ scan, modules/vars/options.nix) does any more - so
  # removing them from the top-level evaluation would remove them
  # everywhere, not leave a second way in.
  top = (import ../../modules/core { inherit lib; }).top.config.nixlab;
  underGateway =
    p: builtins.isPath p && lib.hasPrefix (toString ../../modules/core/gateway) (toString p);
  nodeImports =
    (import ../../modules/nixos/base/node.nix {
      inherit lib;
      hostname = null;
      userVars = null;
      nodeVars = null;
    }).imports;
  nixidyImports =
    (import ../../modules/k8s/nixidy.nix {
      inherit lib;
      vars = null;
      config = { };
      appsDir = null;
      nixlab = {
        modulesIn = import ../../lib/helpers/modules-in.nix { inherit lib; };
        core = import ../../modules/core { inherit lib; };
        unfinished = [ ];
        catalogApps.modules = [ ];
      };
    }).imports;
  topLevelChecks = [
    (is
      (
        coreGateway.topLevelModules == [
          ../../modules/core/gateway/options.nix
          ../../modules/core/gateway/caddy
          ../../modules/core/gateway/dispatcher.nix
        ]
      )
      "modules/core/gateway/default.nix's topLevelModules is exactly options.nix, caddy/, dispatcher.nix"
    )
  ]
  ++
    map
      (
        class:
        is (
          top.modules.${class} ? gateway
        ) "the top-level evaluation has the gateway's ${class} modules (nixlab.modules.${class}.gateway)"
      )
      [
        "vars"
        "nixos"
        "nixidy"
      ]
  ++ [
    (is (!lib.any underGateway nodeImports)
      "modules/nixos/base/node.nix imports nothing from modules/core/gateway/ (the gateway's NixOS modules come only through the top-level evaluation)"
    )
    (is (!lib.any underGateway nixidyImports)
      "modules/k8s/nixidy.nix imports nothing from modules/core/gateway/ (the gateway's nixidy modules come only through the top-level evaluation)"
    )
    (is
      (
        !lib.hasInfix "core/gateway" (builtins.readFile ../../modules/nixos/base/node.nix)
        && !lib.hasInfix "core/gateway" (builtins.readFile ../../modules/k8s/nixidy.nix)
        && !lib.hasInfix "../core/gateway/options.nix" (builtins.readFile ../../modules/vars/options.nix)
        && !builtins.pathExists ../../modules/k8s/platform/core/gateway.nix
      )
      "node.nix, nixidy.nix and modules/vars/options.nix don't name the gateway's files, and platform/core/ has no gateway module"
    )
  ];
in
{
  core-gateway = expect "core-gateway" (
    coreParity {
      core = coreGateway;
      what = "gateway";
      dir = "gateway";
      of = gwOf;
      kube = labs.default;
      native = labs.catalog;
    }
    ++ [

      # Core provider tiers (docs/catalog-entries.md, "Core provider
      # tiers"): the gateway has a native and a Kubernetes side, so its
      # core is one per runtime (unlike every other layer's single core).
      (is
        (lib.all (
          p:
          lib.elem p.tier [
            "core"
            "standard"
          ]
        ) (lib.attrValues coreGateway.providers))
        "every gateway.implementation provider's tier is \"core\" or \"standard\" (core/gateway/providers/<p>/meta.nix)"
      )
      (is (
        lib.count (p: p.tier == "core") (lib.attrValues coreGateway.providers) == 1
      ) "exactly one Kubernetes gateway provider is core")
      (is (
        coreGateway.providers.traefik.tier == "core"
      ) "Traefik is the gateway's core provider on Kubernetes (gateway.implementation's default)")
      (is (coreGateway.nativeMeta.tier == "core")
        "Caddy is the gateway's core on its own runtime (native: the only implementation, never selectable)"
      )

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
          (routeOf (gwOf gw.kube) "blog.example.org").responseHeaders == {
            "Cache-Control" = "no-store";
          }
      ) "response headers: the app's, on both sides")
      (is
        (
          (routeOf (gwOf labs.auth) (host "private")).auth
          && !(routeOf (gwOf labs.auth) (host "public")).auth
          && (routeOf gwPair (host "guarded")).auth
          && !(routeOf gwPair (host "whoami")).auth
          &&
            gwPair.login == {
              host = host "login";
              exposure = "lan";
              protects = [ (host "guarded") ];
              provider = "oidc";
              oidcIssuer = "https://accounts.example.com";
              emails = [
                "alice@example.com"
                "bob@example.com"
              ];
            }
          && (routeOf gwPair (host "login")).target == "127.0.0.1:4180"
          && (gwOf gw.native).login != null
          && (gwOf labs.catalog).login == null
        )
        "a route behind the login says so (both sides); the login is a route of its own, with who gets in"
      )
      (is
        (
          (routeOf exposure (host "vault")).target == net.serviceUrl {
            name = "vault";
            namespace = "vault";
            port = 80;
          }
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
        exposure.vpnHosts == [
          (host "fam")
          # Longhorn's UI, without single sign-on (web-uis.nix).
          (host "longhorn")
          (host "natvpn")
          (host "vault")
        ]
      ) "the VPN-only hosts the platform keeps out of the gateway (ExternalDNS, the edge proxy)")

      # Route rules (core/gateway/rules.nix), the same on both sides.
      (is
        (
          let
            n = routeOf gwPair routedHost;
            k = routeOf (gwOf gw.kube) routedHost;
          in
          n.rules != null
          && logical n.rules == logical k.rules
          &&
            map (r: map (b: b.target) r.backends) n.rules == [
              [ "127.0.0.1:8096" ]
              [
                "127.0.0.1:8096"
                "127.0.0.1:8097"
              ]
              [ "127.0.0.1:8096" ]
              [ "127.0.0.1:8096" ]
            ]
          &&
            map (b: b.target) (lib.elemAt k.rules 1).backends == [
              (net.serviceUrl {
                name = "routed";
                namespace = "routed";
                port = 80;
              })
              (net.serviceUrl {
                name = "other";
                namespace = "routed";
                port = 80;
              })
            ]
          && lib.all (r: r.rules == null) (
            lib.filter (r: r.host != routedHost) (gwPair.routes ++ (gwOf gw.kube).routes)
          )
        )
        "route rules: the same on both sides, to the same apps (natively at their node and port, on Kubernetes their Services); none for plain routes"
      )
      (is
        (
          map (e: [
            e.rule
            e.match.path.value
          ]) (coreGateway.rules.order (routeOf gwPair routedHost).rules) == [
            [
              2
              "/exact"
            ]
            [
              1
              "/api"
            ]
            [
              0
              "/old"
            ]
            [
              3
              ""
            ]
          ]
        )
        "route rules in Gateway API's precedence: an Exact path, then the longest prefix, then the most headers, then as written"
      )
      (is
        (
          let
            o = object gw.kube "routed" "HTTPRoute" "routed";
          in
          map (r: removeAttrs r [ "filters" ]) o.spec.rules == map (r: removeAttrs r [ "filters" ]) (
            coreGateway.rules.withBackend {
              name = "routed";
              port = 80;
            } routeRules
          )
          && lib.all (r: (lib.head r.filters).type == "ExtensionRef") o.spec.rules
        )
        "on Kubernetes the HTTPRoute holds the rules as written (each to the app unless it names a backend), each behind the allow-list"
      )
      (is (
        let
          c = (vhosts gw.native).${routedHost}.extraConfig;
          at = needle: lib.stringLength (lib.head (lib.splitString needle c));
        in
        at "@outside not remote_ip" < at "@rule0"
        && at "@vpn_door" < at "@rule0"
        && lib.hasInfix "path_regexp ^/exact$" c
        && lib.hasInfix "path_regexp ^/api(/.*)?$" c
        && lib.hasInfix "redir {scheme}://{host}{path}{?query} 301" c
        && lib.hasInfix "lb_policy weighted_round_robin 3 1" c
        && lib.hasInfix "header_up Host inner.example" c
        && lib.hasInfix "respond 404" c
      ) "natively Caddy serves the rules after the site's allow-list, inside one route")
    ]
    ++ lib.mapAttrsToList (
      what: rules:
      is (
        refused (withRules rules) && nativeErrorsOf rules != [ ]
      ) "natively route rules with ${what} are refused (Caddy can't serve them exactly)"
    ) refusedRules
    ++ [
      (is (nativeErrorsOf routeRules == [ ]) "the rules Caddy serves exactly aren't refused")
      (is (
        nativeErrorsOf refusedRules."a regular expression path" == [
          "nixlab.app routed: routeRules[0]: path type RegularExpression: only Exact and PathPrefix (Caddy's matchers aren't Gateway API's regular expressions) (served natively by Caddy: kubernetes.enable = false). Change the rule, or run the app on Kubernetes"
        ]
      ) "the error names the app, the rule and what Caddy can't do")
    ]
    ++ [
      (is (
        !(refused (
          lib.recursiveUpdate (withRules refusedRules."a regular expression path") {
            overrides.kubernetes.enable = true;
          }
        ))
      ) "Kubernetes' gateway takes them")
    ]
    ++ kubeRendered "exposure" labs.exposure
    ++ lib.concatLists (lib.mapAttrsToList parity pairs)
    ++ topLevelChecks
  );

  # The rules, served: Caddy with the routed app's site as nixlab renders
  # it (over plain HTTP, the apps answering with what reached them), asked
  # what Gateway API says each request gets.
  core-gateway-caddy =
    let
      site = lib.replaceStrings [ "tls internal" ] [ "" ] (vhosts gw.native).${routedHost}.extraConfig;
      caddyfile = pkgs.writeText "Caddyfile" ''
        {
          admin off
          auto_https off
        }
        http://${routedHost}:18080 {
        ${site}
        }
        http://:8096 {
          respond "routed {method} {uri} host={host} from={header.X-From} drop={header.X-Drop}"
        }
        http://:8097 {
          respond "other {method} {uri}"
        }
      '';
    in
    pkgs.runCommand "core-gateway-caddy"
      {
        nativeBuildInputs = [
          pkgs.caddy
          pkgs.curl
        ];
      }
      ''
        export HOME=$TMPDIR
        caddy run --config ${caddyfile} --adapter caddyfile &
        caddy=$!
        trap 'kill $caddy' EXIT
        for _ in $(seq 100); do
          curl -s -o /dev/null http://127.0.0.1:8096/ && curl -s -o /dev/null http://127.0.0.1:18080/ && break
          sleep 0.1
        done
        get() { curl -sS -i -H 'Host: ${routedHost}' "$@"; }
        expect() {
          what=$1; pattern=$2; shift 2
          got=$(get "$@")
          echo "$got" | tr -d '\r' | grep -qE "$pattern" || { echo "FAIL: $what"; echo "$got"; exit 1; }
        }
        # (The request's scheme, as Gateway API says without one: here plain
        # HTTP.)
        expect "a prefix redirect keeps the rest and the query" '^Location: http://${routedHost}/new/x\?q=1$' 'http://127.0.0.1:18080/old/x?q=1'
        expect "...with its status" '^HTTP/1.1 301' 'http://127.0.0.1:18080/old'
        expect "the prefix itself" '^Location: http://${routedHost}/new$' 'http://127.0.0.1:18080/old'
        expect "a prefix matches whole segments" '^routed GET /oldx ' 'http://127.0.0.1:18080/oldx'
        expect "without the header: the rest" '^routed GET /api/foo ' 'http://127.0.0.1:18080/api/foo'
        expect "an Exact path, rewritten, to another Host" '^routed GET /full host=inner.example ' 'http://127.0.0.1:18080/exact'
        expect "an Exact path matches only its method" '^routed POST /exact ' -X POST 'http://127.0.0.1:18080/exact'
        expect "paths are case-sensitive" '^routed GET /EXACT ' 'http://127.0.0.1:18080/EXACT'
        expect "an Exact path only" '^routed GET /exact/ ' 'http://127.0.0.1:18080/exact/'
        expect "the header rule: its response header" '^X-Rule: api$' -H 'X-Version: 2' 'http://127.0.0.1:18080/api/foo'
        # Weighted 3 to 1: four requests, three to the app and one to the other.
        : > hits
        for _ in 1 2 3 4; do
          get -H 'X-Version: 2' -H 'X-Drop: z' 'http://127.0.0.1:18080/api/foo?k=v' | tr -d '\r' | tail -1 >> hits
          echo >> hits
        done
        cat hits
        [ "$(grep -c '^routed GET /foo?k=v host=${routedHost} from=nixlab drop=$' hits)" = 3 ] || { echo "FAIL: 3 of 4 to the app, prefix stripped, headers changed"; exit 1; }
        [ "$(grep -c '^other GET /foo?k=v$' hits)" = 1 ] || { echo "FAIL: 1 of 4 to the other backend"; exit 1; }
        touch $out
      '';
}
