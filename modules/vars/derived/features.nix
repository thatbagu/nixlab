# Built-in optional features nixlab derives: single sign-on (Dex) and the
# feature switches (vars.features.*). Split from the old
# modules/vars/derived.nix (see default.nix).
{
  lib,
  config,
  nixlab,
  ...
}:

let
  common = import ./common.nix { inherit lib config nixlab; };
  inherit (common)
    value
    function
    bool
    str
    strs
    types
    names
    d
    withoutNulls
    appOn
    ;
in
{
  options._nixlab.derived = {
    # Single sign-on: Dex as the OIDC provider at https://auth.<domain>,
    # inside the VPN pod. VPN users are signed in by their VPN address (Caddy
    # vouches for them); apps register as clients.
    ssoProvider = str "The lab's identity provider (core/sso/): sso.provider, \"dex\" today.";
    sso = {
      host = str "Dex's host.";
      issuer = function types.str "The OIDC issuer for a client, by its id: Dex and Authelia give the same URL for every client; a provider whose issuer is per-client (Kanidm's) doesn't.";
      clients = value (types.listOf types.raw) "Extra OIDC clients for your apps: [ { id; name ? id; redirectURIs; public ? false; namespace ? id; } ]. A client that isn't public gets a generated secret.";
      identityOf = function (types.functionTo types.str) "The identity a VPN user signs in as (wireguardUsers.<name>.ssoUser, default their name): what the VPN's Caddy vouches for to Dex.";
      reservedUsers = strs "Local admin accounts apps make (Nextcloud's, Forgejo's): no VPN user's identity.";
      valueName = function types.str "A confidential client's secret: one generated value, in the Secret sso-<id> (key client-secret) in the client's namespace, for the app, and in dex-client-<id> (key client-secret; in wireguard-secrets, key secretKey, in labs from before) for Dex, which reads it from its environment (secretEnv).";
      secretName = function types.str "The client's Secret.";
      secretKey = function types.str "Its key in wireguard-secrets (labs from before: new clients get dex-client-<id>).";
      secretEnv = function types.str "Dex's environment variable for it.";
      requireMfa = bool "sso.requireMfa, passed through: Kanidm only, whether it requires a second factor to sign in.";
    };
    # Built-in optional apps. The core platform works without them.
    features = {
      sso = bool "Single sign-on (OIDC, Dex) with zero-click login over the VPN.";
      signalProxy = bool "The catalog's Signal proxy, which the platform wires in (DNS records, the edge proxy, Secrets). It needs a public certificate and DNS: Cloudflare only.";
      telegramProxy = bool "The catalog's fake-TLS MTProto (Telegram) proxy on port 443, behind the edge proxy.";
      statusPage = bool "A status page with a monitor per app (Gatus), at status.<domain>.";
    };
  };

  config._nixlab.derived = {
    ssoProvider = config.sso.provider;
    sso = {
      host = "auth.${config.domain}";
      # The selected provider's own shape (core/sso/'s contract.nix issuer):
      # Dex's and Authelia's ignore the client id (the same URL for every
      # one); Kanidm's doesn't (one issuer per client).
      issuer =
        clientId: nixlab.interfaces.modules.core-sso.providers.${config.sso.provider}.issuer d clientId;
      clients = withoutNulls config.sso.clients;
      # (u as the modules have it: a setting left unset is absent.)
      identityOf =
        name: u:
        let
          id = u.ssoUser or null;
        in
        if id == null then name else id;
      reservedUsers = [
        "admin"
        "nixlab"
      ];
      valueName = id: "sso_${names.snake id}_client_secret";
      secretName = id: "sso-${id}";
      secretKey = id: "sso-${id}-client-secret";
      secretEnv = id: "SSO_${names.envName id}_CLIENT_SECRET";
      inherit (config.sso) requireMfa;
    };
    features = lib.mapAttrs (_: on: on && d.kube) {
      signalProxy = appOn "signal-proxy" && d.cloudflare;
      telegramProxy = appOn "telegram-proxy";
      statusPage = config.statusPage.enable;
    };
    # features.sso: platform.nix (not Kubernetes only, unlike the rest,
    # above: core/sso/'s capabilities.native, Authelia's, not Dex's).
  };
}
