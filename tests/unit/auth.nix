# Logging in to apps: oauth2-proxy and a forward-auth middleware per app.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  nativeApp,
  refused,
  variants,
  whoamiApp,
}:

{
  # Logging in to apps: oauth2-proxy and a forward-auth middleware per app.
  auth =
    let
      # net (nixlab.net, at its real call sites): tests/ aren't scanned by
      # no-cross-imports, so this is the direct import.
      net = import ../../lib/network/net.nix { inherit lib; };
      env = labs.auth.nixidyEnv.config;
      obj = app: kind: lib.findFirst (o: o.kind == kind) null env.applications.${app}.objects;
      rule = app: lib.head (obj app "HTTPRoute").spec.rules;
      proxyEnv = lib.listToAttrs (
        map (
          e: lib.nameValuePair e.name (e.value or e.valueFrom)
        ) (lib.head (obj "oauth2-proxy" "Deployment").spec.template.spec.containers).env
      );
      traefik = env.applications.traefik.helm.releases.traefik.values;
      rendersWith = changes: !(refused (lib.recursiveUpdate variants.auth { overrides = changes; }));

      # Without Kubernetes: a native app behind the login, one without.
      nativeLab =
        changes:
        mkTestLab (
          lib.recursiveUpdate {
            overrides = {
              kubernetes.enable = false;
              nodes.tmaster.address = "192.168.1.10";
              auth.allowedEmails = [ "alice@example.com" ];
            };
            extraAppModules = [
              (
                { lib, nixlab, ... }:
                lib.mkMerge [
                  (nativeApp nixlab "private" 8080 { auth = true; })
                  (nativeApp nixlab "public" 8081 { })
                ]
              )
            ];
          } changes
        );
      native = nativeLab { };
      nm = master native;
      site = host: nm.services.caddy.virtualHosts."${host}.yourdomain.example.com".extraConfig;
      failing = cfg: map (a: a.message) (lib.filter (a: !a.assertion) cfg.assertions);
    in
    expect "auth" [
      (is (
        !(rendersWith {
          auth = {
            provider = "oidc";
            oidcIssuer = "";
          };
        })
        && rendersWith {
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
          (obj "private" "Middleware").spec.forwardAuth.address == net.serviceUrl {
            name = "oauth2-proxy";
            namespace = "auth";
            path = "/";
          }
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
                whoamiApp nixlab "shared" {
                  auth = true;
                  exposure = "public";
                }
              )
            ];
          } == "public"
      ) "the login (login.<domain>) is lan while every protected app is, public once one is public")

      # Natively.
      (is (
        lib.hasInfix "forward_auth 127.0.0.1:4180 {" (site "private")
        && !(lib.hasInfix "forward_auth" (site "public"))
        && lib.hasInfix "reverse_proxy 127.0.0.1:4180" (site "login")
      ) "natively Caddy asks the login before the protected app only; the login has a site of its own")
      (is
        (
          nm.services.oauth2-proxy.enable
          && nm.services.oauth2-proxy.email.addresses == "alice@example.com\n"
          && nm.services.oauth2-proxy.email.domains == [ ]
          && nm.services.oauth2-proxy.provider == "github"
          && nm.services.oauth2-proxy.cookie.domain == ".yourdomain.example.com"
          && nm.services.oauth2-proxy.extraConfig.whitelist-domain == ".yourdomain.example.com"
          && nm.services.oauth2-proxy.upstream == [ "static://202" ]
          && nm.services.oauth2-proxy.httpAddress == "http://127.0.0.1:4180"
        )
        "natively oauth2-proxy on the gateway's node, as on Kubernetes: one session for every app, only the allowed emails"
      )
      (is (
        nm.sops.secrets.nixlab-oauth2-proxy-client-secret.key == "stringData/client-secret"
        && lib.hasSuffix "/auth/oauth2-proxy.yaml" (
          toString nm.sops.secrets.nixlab-oauth2-proxy-cookie-secret.sopsFile
        )
        && lib.hasInfix "OAUTH2_PROXY_CLIENT_SECRET=" nm.sops.templates."nixlab-oauth2-proxy.env".content
        && lib.elem {
          file = "auth/oauth2-proxy";
          keys = [
            "client-id"
            "client-secret"
            "cookie-secret"
          ];
        } (map (x: { inherit (x) file keys; }) native.nixidyEnv.config.nixlab.secrets.declared)
      ) "natively its credentials from the same Secret, declared for nixlab secrets")
      (is (
        failing nm == [ ]
        && lib.any (lib.hasInfix "auth.allowedEmails is empty") (
          failing (
            master (nativeLab {
              overrides.auth.allowedEmails = [ ];
            })
          )
        )
        && lib.any (lib.hasInfix "needs auth.oidcIssuer") (
          failing (
            master (nativeLab {
              overrides.auth.provider = "oidc";
            })
          )
        )
      ) "natively, as on Kubernetes: nobody allowed, or OIDC without its issuer, is refused")
      (is (refused {
        overrides = {
          kubernetes.enable = false;
          vpn.enable = true;
        };
        extraAppModules = [
          (
            { nixlab, ... }:
            nativeApp nixlab "vpnonly" 8080 {
              auth = true;
              exposure = "vpn";
            }
          )
        ];
      }) "a VPN-only native app can't be behind the login (it doesn't go through it)")
      (is (
        !(master labs.no-kubernetes).services.oauth2-proxy.enable
      ) "natively without auth apps: no login")
    ];

}
