# The platform's web UIs on routes, no port-forward needed (vars.nix
# gitops.ui, storage.longhorn.ui, monitoring.prometheus.ui and
# monitoring.alertmanager.ui): https://argocd.<domain>,
# https://longhorn.<domain>, https://prometheus.<domain> and
# https://alertmanager.<domain>. Who reaches each one (its level, its VPN
# groups, the login) is decided from the settings (modules/vars/derived.nix
# webUis); here, the routes (lib/apps/common.nix exposeRoute), the login in
# front of them, and what Argo CD needs to be routed.
#
# Longhorn's, Prometheus' and Alertmanager's UIs have no login of their own
# (Longhorn's can delete volumes and backups, Alertmanager's silence
# alerts). With single sign-on (sso.enable) they're behind nixlab's login: a
# Traefik forward-auth middleware in their namespace asks oauth2-proxy at
# https://admin-login.<domain>, a client of Dex, which lets in the admin
# group's VPN users (the VPN's Caddy vouches for them: a user logs in over
# the VPN, once; the session cookie, for .<domain>, then works on the LAN
# too). Without it they're only for the admin group, over the VPN. Never
# public without the login (derived.nix refuses it).
#
# Their namespaces aren't isolated (no NetworkPolicy selects these pods: the
# charts' own leave them alone, tests/unit/web-uis.nix checks it), so the
# gateway and the VPN's Caddy reach them; the login is an isolated app that
# lets the gateway in (nixlab.webApp).
{
  lib,
  vars,
  nixlab,
  ...
}:

