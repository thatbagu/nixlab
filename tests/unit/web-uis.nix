# The platform's web UIs on routes (platform/core/web-uis.nix) and the
# internal CA's page (core/tls/ca-page.nix), with who reaches each one
# (vars/derived.nix webUis): Argo CD's on "lan" (its own login); Longhorn's,
# Prometheus' and Alertmanager's (no login of their own) behind nixlab's
# login with single sign-on, otherwise "vpn" for the admin group, and never
# "public" without the login.
{
  expect,
  is,
  baseVars,
  k8sVars,
  labs,
  lib,
  mkTestLab,
  object,
  pkgs,
  refused,
  typeVars,
  variants,
}:

let
  domain = "yourdomain.example.com";
  host = name: "${name}.${domain}";
  # net (nixlab.net, at its real call sites): tests/ aren't scanned by
  # no-cross-imports, so this is the direct import.
  net = import ../../lib/network/net.nix { inherit lib; };
  # The VPN-only hosts, from core/gateway (what ExternalDNS and the edge proxy read).
  vpnHostsOf =
    lab:
    ((import ../../modules/core/gateway { inherit lib; }).for {
      inherit (lab.vars._nixlab) derived;
      nixidy = lab.nixidyEnv.config;
      userVars = lab.vars;
    }).vpnHosts;
  unauthenticated = [
    "longhorn"
    "prometheus"
    "alertmanager"
  ];
  monitoring.monitoring.enable = true;
  ssoOverrides = variants.sso.overrides;
  # Cilium's gateway without its lan Gateway's address (lanGatewayIp), and
  # the internal CA.
  ciliumNoLan = {
    network.stack = "cilium";
    gateway.implementation = "cilium";
    nodes.tmaster.address = "192.168.1.10";
    metallb.enable = false;
    cloudflare.enable = false;
    # (Pi-hole's page is lan, fixed: it would need the lan gateway.)
    dns.enable = false;
  };
  uisOf = overrides: (k8sVars overrides).webUis;
  errorsOf = overrides: (k8sVars overrides).errors;
  hasError = overrides: infix: lib.any (lib.hasInfix infix) (errorsOf overrides);
  # What a UI's setting is called.
  settingOf = name: if name == "longhorn" then "storage.longhorn.ui" else "monitoring.${name}.ui";
  publicOf =
    name:
    if name == "longhorn" then
      { storage.longhorn.ui.exposure = "public"; }
    else
      lib.recursiveUpdate monitoring { monitoring.${name}.ui.exposure = "public"; };

  # Single sign-on with monitoring: every UI, behind the login. VPN users:
  # alice (admin), bob (family), carol (admin, disabled), dave (friends,
  # signing in as "dave-sso").
  extraUsers = {
    carol = {
      ip = "10.0.100.4";
      group = "admin";
      publicKeySecret = "alice_wg_public_key";
      allowedIPs = "10.0.100.0/24";
      description = "test";
      enabled = false;
    };
    dave = {
      ip = "10.0.100.5";
      group = "friends";
      publicKeySecret = "bob_wg_public_key";
      allowedIPs = "10.0.100.0/24";
      description = "test";
      ssoUser = "dave-sso";
      enabled = true;
    };
  };
  ssoMonitoring = lib.recursiveUpdate (lib.recursiveUpdate ssoOverrides monitoring) {
    wireguardUsers = extraUsers;
  };
  ssoLab = mkTestLab (lib.recursiveUpdate variants.sso { overrides = ssoMonitoring; });
  warningsOf =
    overrides:
    (typeVars {
      vars = lib.recursiveUpdate baseVars overrides;
      extraCatalog = null;
    }).warnings;
  # Every object of the render.
  allObjects = lab: lib.concatMap (a: a.objects) (lib.attrValues lab.nixidyEnv.config.applications);
  protectedHosts = map host unauthenticated;
  # A rule that only redirects (HTTP to HTTPS): it serves nothing.
  redirectOnly =
    r:
    (r.backendRefs or [ ]) == [ ]
    && (r.filters or [ ]) != [ ]
    && lib.all (f: f.type == "RequestRedirect") r.filters;
  hasLogin =
    r:
    lib.any (f: f.type == "ExtensionRef" && f.extensionRef.name == "nixlab-admin-login") (
      r.filters or [ ]
    );
  emailsOf = lab: (object lab "admin-login" "ConfigMap" "admin-login-emails").data.emails;
  loginEmails = emailsOf ssoLab;
  # A family device signing in as alice (sharing her ssoUser), and frank,
  # an admin with an identity of his own.
  sharedOverrides = lib.recursiveUpdate ssoMonitoring {
    wireguardUsers = {
      eve = {
        ip = "10.0.100.6";
        group = "family";
        publicKeySecret = "bob_wg_public_key";
        allowedIPs = "10.0.100.0/24";
        description = "test";
        ssoUser = "alice";
        enabled = true;
      };
      frank = {
        ip = "10.0.100.7";
        group = "admin";
        publicKeySecret = "alice_wg_public_key";
        allowedIPs = "10.0.100.0/24";
        description = "test";
        enabled = true;
      };
    };
  };
  sharedLab = mkTestLab (lib.recursiveUpdate variants.sso { overrides = sharedOverrides; });
  objectsOf = lab: app: lab.nixidyEnv.config.applications.${app}.objects or [ ];
  routeIn =
    lab: app: name:
    lib.findFirst (o: o.kind == "HTTPRoute" && o.metadata.name == name) null (objectsOf lab app);
  filterNames =
    route: map (f: f.extensionRef.name) (lib.concatMap (r: r.filters or [ ]) route.spec.rules);
  argocdParams =
    lab: lab.nixidyEnv.config.applications.argocd.helm.releases.argocd.values.configs.params;
  exposureOf = lab: key: lab.nixidyEnv.config.nixlab.gateway.exposures.${key} or null;
  # The UIs' routes: app, namespace, route name, backend Service and port.
  uiRoutes = flavor: {
    argocd = {
      app = "argocd-ui";
      ns = "argocd";
      service = "argocd-server";
      port = 80;
      chartApp = "argocd";
    };
    longhorn = {
      app = "longhorn-ui";
      ns = "longhorn-system";
      service = "longhorn-frontend";
      port = 80;
      chartApp = "longhorn";
    };
    prometheus = {
      app = "monitoring-ui";
      ns = "monitoring";
      service = if flavor == "light" then "prometheus-server" else "kube-prometheus-stack-prometheus";
      port = if flavor == "light" then 80 else 9090;
      chartApp = "monitoring";
    };
    alertmanager = {
      app = "monitoring-ui";
      ns = "monitoring";
      service =
        if flavor == "light" then "prometheus-alertmanager" else "kube-prometheus-stack-alertmanager";
      port = 9093;
      chartApp = "monitoring";
    };
  };
  # The route's backend is a Service the chart renders, with that port.
  backendExists =
    lab: r:
    let
      svc = object lab r.chartApp "Service" r.service;
    in
    svc != null && lib.any (p: p.port == r.port) svc.spec.ports;
  # Every NetworkPolicy of the render in namespace `ns`.
  policiesIn =
    lab: ns:
    lib.filter (o: o.kind == "NetworkPolicy" && (o.metadata.namespace or null) == ns) (
      lib.concatMap (a: a.objects) (lib.attrValues lab.nixidyEnv.config.applications)
    );
  # Whether `from` (a namespace) reaches the pods a Service selects: no
  # policy selects them, or the ones that do let that namespace in.
  reaches =
    lab: ns: service: from:
    let
      svc = object lab (lib.head (lib.attrNames service)) "Service" (lib.head (lib.attrValues service));
      labels = svc.spec.selector;
      selects =
        p:
        let
          sel = p.spec.podSelector;
        in
        (sel.matchExpressions or [ ]) != [ ]
        || lib.all (k: (labels.${k} or null) == sel.matchLabels.${k}) (
          lib.attrNames (sel.matchLabels or { })
        );
      lets =
        p:
        lib.any (
          rule:
          !(rule ? from)
          || lib.any (
            f:
            !(f ? podSelector)
            && (f.namespaceSelector.matchLabels."kubernetes.io/metadata.name" or null) == from
          ) rule.from
        ) (p.spec.ingress or [ ]);
    in
    svc != null && lib.all (p: !(selects p) || lets p) (policiesIn lab ns);
  caDeployment = (object ssoLab "ca" "Deployment" "ca").spec.template.spec;
  caPage = object ssoLab "ca" "ConfigMap" "ca-page";
  loginDeployment = (object ssoLab "admin-login" "Deployment" "admin-login").spec.template.spec;
  loginEnv = lib.listToAttrs (
    map (e: lib.nameValuePair e.name (e.value or e.valueFrom)) (lib.head loginDeployment.containers).env
  );
