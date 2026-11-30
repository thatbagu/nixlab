{
  meta = {
    category = "Security";
    description = "Password manager, compatible with the Bitwarden apps.";
    homepage = "https://github.com/dani-garcia/vaultwarden";
    health = "/alive";
    # Only your VPN users reach it, through the VPN (apps.vaultwarden.exposure
    # to change it): a password vault isn't for every device on the LAN.
    exposure = "vpn";
    # Single sign-on (sso.enable): "Use single sign-on" on the login page.
    # The vault's master password is still asked for (it encrypts it).
    sso.redirectPaths = [ "/identity/connect/oidc-signin" ];
  };
  native = {
    port = 8222;
    state = {
      "/var/lib/vaultwarden" = "1Gi";
    };
    nixos =
      app:
      let
        sso = app.sso or null;
      in
      {
        services.vaultwarden = {
          enable = true;
          config = {
            DOMAIN = "https://${app.host}";
            # The gateway may be on another node (the firewall still keeps the
            # port to it).
            ROCKET_ADDRESS = "0.0.0.0";
            ROCKET_PORT = 8222;
            # No sign-ups: anyone who finds the page could otherwise make
            # an account. For your first one: apps.vaultwarden.native
            # .services.vaultwarden.config.SIGNUPS_ALLOWED = true, push, sign
            # up, then remove it.
            SIGNUPS_ALLOWED = false;
          }
          // (
            if sso == null then
              { }
            else
              {
                # Signing in through SSO; new accounts still follow
                # signups. Vaultwarden reads any setting from <NAME>_FILE.
                SSO_ENABLED = true;
                SSO_AUTHORITY = sso.issuer;
                SSO_CLIENT_ID = sso.clientId;
                SSO_CLIENT_SECRET_FILE = "/run/credentials/vaultwarden.service/client-secret";
              }
          );
        };
      }
      // (
        if sso == null then
          { }
        else
          { systemd.services.vaultwarden.serviceConfig.LoadCredential = "client-secret:${sso.secretFile}"; }
      );
  };
}