let
  inherit (nixlab) images;
  uis = vars.webUis;
  login = vars.adminLogin;
  light = vars.monitoring.flavor == "light";

  # Each UI: the app its route is in (one per namespace: the login's
  # middleware is the namespace's), and its Service.
  specs = {
    argocd = {
      app = "argocd-ui";
      namespace = "argocd";
      # Plain HTTP (server.insecure, below): the gateway terminates TLS.
      service = {
        name = "argocd-server";
        port = 80;
      };
    };
    longhorn = {
      app = "longhorn-ui";
      namespace = vars.namespaces.longhorn;
      service = {
        name = "longhorn-frontend";
        port = 80;
      };
    };
    prometheus = {
      app = "monitoring-ui";
      namespace = vars.namespaces.monitoring;
      service =
        if light then
          {
            name = "prometheus-server";
            port = 80;
          }
        else
          {
            name = "kube-prometheus-stack-prometheus";
            port = 9090;
          };
    };
    alertmanager = {
      app = "monitoring-ui";
      namespace = vars.namespaces.monitoring;
      service = {
        name = if light then "prometheus-alertmanager" else "kube-prometheus-stack-alertmanager";
        port = 9093;
      };
    };
  };

  # The login (adminLogin), as each protected route's filter: a middleware
  # in the route's namespace (Traefik's rule).
  middlewareName = "nixlab-admin-login";
  loginFilter = {
    type = "ExtensionRef";
    extensionRef = {
      group = "traefik.io";
      kind = "Middleware";
      name = middlewareName;
    };
  };
  loginMiddleware = namespace: {
    apiVersion = "traefik.io/v1alpha1";
    kind = "Middleware";
    metadata = {
      name = middlewareName;
      inherit namespace;
      annotations."argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
    };
    spec.forwardAuth = {
      address = nixlab.net.serviceUrl {
        inherit (login) name;
        # nixlab.webApp's own default (namespace ? name): admin-login
        # has no namespace of its own to read.
        namespace = login.name;
        path = "/";
      };
      # The request's own host, path and scheme decide where the login sends
      # you back to, never a client's X-Forwarded-* (apps/auth.nix).
      trustForwardHeader = false;
      authResponseHeaders = [
        "X-Auth-Request-User"
        "X-Auth-Request-Email"
      ];
    };
  };

  # A UI's route, as its level says (exposeRoute): its objects and its
  # entry for the gateway (and the VPN).
  routeOf =
    name:
    let
      ui = uis.${name};
      s = specs.${name};
      route = {
        apiVersion = "gateway.networking.k8s.io/v1";
        kind = "HTTPRoute";
        metadata = {
          inherit name;
          inherit (s) namespace;
        };
        spec = {
          parentRefs = [
            {
              inherit (vars.gateway) name namespace;
              sectionName = if vars.layers.certManager then vars.gateway.listener ui.host else "http";
            }
          ];
          hostnames = [ ui.host ];
          rules = [
            (
              {
                backendRefs = [ s.service ];
              }
              // lib.optionalAttrs ui.login { filters = [ loginFilter ]; }
            )
          ];
        };
      };
      exposed = nixlab.exposeRoute {
        inherit name route;
        inherit (s) namespace;
        inherit (ui) exposure vpnGroups;
        setting = "${ui.setting}.exposure";
      };
      routed = vars.layers.ingress && vars.exposure.routed ui.exposure;
    in
    {
      inherit name ui;
      inherit (s) app namespace;
      # Without the gateway, only a vpn one is served (by the VPN).
      registered = ui.enable && (vars.layers.ingress || ui.exposure == "vpn");
      objects = lib.optionals routed exposed.objects;
      hosts = lib.optional routed ui.host;
      inherit (exposed) gateway;
    };
  routes = map routeOf (lib.filter (n: uis.${n}.enable) (lib.attrNames specs));
  registered = lib.filter (r: r.registered) routes;
  byApp = builtins.groupBy (r: r.app) registered;

  # The login: oauth2-proxy, a client of Dex (single sign-on), at
  # https://admin-login.<domain> (its callback), asked by each protected
  # route's middleware. Its session cookie is for .<domain> (every UI's
  # host sends it back), named apart from the apps' login's (apps/auth.nix).
  internalCa = !vars.cloudflare;
  # nixlab's own page, like Grafana's and Pi-hole's: no monitor of its own
  # on the status page (nixlab.routes, nixlab.healthchecks are your apps').
  loginApp = ownPage (
    nixlab.webApp {
      inherit (login) name host exposure;
      image = images."oauth2-proxy";
      port = 4180;
      env = {
        OAUTH2_PROXY_PROVIDER = "oidc";
        OAUTH2_PROXY_PROVIDER_DISPLAY_NAME = "nixlab";
        OAUTH2_PROXY_OIDC_ISSUER_URL = vars.sso.issuer login.clientId;
        OAUTH2_PROXY_CLIENT_ID = login.clientId;
        OAUTH2_PROXY_REDIRECT_URL = "https://${login.host}/oauth2/callback";
        OAUTH2_PROXY_COOKIE_NAME = "_nixlab_admin_login";
        OAUTH2_PROXY_COOKIE_DOMAINS = ".${vars.domain}";
        OAUTH2_PROXY_WHITELIST_DOMAINS = ".${vars.domain}";
        OAUTH2_PROXY_COOKIE_SECURE = "true";
        # Only the admin group's VPN users (by the email single sign-on gives
        # them): no email domain, which would let everyone Dex knows in.
        OAUTH2_PROXY_AUTHENTICATED_EMAILS_FILE = "/etc/oauth2-proxy/emails";
        OAUTH2_PROXY_HTTP_ADDRESS = "0.0.0.0:4180";
        # Forward-auth: 202 when logged in, to Dex when not.
        OAUTH2_PROXY_UPSTREAMS = "static://202";
        OAUTH2_PROXY_REVERSE_PROXY = "true";
        OAUTH2_PROXY_SET_XAUTHREQUEST = "true";
        OAUTH2_PROXY_SKIP_PROVIDER_BUTTON = "true";
        # Dex already skips its approval screen (skipApprovalScreen); without
        # this, oauth2-proxy asks for approval_prompt=force and Dex shows
        # "Grant access" at every login anyway.
        OAUTH2_PROXY_APPROVAL_PROMPT = "auto";
      }
      // lib.optionalAttrs internalCa {
        # Dex's certificate is the internal CA's.
        OAUTH2_PROXY_PROVIDER_CA_FILES = "/sso-ca/ca.crt";
      };
      secretEnv = {
        OAUTH2_PROXY_CLIENT_SECRET = {
          secret = vars.sso.secretName login.clientId;
          key = "client-secret";
        };
        OAUTH2_PROXY_COOKIE_SECRET = {
          secret = login.name;
          key = "cookie-secret";
        };
      };
      secrets.${login.name}.cookie-secret = {
        name = "admin_login_cookie_secret";
        generate = 16;
      };
      extraResources = [
        {
          apiVersion = "v1";
          kind = "ConfigMap";
          metadata = {
            name = "${login.name}-emails";
            namespace = login.name;
          };
          data.emails = lib.concatMapStrings (e: "${e}\n") login.emails;
        }
      ]
      # With the internal CA, its certificate (of the same issuer as Dex's,
      # ca.crt only mounted).
      ++ lib.optional internalCa {
        apiVersion = "cert-manager.io/v1";
        kind = "Certificate";
        metadata = {
          name = "sso-ca";
          namespace = login.name;
        };
        spec = {
          secretName = "sso-ca";
          dnsNames = [ login.host ];
          issuerRef = {
            name = vars.tls.defaultIssuer;
            kind = "ClusterIssuer";
          };
        };
      };
      extraVolumes = [
        {
          name = "emails";
          configMap.name = "${login.name}-emails";
        }
      ]
      ++ lib.optional internalCa {
        name = "sso-ca";
        secret = {
          secretName = "sso-ca";
          items = [
            {
              key = "ca.crt";
              path = "ca.crt";
            }
          ];
        };
      };
      extraMounts = [
        {
          name = "emails";
          mountPath = "/etc/oauth2-proxy";
          readOnly = true;
        }
      ]
      ++ lib.optional internalCa {
        name = "sso-ca";
        mountPath = "/sso-ca";
        readOnly = true;
      };
    }
  );
  ownPage =
    w:
    w
    // {
      nixlab = removeAttrs w.nixlab [
        "routes"
        "healthchecks"
      ];
    };
