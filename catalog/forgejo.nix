{ lib, ... }:

{
  meta = {
    category = "Development";
    description = "Git hosting (Forgejo), with pull mirrors of other repositories if you list them.";
    homepage = "https://forgejo.org";
    health = "/api/healthz";
    exposure = "lan";
    # Single sign-on (sso.enable): a login source "VPN" (forgejo-sso), and
    # VPN users get an account when they first sign in through it.
    sso.redirectPaths = [ "/user/oauth2/VPN/callback" ];
  };
  settings = {
    mirrors = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "https://github.com/thatbagu/nixlab" ];
      description = ''Repositories to keep mirrored, as clone URLs. They're owned by the account "nixlab", whose password is in /var/lib/forgejo/nixlab-admin-password.'';
    };
  };
  native = {
    port = 3000;
    state = {
      "/var/lib/forgejo" = "10Gi";
    };
    nixos =
      app:
      let
        sso = app.sso or null;
      in
      {
        services.forgejo = {
          enable = true;
          lfs.enable = true;
          settings = {
            server = {
              DOMAIN = app.host;
              ROOT_URL = "https://${app.host}/";
              # The gateway may be on another node (the firewall still keeps
              # the port to it).
              HTTP_ADDR = "0.0.0.0";
              HTTP_PORT = 3000;
              # Git over HTTPS only: SSH would need its own port and route.
              DISABLE_SSH = true;
            };
            # No sign-ups (the nixlab account, an admin, makes accounts);
            # with single sign-on, VPN users still get one through it (only
            # through it). To open them: apps.forgejo.native.services.forgejo
            # .settings.service, both false.
            service = {
              DISABLE_REGISTRATION = sso == null;
              ALLOW_ONLY_EXTERNAL_REGISTRATION = sso != null;
            };
            session.COOKIE_SECURE = true;
          }
          // (
            if sso == null then
              { }
            else
              {
                # Accounts named after the VPN user (Dex's preferred_username);
                # an existing account of that name has to sign in with its
                # password once to link (Forgejo's default), so a VPN user can't
                # take over the nixlab admin account by its name.
                oauth2_client = {
                  ENABLE_AUTO_REGISTRATION = true;
                  USERNAME = "nickname";
                  ACCOUNT_LINKING = "login";
                  OPENID_CONNECT_SCOPES = "openid profile email";
                };
              }
          );
        };
      };
    # The mirrors: each missing one created through Forgejo's API, owned by
    # the account "nixlab" (an admin, made here with a random password).
    # Forgejo keeps them in sync itself. Hourly, never failing: without the
    # internet it tries again next time (on Kubernetes, a failing unit would
    # restart the app).
    extra =
      app:
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        cfg = config.services.forgejo;
        inherit (app) mirrors;
        sso = app.sso or null;
        forgejo = lib.getExe cfg.package;
        api = "http://127.0.0.1:3000/api/v1";
      in
      {
        systemd.services.forgejo-mirrors = lib.mkIf (mirrors != [ ]) {
          description = "Create Forgejo's pull mirrors";
          after = [ "forgejo.service" ];
          path = [
            cfg.package
            pkgs.curl
            pkgs.jq
            pkgs.coreutils
          ];
          environment = {
            USER = cfg.user;
            HOME = cfg.stateDir;
            FORGEJO_WORK_DIR = cfg.stateDir;
            FORGEJO_CUSTOM = cfg.customDir;
          };
          serviceConfig = {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
          };
          script = ''
            set -u
            for _ in $(seq 60); do curl -sf ${api}/version >/dev/null && break; sleep 5; done
            curl -sf ${api}/version >/dev/null || { echo "Forgejo isn't up yet"; exit 0; }

            pwfile=${cfg.stateDir}/nixlab-admin-password
            if [ ! -s "$pwfile" ]; then
              (umask 077; head -c 24 /dev/urandom | base64 | tr -d '/+=' > "$pwfile")
            fi
            if ! ${forgejo} admin user list --admin | grep -qw nixlab; then
              ${forgejo} admin user create --admin --username nixlab --email nixlab@localhost \
                --password "$(cat "$pwfile")" --must-change-password=false || { echo "Couldn't create the nixlab account"; exit 0; }
            fi
            name="mirrors-$(date +%s)"
            token=$(${forgejo} admin user generate-access-token --username nixlab \
              --token-name "$name" --scopes write:repository,read:user --raw) || { echo "No token"; exit 0; }

            for url in ${lib.escapeShellArgs mirrors}; do
              repo=$(basename "$url" .git)
              if curl -sf -H "Authorization: token $token" ${api}/repos/nixlab/"$repo" >/dev/null; then
                continue
              fi
              echo "Mirroring $url as nixlab/$repo"
              jq -n --arg url "$url" --arg repo "$repo" \
                '{clone_addr: $url, repo_name: $repo, repo_owner: "nixlab", mirror: true, mirror_interval: "8h0m0s", service: "git"}' \
                | curl -sf -X POST -H "Authorization: token $token" -H "Content-Type: application/json" \
                    -d @- ${api}/repos/migrate >/dev/null \
                || echo "Couldn't mirror $url yet (no internet?): next hour"
            done
            # Tokens are made per run: keep only this one (token management
            # takes the account's password).
            pw=$(cat "$pwfile")
            curl -sf -u "nixlab:$pw" ${api}/users/nixlab/tokens \
              | jq -r '.[] | select(.name | startswith("mirrors-")) | .name' \
              | while read -r old; do
                  [ "$old" = "$name" ] || curl -sf -X DELETE -u "nixlab:$pw" ${api}/users/nixlab/tokens/"$old" >/dev/null || true
                done
            exit 0
          '';
        };
        # Single sign-on: the login source "VPN" against Dex, added or
        # updated at every start (Forgejo has no setting for it), with the
        # client secret from its credential file. Never failing, like the
        # mirrors: Forgejo still works without it.
        systemd.services.forgejo-sso = lib.mkIf (sso != null) {
          description = "Set up Forgejo's single sign-on";
          after = [ "forgejo.service" ];
          wantedBy = [ "multi-user.target" ];
          path = [
            cfg.package
            pkgs.curl
            pkgs.gawk
            pkgs.coreutils
          ];
          environment = {
            USER = cfg.user;
            HOME = cfg.stateDir;
            FORGEJO_WORK_DIR = cfg.stateDir;
            FORGEJO_CUSTOM = cfg.customDir;
          };
          serviceConfig = {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
            LoadCredential = "client-secret:${sso.secretFile}";
          };
          script = ''
            set -u
            for _ in $(seq 60); do curl -sf ${api}/version >/dev/null && break; sleep 5; done
            curl -sf ${api}/version >/dev/null || { echo "Forgejo isn't up: no single sign-on until its next start"; exit 0; }
            secret=$(cat "$CREDENTIALS_DIRECTORY/client-secret")
            set -- --name VPN --provider openidConnect --key ${lib.escapeShellArg sso.clientId} \
              --secret "$secret" \
              --auto-discover-url ${lib.escapeShellArg "${sso.issuer}/.well-known/openid-configuration"} \
              --scopes openid --scopes profile --scopes email
            id=$(${forgejo} admin auth list | awk '$2 == "VPN" { print $1 }')
            if [ -n "$id" ]; then
              ${forgejo} admin auth update-oauth --id "$id" "$@" || echo "Couldn't update the VPN login source"
            else
              ${forgejo} admin auth add-oauth "$@" || echo "Couldn't add the VPN login source"
            fi
            exit 0
          '';
        };
        systemd.timers.forgejo-mirrors = lib.mkIf (mirrors != [ ]) {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "2min";
            OnUnitActiveSec = "1h";
          };
        };
      };
  };
}
