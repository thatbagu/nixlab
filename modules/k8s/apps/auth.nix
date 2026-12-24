# Logging in to apps (auth = true): a login in front of apps that have
# none, through the gateway's forward-auth. Who runs it, instead of a
# second thing to set up: the selected SSO provider, when it has its own
# forward-auth endpoint (core/sso/'s contract.nix forwardAuth, e.g.
# Authelia); otherwise the generic oauth2-proxy, at login.<domain>, with a
# public identity provider of your own (vars.nix auth: GitHub, Google or
# any OIDC), letting in only auth.allowedEmails. Each protected app's route
# goes through a Traefik forward-auth middleware in its namespace; one
# login covers every app (the session cookie is for .<domain>: the login
# sets it, and every app's host must send it back). Only with Traefik (its
# CRD provider reads the middleware).
# Without Kubernetes the gateway's node runs the same login, the same way
# (modules/nixos/native/gateway: Caddy's forward_auth): here, only
# oauth2-proxy's Secret is declared, for `nixlab secrets`, and only without
# a provider's own forward-auth.
{
  lib,
  config,
  vars,
  userVars,
  nixlab,
  ...
}:

let
  inherit (nixlab) images;
  inherit (config.nixlab.auth) apps;
  # The selected SSO provider's own forward-auth endpoint, when it has one
  # (core/sso/'s contract.nix): nixlab asks the contract, never which
  # provider it is.
  provider = nixlab.core.sso.providers.${vars.ssoProvider};
  providerForwardAuth = if vars.features.sso then provider.forwardAuth vars nixlab.net else null;
  usingProvider = providerForwardAuth != null;
  on = apps != { } && vars.layers.ingress;
  native = apps != { } && !vars.kube && !usingProvider;
  coreGateway = nixlab.core.gateway;
  # Its Secret: the provider's client (yours) and the session cookie's key
  # (generated). The same natively. Not needed with a provider's own
  # forward-auth (usingProvider): nothing of oauth2-proxy's to declare.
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
  # provider = "oidc" with an https issuer: your own identity provider,
  # which may be one of nixlab's own standalone ones (core/sso/'s
  # Kanidm, reached by its in-cluster certificate - cert-manager's own,
  # under the internal CA without Cloudflare) rather than a public one
  # with its own publicly-trusted certificate - never a plain http one
  # (nothing to trust there). Trusting that CA too (never instead of
  # the system's own: a real public provider's certificate must still
  # verify) covers it, generically - the same CA every catalog app
  # trusts (docs/sso.md, "How apps reach the provider").
  internalCa = !vars.cloudflare && cfg.provider == "oidc" && lib.hasPrefix "https://" cfg.oidcIssuer;
  caSecret = "oauth2-proxy-ca";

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
      address =
        if usingProvider then
          providerForwardAuth
        else
          nixlab.net.serviceUrl {
            name = "oauth2-proxy";
            inherit namespace;
            path = "/";
          };
      # Traefik tells the login the request's host, path and scheme
      # (X-Forwarded-*) from the request itself, never the client's: those
      # decide where it sends you back to. (Traefik always terminates TLS:
      # the edge proxy and the tunnel pass TCP through.)
      trustForwardHeader = false;
      authResponseHeaders =
        if usingProvider then
          [
            "Remote-User"
            "Remote-Name"
            "Remote-Email"
            "Remote-Groups"
          ]
        else
          [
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
              assertion = usingProvider || cfg.allowedEmails != [ ];
              message = "nixlab: apps use auth = true, but auth.allowedEmails is empty: list who may log in.";
            }
            {
              # The login is a Traefik forward-auth middleware: Cilium's gateway
              # can't resolve it, and the protected routes would fail.
              assertion = vars.ingressImplementation == "traefik";
              message = "nixlab: apps use auth = true, which needs ingress.implementation = \"traefik\" (the login is a Traefik middleware); with Cilium's gateway, reach those apps over the VPN instead.";
            }
            {
              assertion = usingProvider || cfg.provider != "oidc" || cfg.oidcIssuer != "";
              message = "nixlab: auth.provider = \"oidc\" needs auth.oidcIssuer (your provider's issuer URL, e.g. https://accounts.example.com).";
            }
          ];
        }
        (lib.mkIf (!usingProvider) (
          withoutAuthApps (
            nixlab.webApp {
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
              // lib.optionalAttrs (cfg.provider == "oidc") {
                OAUTH2_PROXY_OIDC_ISSUER_URL = cfg.oidcIssuer;
                # Kanidm (and any provider of your own) requires PKCE for
                # every client (docs/sso.md): harmless, and still correct,
                # with a provider that doesn't.
                OAUTH2_PROXY_CODE_CHALLENGE_METHOD = "S256";
              }
              // lib.optionalAttrs internalCa {
                OAUTH2_PROXY_PROVIDER_CA_FILES = "/oauth2-proxy-ca/ca.crt";
                OAUTH2_PROXY_PROVIDER_USE_SYSTEM_TRUST_STORE = "true";
              };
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
              ]
              # A certificate of its own, only for its CA (ca.crt): the
              # same issuer as the provider's own, internalCa (above)
              # being how this reuses it without naming any provider.
              ++ lib.optional internalCa {
                apiVersion = "cert-manager.io/v1";
                kind = "Certificate";
                metadata = {
                  name = caSecret;
                  inherit namespace;
                };
                spec = {
                  secretName = caSecret;
                  dnsNames = [ host ];
                  issuerRef = {
                    name = vars.tls.defaultIssuer;
                    kind = "ClusterIssuer";
                  };
                };
              };
              extraVolumes = [
                {
                  name = "emails";
                  configMap.name = "oauth2-proxy-emails";
                }
              ]
              ++ lib.optional internalCa {
                name = "oauth2-proxy-ca";
                secret = {
                  secretName = caSecret;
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
                name = "oauth2-proxy-ca";
                mountPath = "/oauth2-proxy-ca";
                readOnly = true;
              };
              healthcheck = "/ping";
            }
          )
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