in
{
  config = lib.mkMerge [
    {
      docs.services.web-uis.summary = "Routes Argo CD's, Longhorn's, Prometheus' and Alertmanager's own web UIs, behind a login.";
      nixlab.gateway.exposures = lib.mergeAttrsList (
        map (r: lib.mapAttrs (_: e: e // { platform = true; }) r.gateway) registered
      );
      applications = lib.mapAttrs (_: rs: {
        inherit (lib.head rs) namespace;
        # After the gateway (its CRDs) and what each shows.
        syncWave = 4;
        yamls = map builtins.toJSON (
          lib.concatMap (r: r.objects) rs
          ++ lib.optional (lib.any (r: r.ui.login && r.objects != [ ]) rs) (
            loginMiddleware (lib.head rs).namespace
          )
        );
      }) (lib.filterAttrs (_: rs: lib.any (r: r.objects != [ ]) rs) byApp);
    }
    # Argo CD's server behind a TLS-terminating proxy (the gateway, the
    # VPN's Caddy): plain HTTP, or it redirects every request to HTTPS.
    (lib.mkIf uis.argocd.enable {
      applications.argocd.helm.releases.argocd.values.configs.params."server.insecure" = true;
    })
    (lib.mkIf login.enable (
      lib.mkMerge [
        loginApp
        {
          nixlab.sso.clients.${login.clientId} = {
            name = "nixlab";
            namespace = login.name;
            redirectURIs = [ "https://${login.host}/oauth2/callback" ];
          };
          # One of nixlab's own pages (the gateway's routes say so).
          nixlab.gateway.exposures."${login.name}/${login.name}".platform = true;
        }
      ]
    ))
  ];
}
