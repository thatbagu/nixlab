# Logging in to apps (auth = true): oauth2-proxy at login.<domain> with a
# public identity provider (vars.nix auth: GitHub, Google or any OIDC),
# letting in only auth.allowedEmails. Each protected app's route goes
# through a Traefik forward-auth middleware in its namespace; one login
# covers every app (the session cookie is for .<domain>: the login at
# login.<domain> sets it, and every app's host must send it back). Only with
# Traefik (its CRD provider reads the middleware).
# Without Kubernetes the gateway's node runs the same login, with the same
# settings and Secret (modules/nixos/native/gateway: Caddy's forward_auth):
# here, only its Secret is declared, for `nixlab secrets`.
{
  lib,
  config,
  vars,
  userVars,
  ...
}:

let
  inherit (import ../../../lib/images.nix { inherit lib; }) images;
  inherit (config.nixlab.auth) apps;
  on = apps != { } && vars.layers.ingress;
  native = apps != { } && !vars.kube;
  coreGateway = import ../../core/gateway { inherit lib; };
  # Its Secret: the provider's client (yours) and the session cookie's key
  # (generated). The same natively.
  secrets.oauth2-proxy = {
    client-id = "auth_client_id";
    client-secret = "auth_client_secret";
    cookie-secret = {
      name = "auth_cookie_secret";
      generate = 16;
    };
  };
  # Typed, with their defaults (modules/vars/options.nix).
  cfg = userVars.auth;
  namespace = "auth";
  host = "login.${vars.domain}";
  image = images."oauth2-proxy";
  lib' = import ../../../lib { inherit lib userVars; };

  # The login app's own definition, without its (empty) nixlab.auth.apps:
  # this module's condition depends on that option.
  withoutAuthApps = w: w // { nixlab = removeAttrs w.nixlab [ "auth" ]; };

  middleware = ns: {
    apiVersion = "traefik.io/v1alpha1";
    kind = "Middleware";
    metadata = {
      name = "nixlab-auth";
      namespace = ns;
    };
    spec.forwardAuth = {
      address = "http://oauth2-proxy.${namespace}.svc.cluster.local/";
      # Traefik tells oauth2-proxy the request's host, path and scheme
      # (X-Forwarded-*) from the request itself, never the client's: those
      # decide where the login sends you back to. (Traefik always terminates
      # TLS: the edge proxy and the tunnel pass TCP through.)
      trustForwardHeader = false;
      authResponseHeaders = [
        "X-Auth-Request-User"
        "X-Auth-Request-Email"
      ];
    };
  };
in
{
  options.nixlab.auth.apps = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          namespace = lib.mkOption { type = lib.types.str; };
          exposure = lib.mkOption {
            type = lib.types.str;
            default = "lan";
          };
        };
      }
    );
    default = { };
    internal = true;
    description = "Apps behind the login (webApp auth = true), by name.";
  };

  config = lib.mkMerge [
    (lib.mkIf native {
      nixlab.appSecrets = lib.mapAttrs (_: keys: { inherit namespace keys; }) secrets;
    })
    (lib.mkIf on (
      lib.mkMerge [
        {
          applications.oauth2-proxy.assertions = [
            {
              assertion = cfg.allowedEmails != [ ];
              message = "nixlab: apps use auth = true, but auth.allowedEmails is empty: list who may log in.";
            }
            {
              # The login is a Traefik forward-auth middleware: Cilium's gateway
              # can't resolve it, and the protected routes would fail.
              assertion = vars.ingressImplementation == "traefik";
              message = "nixlab: apps use auth = true, which needs ingress.implementation = \"traefik\" (the login is a Traefik middleware); with Cilium's gateway, reach those apps over the VPN instead.";
            }
            {
              assertion = cfg.provider != "oidc" || cfg.oidcIssuer != "";
              message = "nixlab: auth.provider = \"oidc\" needs auth.oidcIssuer (your provider's issuer URL, e.g. https://accounts.example.com).";
            }
          ];
        }
        (withoutAuthApps (
          lib'.webApp {
            name = "oauth2-proxy";
            inherit namespace image host;
            port = 4180;
            # Whoever reaches a protected app must reach its login: public as
            # soon as one protected app is (it's only the login, and it lets in
            # only auth.allowedEmails), otherwise only your LAN and the VPN.
            exposure = coreGateway.loginExposure (lib.catAttrs "exposure" (lib.attrValues apps));
            env = {
              OAUTH2_PROXY_PROVIDER = cfg.provider;
              OAUTH2_PROXY_REDIRECT_URL = "https://${host}/oauth2/callback";
              OAUTH2_PROXY_COOKIE_DOMAINS = ".${vars.domain}";
              OAUTH2_PROXY_WHITELIST_DOMAINS = ".${vars.domain}";
              OAUTH2_PROXY_COOKIE_SECURE = "true";
              # Only the emails file: oauth2-proxy's email domain "*" would let
              # every account in, whatever the file says.
              OAUTH2_PROXY_AUTHENTICATED_EMAILS_FILE = "/etc/oauth2-proxy/emails";
              OAUTH2_PROXY_HTTP_ADDRESS = "0.0.0.0:4180";
              # Forward-auth: answer 202 when logged in, send to the provider when not.
              OAUTH2_PROXY_UPSTREAMS = "static://202";
              OAUTH2_PROXY_REVERSE_PROXY = "true";
              OAUTH2_PROXY_SET_XAUTHREQUEST = "true";
              OAUTH2_PROXY_SKIP_PROVIDER_BUTTON = "true";
            }
            // lib.optionalAttrs (cfg.provider == "oidc") { OAUTH2_PROXY_OIDC_ISSUER_URL = cfg.oidcIssuer; };
            secretEnv = {
              OAUTH2_PROXY_CLIENT_ID = {
                secret = "oauth2-proxy";
                key = "client-id";
              };
              OAUTH2_PROXY_CLIENT_SECRET = {
                secret = "oauth2-proxy";
                key = "client-secret";
              };
              OAUTH2_PROXY_COOKIE_SECRET = {
                secret = "oauth2-proxy";
                key = "cookie-secret";
              };
            };
            inherit secrets;
            extraResources = [
              {
                apiVersion = "v1";
                kind = "ConfigMap";
                metadata = {
                  name = "oauth2-proxy-emails";
                  inherit namespace;
                };
                data.emails = lib.concatMapStrings (e: "${e}\n") cfg.allowedEmails;
              }
            ];
            extraVolumes = [
              {
                name = "emails";
                configMap.name = "oauth2-proxy-emails";
              }
            ];
            extraMounts = [
              {
                name = "emails";
                mountPath = "/etc/oauth2-proxy";
                readOnly = true;
              }
            ];
            healthcheck = "/ping";
          }
        ))
        # Each protected app's middleware, in its namespace (Traefik's rule).
        # (One attribute whose value maps over the apps: a list of pieces per
        # app would make this module's shape depend on nixlab.auth.apps.)
        {
          applications = lib.mapAttrs (_: a: {
            yamls = [ (builtins.toJSON (middleware a.namespace)) ];
          }) apps;
        }
      ]
    ))
  ];
}
