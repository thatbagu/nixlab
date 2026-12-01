# Logging in to apps: oauth2-proxy and a forward-auth middleware per app.
{
  expect,
  is,
  labs,
  lib,
  mkTestLab,
  variants,
}:

{
  # Logging in to apps: oauth2-proxy and a forward-auth middleware per app.
  auth =
    let
      env = labs.auth.nixidyEnv.config;
      obj = app: kind: lib.findFirst (o: o.kind == kind) null env.applications.${app}.objects;
      rule = app: lib.head (obj app "HTTPRoute").spec.rules;
      proxyEnv = lib.listToAttrs (
        map (
          e: lib.nameValuePair e.name (e.value or e.valueFrom)
        ) (lib.head (obj "oauth2-proxy" "Deployment").spec.template.spec.containers).env
      );
      traefik = env.applications.traefik.helm.releases.traefik.values;
      renders =
        changes:
        (builtins.tryEval
          (mkTestLab (lib.recursiveUpdate variants.auth { overrides = changes; }))
          .nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "auth" [
      (is (
        !(renders {
          auth = {
            provider = "oidc";
            oidcIssuer = "";
          };
        })
        && renders {
          auth = {
            provider = "oidc";
            oidcIssuer = "https://accounts.example.com";
          };
        }
      ) "an OIDC login needs its issuer URL")
      (is (
        lib.elem {
          type = "ExtensionRef";
          extensionRef = {
            group = "traefik.io";
            kind = "Middleware";
            name = "nixlab-auth";
          };
        } (rule "private").filters
        && !(lib.any (f: (f.extensionRef.name or "") == "nixlab-auth") ((rule "public").filters or [ ]))
      ) "the protected app's route goes through the login, the other's doesn't")
      (is (
        let
          e =
            (mkTestLab (
              lib.recursiveUpdate variants.auth {
                overrides.apps.vaultwarden = {
                  enable = true;
                  nixosImage = true;
                  auth = true;
                  # (VPN-only by default, which the login can't be in front of.)
                  exposure = "lan";
                };
              }
            )).nixidyEnv.config;
          route = lib.findFirst (o: o.kind == "HTTPRoute") null e.applications.vaultwarden.objects;
        in
        lib.any (f: f.type == "ExtensionRef") (lib.head route.spec.rules).filters
      ) "apps.<name>.auth puts the login in front of a catalog app")
      (is (
        (obj "private" "Middleware").metadata.namespace == "private"
        &&
          (obj "private" "Middleware").spec.forwardAuth.address
          == "http://oauth2-proxy.auth.svc.cluster.local/"
      ) "its middleware, in its namespace, asks oauth2-proxy")
      (is (
        proxyEnv.OAUTH2_PROXY_PROVIDER == "github"
        && proxyEnv.OAUTH2_PROXY_REDIRECT_URL == "https://login.yourdomain.example.com/oauth2/callback"
        && proxyEnv.OAUTH2_PROXY_COOKIE_DOMAINS == ".yourdomain.example.com"
      ) "oauth2-proxy at login.<domain>, one session for every app")
      (is (
        !(proxyEnv ? OAUTH2_PROXY_EMAIL_DOMAINS)
        && proxyEnv.OAUTH2_PROXY_AUTHENTICATED_EMAILS_FILE == "/etc/oauth2-proxy/emails"
      ) "only the allowed emails get in (an email domain \"*\" would let every account in)")
      (is (
        !(obj "private" "Middleware").spec.forwardAuth.trustForwardHeader
      ) "the login trusts Traefik's X-Forwarded-* headers, not the client's")
      (is (
        proxyEnv.OAUTH2_PROXY_CLIENT_SECRET == {
          secretKeyRef = {
            name = "oauth2-proxy";
            key = "client-secret";
          };
        }
        && (obj "oauth2-proxy" "ConfigMap").data.emails == "alice@example.com\n"
      ) "its credentials from a Secret; only the allowed emails")
      (is traefik.providers.kubernetesCRD.enabled "Traefik reads the middlewares")
      (is (
        !(labs.default.nixidyEnv.config.applications ? oauth2-proxy)
      ) "without auth apps: nothing of it")
      (is (
        let
          inherit (rule "private") filters;
        in
        (lib.head filters).extensionRef.name == "nixlab-lan-private"
        && (lib.last filters).extensionRef.name == "nixlab-auth"
      ) "a lan app's allow-list comes before its login (outsiders get 403, not a login page)")
      (is (
        let
          login =
            changes:
            (lib.findFirst (o: o.kind == "HTTPRoute") null
              (mkTestLab (lib.recursiveUpdate variants.auth changes))
              .nixidyEnv.config.applications.oauth2-proxy.objects
            ).metadata.annotations."nixlab.dev/exposure";
        in
        (obj "oauth2-proxy" "HTTPRoute").metadata.annotations."nixlab.dev/exposure" == "lan"
        &&
          login {
            extraAppModules = variants.auth.extraAppModules ++ [
              (
                { nixlab, ... }:
                nixlab.webApp {
                  name = "shared";
                  image = "docker.io/traefik/whoami:v1.11.0";
                  port = 80;
                  auth = true;
                  exposure = "public";
                }
              )
            ];
          } == "public"
      ) "the login (login.<domain>) is lan while every protected app is, public once one is public")
    ];

}