in
{
  # Who reaches each UI, from the settings alone.
  web-uis-levels = expect "web-uis-levels" (
    [
      (is (
        (uisOf { }).argocd.exposure == "lan" && !(uisOf { }).argocd.login && (uisOf { }).argocd.enable
      ) "Argo CD's UI: lan by default, without nixlab's login (it has its own)")
      (is (
        (uisOf { }).argocd.host == host "argocd"
        && (uisOf monitoring).prometheus.host == host "prometheus"
        && (uisOf monitoring).alertmanager.host == host "alertmanager"
        && (uisOf { }).longhorn.host == host "longhorn"
      ) "at argocd., longhorn., prometheus. and alertmanager.<domain>")
      (is (
        !(uisOf { }).prometheus.enable && !(uisOf { }).alertmanager.enable
      ) "Prometheus' and Alertmanager's only with monitoring")
      (is (!(uisOf { gitops.engine = "flux"; }).argocd.enable) "no Argo CD route with Flux")
      (is (
        !(uisOf { storage.longhorn.ui.enable = false; }).longhorn.enable
        && !(uisOf { gitops.ui.exposure = "none"; }).argocd.enable
      ) "turned off (enable = false, or exposure = \"none\")")
      (is (
        (uisOf { gitops.ui.exposure = "public"; }).argocd.exposure == "public"
      ) "Argo CD's may be public (its own login)")
      (is (
        (uisOf { tunnel.enable = true; }).argocd.exposure == "vpn"
        && (uisOf { tunnel.enable = true; }).argocd.vpnGroups == [ "admin" ]
      ) "with the tunnel (lan can't be enforced), Argo CD's falls back to vpn, for the admin group")
      (is
        (
          let
            uis = uisOf ciliumNoLan;
          in
          uis.argocd.exposure == "vpn" && uis.ca.exposure == "vpn" && errorsOf ciliumNoLan == [ ]
        )
        "with Cilium's gateway and no lanGatewayIp (no lan gateway), Argo CD's and the CA's page fall back to vpn"
      )
      (is (
        let
          uis = uisOf (lib.recursiveUpdate ciliumNoLan { lanGatewayIp = "192.168.1.195"; });
        in
        uis.argocd.exposure == "lan" && uis.ca.exposure == "lan"
      ) "with its lanGatewayIp, they're lan")
    ]
    ++ lib.concatMap (name: [
      (is (
        (uisOf monitoring).${name}.exposure == "vpn"
        && (uisOf monitoring).${name}.vpnGroups == [ "admin" ]
        && !(uisOf monitoring).${name}.login
      ) "${name}: without single sign-on, vpn for the admin group")
      (is (
        let
          ui = (uisOf (lib.recursiveUpdate ssoOverrides monitoring)).${name};
        in
        ui.exposure == "lan" && ui.login && ui.vpnGroups == null
      ) "${name}: with single sign-on, lan behind the login")
      (is (
        let
          ui = (uisOf (lib.recursiveUpdate monitoring { vpn.enable = false; })).${name};
        in
        !ui.enable && ui.exposure == "none"
      ) "${name}: without the VPN nor the login, no route at all")
      (is (
        let
          ui =
            (uisOf (
              lib.recursiveUpdate (lib.recursiveUpdate ssoOverrides monitoring) {
                network.stack = "cilium";
                gateway.implementation = "cilium";
                nodes.tmaster.address = "192.168.1.10";
                metallb.enable = false;
                lanGatewayIp = "192.168.1.195";
              }
            )).${name};
        in
        ui.exposure == "vpn" && !ui.login
      ) "${name}: with Cilium's gateway (no forward-auth), vpn even with single sign-on")
      (is (
        let
          ui =
            (uisOf (lib.recursiveUpdate (lib.recursiveUpdate ssoOverrides monitoring) (publicOf name))).${name};
        in
        ui.exposure == "public"
        && ui.login
        &&
          errorsOf (lib.recursiveUpdate (lib.recursiveUpdate ssoOverrides monitoring) (publicOf name)) == [ ]
      ) "${name}: public behind the login is allowed")
    ]) unauthenticated
    ++ [
      (is
        (
          (k8sVars ssoOverrides).adminLogin.enable
          && (k8sVars ssoOverrides).adminLogin.emails == [ "alice@auth.${domain}" ]
          && (k8sVars ssoOverrides).adminLogin.exposure == "lan"
        )
        "the login lets in the admin group's VPN users only (alice, not bob of family), as single sign-on names them"
      )
      (is (!(k8sVars monitoring).adminLogin.enable) "no login without single sign-on")
      (is (
        (uisOf ssoOverrides).ca.enable
        && (uisOf ssoOverrides).ca.exposure == "lan"
        && (uisOf ssoOverrides).ca.host == host "ca"
      ) "the internal CA's page at ca.<domain>, lan")
      (is (!(uisOf { }).ca.enable) "no CA page with Let's Encrypt (Cloudflare)")
    ]
  );

  # Public without the login is refused for the UIs that have no login of
  # their own, with a message that says why and what to do instead.
  web-uis-refused = expect "web-uis-refused" (
    lib.concatMap (name: [
      (is (
        hasError (publicOf name) "${settingOf name}.exposure = \"public\": ${name} has no login of its own"
        && hasError (publicOf name) "never public without nixlab's login"
      ) "${name}: exposure = \"public\" without the login is an error")
      (is (refused { overrides = publicOf name; }) "${name}: and the lab doesn't render")
      (is (hasError
        (lib.recursiveUpdate (lib.recursiveUpdate ssoOverrides (publicOf name)) (
          if name == "longhorn" then
            { storage.longhorn.ui.login = false; }
          else
            { monitoring.${name}.ui.login = false; }
        ))
        "never public without nixlab's login"
      ) "${name}: login = false makes public an error even with single sign-on")
    ]) unauthenticated
    ++ [
      (is (hasError
        {
          storage.longhorn.ui.login = true;
        }
        "storage.longhorn.ui.login needs single sign-on"
      ) "login = true without single sign-on is an error")
      (is (hasError
        (lib.recursiveUpdate ssoOverrides {
          storage.longhorn.ui = {
            login = true;
            exposure = "vpn";
          };
        })
        "storage.longhorn.ui.login is for exposure \"lan\" or \"public\""
      ) "login = true with exposure = \"vpn\" is an error")
      (is (hasError
        {
          storage.longhorn.ui.vpnGroups = [ "nosuch" ];
        }
        "storage.longhorn.ui: vpnGroups: \"nosuch\" isn't a VPN group"
      ) "an unknown VPN group is an error")
      (is (errorsOf { gitops.ui.exposure = "public"; } == [ ]) "Argo CD's public is fine")
      (is
        (
          !(refused { overrides = ciliumNoLan; })
          && refused { overrides = lib.recursiveUpdate ciliumNoLan { gitops.ui.exposure = "lan"; }; }
        )
        "with Cilium's gateway and no lanGatewayIp, the lab renders; only a lan you set needs the lan gateway"
      )
    ]
  );

  # The routes in the render: each one's level, its login, its backend.
  web-uis = expect "web-uis" (
    [
      (is (
        (exposureOf labs.default "argocd/argocd").exposure == "lan"
        && !(exposureOf labs.default "argocd/argocd").auth
        && (routeIn labs.default "argocd-ui" "argocd").metadata.annotations."nixlab.dev/exposure" == "lan"
        && filterNames (routeIn labs.default "argocd-ui" "argocd") == [ "nixlab-lan-argocd" ]
      ) "Argo CD's route: lan (the allow-list), no login of nixlab's")
      (is (argocdParams labs.default)."server.insecure"
        "Argo CD's server speaks plain HTTP behind the gateway (or it redirects every request)"
      )
      (is (
        routeIn labs.default "longhorn-ui" "longhorn" == null
        && (exposureOf labs.default "longhorn-system/longhorn").exposure == "vpn"
        && (exposureOf labs.default "longhorn-system/longhorn").vpnGroups == [ "admin" ]
        && lib.elem (host "longhorn") (vpnHostsOf labs.default)
        && !(lib.elem (host "longhorn") labs.default.nixidyEnv.config.nixlab.gateway.hosts)
      ) "without single sign-on, Longhorn's: no gateway route, served by the VPN to the admin group")
      (is (lib.hasInfix "@vpn_users remote_ip 10.0.100.2\n" (
        lib.elemAt (lib.splitString "${host "longhorn"}:443 {"
          (object labs.default "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile
        ) 1
      )) "the VPN's Caddy lets in only the admin group's users (alice's address)")
      (is (
        backendExists labs.default (uiRoutes "light").argocd
        && backendExists labs.default (uiRoutes "light").longhorn
      ) "Argo CD's and Longhorn's routes go to Services their charts render, on those ports")
      (is (
        reaches labs.default "argocd" { argocd = "argocd-server"; } "gateway-system"
        && reaches labs.default "longhorn-system" { longhorn = "longhorn-frontend"; } "wireguard-system"
      ) "the gateway reaches Argo CD's server, the VPN's Caddy Longhorn's UI (no policy keeps them out)")
    ]
    # With single sign-on: every unauthenticated UI behind the login.
    ++ map (
      name:
      let
        r = (uiRoutes "light").${name};
        route = routeIn ssoLab r.app name;
      in
      is
        (
          route != null
          && route.metadata.annotations."nixlab.dev/exposure" == "lan"
          &&
            filterNames route == [
              "nixlab-lan-${name}"
              "nixlab-admin-login"
            ]
          && (exposureOf ssoLab "${r.ns}/${name}").auth
          && object ssoLab r.app "Middleware" "nixlab-admin-login" != null
          && backendExists ssoLab r
          && reaches ssoLab r.ns { ${r.chartApp} = r.service; } "gateway-system"
        )
        "${name}, with single sign-on: lan, the allow-list then the login, its middleware in its namespace, its Service, the gateway reaches it"
    ) unauthenticated
    ++ [
      (is (
        let
          mw = (object ssoLab "longhorn-ui" "Middleware" "nixlab-admin-login").spec.forwardAuth;
        in
        mw.address == net.serviceUrl {
          name = "admin-login";
          namespace = "admin-login";
          path = "/";
        }
        && !mw.trustForwardHeader
      ) "the login's middleware asks oauth2-proxy, never trusting a client's X-Forwarded-*")
      (is
        (
          loginEnv.OAUTH2_PROXY_PROVIDER == "oidc"
          && loginEnv.OAUTH2_PROXY_OIDC_ISSUER_URL == "https://auth.${domain}"
          && loginEnv.OAUTH2_PROXY_REDIRECT_URL == "https://admin-login.${domain}/oauth2/callback"
          && loginEnv.OAUTH2_PROXY_COOKIE_NAME == "_nixlab_admin_login"
          && loginEnv.OAUTH2_PROXY_APPROVAL_PROMPT == "auto"
          && loginEnv.OAUTH2_PROXY_PROVIDER_CA_FILES == "/sso-ca/ca.crt"
          && !(loginEnv ? OAUTH2_PROXY_EMAIL_DOMAINS)
          &&
            (object ssoLab "admin-login" "ConfigMap" "admin-login-emails").data.emails
            == "alice@auth.${domain}\n"
        )
        "the login: Dex (single sign-on) as its provider, trusting the internal CA, letting in only the admin group's emails"
      )
      (is (
        ssoLab.nixidyEnv.config.nixlab.sso.clients.admin-login.redirectURIs == [
          "https://admin-login.${domain}/oauth2/callback"
        ]
      ) "a client of Dex, sent back to the login's callback")
      (is (reaches ssoLab "admin-login" {
        admin-login = "admin-login";
      } "gateway-system") "the gateway reaches the login (its isolation lets it in)")
    ]
    ++ [
      (is (
        (exposureOf labs.default "argocd/argocd").platform
        && (exposureOf labs.default "longhorn-system/longhorn").platform
        && (exposureOf ssoLab "admin-login/admin-login").platform
        && (exposureOf ssoLab "ca/ca").platform
        && !(exposureOf ssoLab "nextcloud/nextcloud").platform
      ) "the UIs, the login and the CA's page are nixlab's own pages (an app isn't)")
      (is (
        let
          c = ssoLab.nixidyEnv.config.nixlab;
          # The status page's monitors (core/status, from the gateway's routes).
          monitored = map (m: m.app) (
            (import ../../modules/core/status { inherit lib; }).implementations.kubernetes.monitored {
              nixidy = ssoLab.nixidyEnv.config;
            }
          );
        in
        !(lib.elem "ca" monitored)
        && !(lib.elem "admin-login" monitored)
        && !(c.healthchecks ? ca)
        && !(c.healthchecks ? admin-login)
        && lib.elem "nextcloud" monitored
      ) "like Grafana's and Pi-hole's, they get no status-page monitor (your apps do)")
    ]
    # The CA's page: the certificate only.
    ++ [
      (is (
        (exposureOf ssoLab "ca/ca").exposure == "lan" && routeIn ssoLab "ca" "ca" != null
      ) "the CA's page: a lan route at ca.<domain>")
      (is (
        lib.filter (v: v ? secret) caDeployment.volumes == [
          {
            name = "certificate";
            secret = {
              secretName = "ca-page-certificate";
              items = [
                {
                  key = "ca.crt";
                  path = "nixlab-ca.crt";
                }
              ];
            };
          }
        ]
      ) "its one Secret volume mounts only ca.crt (no tls.key)")
      (is (
        lib.all (c: !(c ? env) || lib.all (e: !(e ? valueFrom)) c.env) caDeployment.containers
        && lib.all (c: !(c ? envFrom)) caDeployment.containers
        && !(lib.any (v: lib.hasInfix "homelab-ca" (builtins.toJSON v)) caDeployment.volumes)
      ) "no Secret in its environment, and the CA's own Secret (homelab-ca, with its key) nowhere")
      (is (
        (object ssoLab "ca" "Certificate" "ca-page-certificate").spec.issuerRef.name == "homelab-ca"
      ) "its certificate is the internal CA's (whose ca.crt is the CA's own)")
      (is (
        lib.hasInfix "handle /nixlab-ca.crt {" caPage.data.Caddyfile
        && lib.hasInfix "admin off" caPage.data.Caddyfile
        && lib.hasInfix "href=\"/nixlab-ca.crt\"" caPage.data."index.html"
      ) "it serves the certificate and the page, with no admin endpoint")
    ]
  );

  # Prometheus' and Alertmanager's routes in both monitoring flavors go to
  # the Services their charts render.
  web-uis-monitoring = expect "web-uis-monitoring" (
    lib.concatMap
      (
        { lab, flavor }:
        map
          (
            name:
            let
              r = (uiRoutes flavor).${name};
            in
            is
              (
                (exposureOf lab "monitoring/${name}").exposure == "vpn"
                && (exposureOf lab "monitoring/${name}").vpnGroups == [ "admin" ]
                && (exposureOf lab "monitoring/${name}").backend.name == r.service
                && backendExists lab r
                && reaches lab "monitoring" { monitoring = r.service; } "wireguard-system"
              )
              "${flavor} flavor: ${name}'s at the VPN for the admin group, to ${r.service}:${toString r.port}, which the chart renders and the VPN reaches"
          )
          [
            "prometheus"
            "alertmanager"
          ]
      )
      [
        {
          lab = labs.monitoring;
          flavor = "light";
        }
        {
          lab = labs.monitoring-full;
          flavor = "full";
        }
      ]
  );

  # The CA's page, served by Caddy with its Caddyfile here: the certificate
  # and the page, nothing else (not the Secret volume's other files).
  web-uis-ca-page =
    let
      caddyfile = builtins.toFile "Caddyfile" caPage.data.Caddyfile;
      index = builtins.toFile "index.html" caPage.data."index.html";
    in
    pkgs.runCommand "web-uis-ca-page"
      {
        nativeBuildInputs = [
          pkgs.caddy
          pkgs.curl
        ];
      }
      ''
        export HOME=$TMPDIR XDG_CONFIG_HOME=$TMPDIR XDG_DATA_HOME=$TMPDIR
        mkdir -p cert/..data page
        echo "-----BEGIN CERTIFICATE-----" > cert/..data/nixlab-ca.crt
        ln -s ..data/nixlab-ca.crt cert/nixlab-ca.crt
        echo "secret" > cert/..data/tls.key
        cp ${index} page/index.html
        sed -e "s#root \* /cert#root * $PWD/cert#" -e "s#root \* /page#root * $PWD/page#" ${caddyfile} > Caddyfile
        caddy adapt --config Caddyfile --adapter caddyfile >/dev/null
        caddy run --config Caddyfile --adapter caddyfile & pid=$!
        for _ in $(seq 50); do curl -s -o /dev/null http://127.0.0.1:8080/ && break; sleep 0.2; done
        get() { curl -s -o body -D headers -w '%{http_code}' "http://127.0.0.1:8080$1"; }
        [ "$(get /nixlab-ca.crt)" = 200 ] && grep -q 'BEGIN CERTIFICATE' body \
          && grep -qi 'content-disposition: attachment; filename="nixlab-ca.crt"' headers \
          || { echo "the certificate isn't served as a download"; cat headers; kill $pid; exit 1; }
        [ "$(get /)" = 200 ] && grep -q 'Download the CA certificate' body || { echo "no page"; kill $pid; exit 1; }
        for p in /tls.key /..data/tls.key /cert/nixlab-ca.crt /cert/..data/tls.key /index.html/../../cert/..data/tls.key /Caddyfile; do
          [ "$(get "$p")" = 404 ] || { echo "$p is served"; kill $pid; exit 1; }
        done
        kill $pid
        touch $out
      '';

  # Being signed in isn't enough: only the admin group gets past the login,
  # and nothing serves the protected hosts around it.
  web-uis-admin-only = expect "web-uis-admin-only" (
    [
      # (1) Who the rendered login lets in.
      (is
        (
          loginEnv.OAUTH2_PROXY_AUTHENTICATED_EMAILS_FILE == "/etc/oauth2-proxy/emails"
          && !(loginEnv ? OAUTH2_PROXY_EMAIL_DOMAINS)
          && !(loginEnv ? OAUTH2_PROXY_ALLOWED_GROUPS)
          &&
            lib.any (m: m.mountPath == "/etc/oauth2-proxy")
              (lib.head loginDeployment.containers).volumeMounts
        )
        "the login admits by its emails file alone (no email domain, which would let in anyone Dex knows)"
      )
      (is (lib.hasInfix "alice@auth.${domain}\n" loginEmails) "the admin group's user (alice) is in it, as single sign-on names her")
      (is (!(lib.hasInfix "bob@" loginEmails)) "the family group's user (bob) isn't")
      (is (
        !(lib.hasInfix "dave" loginEmails)
      ) "the friends group's user (dave, signing in as dave-sso) isn't")
      (is (!(lib.hasInfix "carol@" loginEmails)) "a disabled admin user (carol) isn't")
      (is (loginEmails == "alice@auth.${domain}\n") "nobody else is")
      (is (
        !(lib.any (lib.hasInfix "admin group") (warningsOf ssoMonitoring))
        && lib.any (lib.hasInfix "let in the admin group's VPN users, and it has none") (
          warningsOf (
            lib.recursiveUpdate ssoMonitoring {
              wireguardUsers.alice.enabled = false;
            }
          )
        )
        &&
          (k8sVars (lib.recursiveUpdate ssoMonitoring { wireguardUsers.alice.enabled = false; }))
          .adminLogin.emails == [ ]
      ) "with no enabled admin user, the login lets nobody in, and a warning says so")
      # An identity an admin shares with a device outside the admin group
      # fails closed.
      (is
        (!(lib.hasInfix "alice@" (emailsOf sharedLab)) && emailsOf sharedLab == "frank@auth.${domain}\n")
        "a family device sharing alice's ssoUser: that identity isn't admitted (frank, an admin of his own, still is)"
      )
      (is (
        (k8sVars sharedOverrides).adminLogin.sharedAdminIdentities == {
          alice = [
            "alice"
            "eve"
          ];
        }
        && lib.any (
          w: lib.hasInfix "leaves out the single sign-on identity \"alice\"" w && lib.hasInfix "alice, eve" w
        ) (warningsOf sharedOverrides)
      ) "and a warning names the identity and the users sharing it")
      (is (
        (k8sVars (lib.recursiveUpdate sharedOverrides { wireguardUsers.eve.enabled = false; }))
        .adminLogin.emails == [
          "alice@auth.${domain}"
          "frank@auth.${domain}"
        ]
      ) "a disabled device sharing it doesn't count")
    ]
    # (2) Every route for the protected hosts goes through the login, on
    # every rule; nothing else serves them.
    ++ map (
      h:
      let
        routes = lib.filter (
          o:
          lib.elem o.kind [
            "HTTPRoute"
            "TLSRoute"
            "GRPCRoute"
            "TCPRoute"
          ]
          && lib.elem h (o.spec.hostnames or [ ])
        ) (allObjects ssoLab);
      in
      is (
        routes != [ ] && lib.all (r: r.kind == "HTTPRoute" && lib.all hasLogin r.spec.rules) routes
      ) "${h}: every route serving it is an HTTPRoute with the login on every rule"
    ) protectedHosts
    ++ [
      (is
        (lib.all (
          o:
          !(lib.elem o.kind [
            "HTTPRoute"
            "TLSRoute"
            "GRPCRoute"
            "TCPRoute"
          ])
          || (o.spec.hostnames or [ ]) != [ ]
          || lib.all redirectOnly o.spec.rules
        ) (allObjects ssoLab))
        "no route without hostnames (one that would match every host) serves anything but the HTTPS redirect"
      )
      (is (lib.all (
        o:
        !(lib.elem o.kind [
          "HTTPRoute"
          "TLSRoute"
          "GRPCRoute"
          "TCPRoute"
        ])
        || lib.all (n: !(lib.hasPrefix "*" n)) (o.spec.hostnames or [ ])
      ) (allObjects ssoLab)) "no wildcard route that would cover them")
      (is
        (
          let
            inherit ((object ssoLab "traefik" "Gateway" "nixlab").spec) listeners;
          in
          lib.all (
            h:
            lib.all (l: l.protocol == "HTTPS") (lib.filter (l: (l.hostname or null) == h) listeners)
            && !(lib.elem h ssoLab.nixidyEnv.config.nixlab.gateway.passthroughHosts)
            && !(lib.elem h (vpnHostsOf ssoLab))
          ) protectedHosts
        )
        "their listeners are HTTPS ones (no TLS passthrough around the gateway), and the VPN doesn't serve them either"
      )
    ]
    # (3) login = true with exposure = "public": only with the login.
    ++ lib.concatMap (
      name:
      let
        asked =
          if name == "longhorn" then
            {
              storage.longhorn.ui = {
                login = true;
                exposure = "public";
              };
            }
          else
            lib.recursiveUpdate monitoring {
              monitoring.${name}.ui = {
                login = true;
                exposure = "public";
              };
            };
        withSso = lib.recursiveUpdate ssoMonitoring asked;
        ui = (k8sVars withSso).webUis.${name};
      in
      [
        (is
          (
            errorsOf withSso == [ ]
            && ui.exposure == "public"
            && ui.login
            && (k8sVars withSso).adminLogin.exposure == "public"
            && (k8sVars withSso).adminLogin.emails == [ "alice@auth.${domain}" ]
          )
          "${name}: login = true with exposure = \"public\" is allowed, behind the admin-only login (which is public too)"
        )
        (is (
          hasError asked "${settingOf name}.login needs single sign-on"
          && hasError asked "never public without nixlab's login"
          && refused { overrides = asked; }
        ) "${name}: the same without single sign-on is refused (no login to be behind)")
      ]
    ) unauthenticated
  );
}
