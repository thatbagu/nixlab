# The platform's web UIs and the login in front of them. Split from the old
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
    raw
    d
    webUiOf
    webUiSpecs
    adminLoginIdentities
    ;
in
{
  options._nixlab.derived = {
    # The platform's web UIs and the internal CA's page, on Kubernetes
    # (modules/k8s/platform/core/web-uis.nix, core/tls/ca-page.nix).
    # Longhorn's, Prometheus' and Alertmanager's have no login of their
    # own: behind nixlab's (adminLogin) on "lan" with single sign-on,
    # otherwise "vpn" for the admin group, never "public" without it.
    webUis = raw "By UI (argocd, longhorn, prometheus, alertmanager, ca): { enable; host; exposure; vpnGroups; login; setting; }: whether it's routed, at which host, its level, the VPN groups it lets in (exposure = \"vpn\"), whether it's behind the login, and where it's set.";
    adminLogin = raw "The login in front of the web UIs without their own (sso.enable): { enable; name; namespace; host; exposure; clientId; emails; sharedAdminIdentities; }: oauth2-proxy at https://admin-login.<domain>, a client of Dex, letting in the admin group's VPN users (by the email single sign-on gives them), never an identity a user outside the admin group shares (sharedAdminIdentities: those, by identity, with the users sharing them).";
  };

  config._nixlab.derived = {
    webUis = lib.mapAttrs webUiOf webUiSpecs;
    adminLogin =
      let
        behind = lib.filter (ui: ui.enable && ui.login) (lib.attrValues d.webUis);
      in
      {
        enable = behind != [ ];
        name = "admin-login";
        # nixlab.webApp's own default (namespace ? name): named once, here,
        # instead of every reader of this value assuming it again
        # (modules/k8s/platform/core/web-uis.nix and the DNS providers'
        # admin-UI logins, net.serviceUrl).
        namespace = "admin-login";
        host = "admin-login.${config.domain}";
        # Whoever reaches a UI behind it must reach it: public as soon as
        # one of them is.
        exposure = if lib.any (ui: ui.exposure == "public") behind then "public" else "lan";
        clientId = "admin-login";
        # The admin group's enabled VPN users, as single sign-on names them
        # (the VPN's Caddy vouches for <ssoUser>@auth.<domain>). Fails
        # closed: an identity any enabled user outside the admin group
        # shares (several devices may sign in as one ssoUser) is left out,
        # or that device would get in as the admin (sharedAdminIdentities
        # warns).
        emails = map (id: "${id}@${d.sso.host}") (
          lib.attrNames (lib.filterAttrs (_: users: lib.all (u: u.admin) users) adminLoginIdentities)
        );
        # Such identities: { <ssoUser> = [ the users sharing it ]; }.
        sharedAdminIdentities = lib.mapAttrs (_: users: map (u: u.name) users) (
          lib.filterAttrs (
            _: users: lib.any (u: u.admin) users && !(lib.all (u: u.admin) users)
          ) adminLoginIdentities
        );
      };

  };
}
