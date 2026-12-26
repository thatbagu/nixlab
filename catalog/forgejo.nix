# { lib, images, ... }: both the NixOS module (natively) and the official
# forgejo-helm chart (on Kubernetes), with SQLite on both sides (not the
# chart's bundled Postgres/Valkey: it has none by default, and SQLite is
# its own default too).
{ lib, images, ... }:

let
  port = 3000;
  # The same release as natively (nixpkgs' forgejo-lts, services.forgejo
  # .package): its SQLite database isn't safe to open with an older
  # Forgejo once a newer one has migrated it (parity checks this stays
  # true). Read from its image's tag (pins/default.nix images.forgejo: the
  # chart's main image and this entry's sidecar, both "-rootless"), which
  # follows nixpkgs (`version` below): `nix run .#fix` moves it with
  # forgejo-lts, Renovate doesn't.
  forgejoVersion = lib.removeSuffix "-rootless" (
    lib.pipe images.forgejo [
      (lib.splitString "@")
      lib.head
      (lib.splitString ":")
      lib.last
    ]
  );
  # Its data: repositories and its SQLite database. Natively
  # /var/lib/forgejo (the NixOS module's own layout: its database at
  # data/forgejo.db, its repositories at repositories/); the chart's /data
  # is Forgejo's own work directory the same way, so its database and
  # repository settings below (database.PATH, repository.ROOT) put them at
  # the same relative paths there: no conversion needed; one directory, one
  # restic repository. (Named as its volume was before volumes had names:
  # its claim and backups keep theirs.)
  data = {
    size = "10Gi";
    native = "/var/lib/forgejo";
    kubernetes = "/data";
  };
  # The admin account every mirror is owned by, "nixlab" (not a login for
  # people: SSO users get their own, named after them). Its password is
  # generated (secrets.admin-account below), made with `forgejo admin user
  # create` at every start (idempotent: an existing one is left alone),
  # same on both sides.
  adminUser = "nixlab";
  # Ensures the "nixlab" admin exists, with the generated password.
  # Natively run after forgejo.service is up (not blocking it); on
  # Kubernetes the same, in a sidecar next to the main container (both read
  # and write the same SQLite file forgejo itself has open: the CLI and the
  # server already do this together, as this unit already does natively).
  adminScript =
    { forgejo, passwordFile }:
    ''
      admins=$(${forgejo} admin user list --admin)
      if ! printf '%s\n' "$admins" | grep -qw ${adminUser}; then
        ${forgejo} admin user create --admin --username ${adminUser} --email ${adminUser}@localhost \
          --password "$(cat ${passwordFile})" --must-change-password=false
      fi
    '';
  # The mirrors: each missing one created through Forgejo's own API, owned
  # by "nixlab" (an admin). Forgejo keeps them in sync itself, hourly.
  mirrorsScript =
    {
      forgejo,
      api,
      passwordFile,
      mirrors,
    }:
    lib.optionalString (mirrors != [ ]) ''
      name="mirrors-$(date +%s)"
      token=$(${forgejo} admin user generate-access-token --username ${adminUser} \
        --token-name "$name" --scopes write:repository,read:user --raw)

      for url in ${lib.escapeShellArgs mirrors}; do
        repo=$(basename "$url" .git)
        if curl -sf -H "Authorization: token $token" ${api}/repos/${adminUser}/"$repo" >/dev/null; then
          continue
        fi
        echo "Mirroring $url as ${adminUser}/$repo"
        jq -n --arg url "$url" --arg repo "$repo" \
          '{clone_addr: $url, repo_name: $repo, repo_owner: "${adminUser}", mirror: true, mirror_interval: "8h0m0s", service: "git"}' \
          | curl -sf -X POST -H "Authorization: token $token" -H "Content-Type: application/json" \
              -d @- ${api}/repos/migrate >/dev/null \
          || echo "Couldn't mirror $url yet (no internet?): next hour"
      done
      # Tokens are made per run: keep only this one (token management
      # takes the account's password).
      pw=$(cat ${passwordFile})
      curl -sf -u "${adminUser}:$pw" ${api}/users/${adminUser}/tokens \
        | jq -r '.[] | select(.name | startswith("mirrors-")) | .name' \
        | while read -r old; do
            [ "$old" = "$name" ] || curl -sf -X DELETE -u "${adminUser}:$pw" ${api}/users/${adminUser}/tokens/"$old" >/dev/null
          done
    '';
  # Single sign-on: the login source "VPN" against Dex, added or updated
  # (never failing the rest: Forgejo works without it).
  ssoScript =
    {
      forgejo,
      sso,
      secretFile,
    }:
    ''
      secret=$(cat ${secretFile})
      set -- --name VPN --provider openidConnect --key ${lib.escapeShellArg sso.clientId} \
        --secret "$secret" \
        --auto-discover-url ${lib.escapeShellArg "${sso.issuer}/.well-known/openid-configuration"} \
        --scopes openid --scopes profile --scopes email
      id=$(${forgejo} admin auth list | awk '$2 == "VPN" { print $1 }')
      if [ -n "$id" ]; then
        ${forgejo} admin auth update-oauth --id "$id" "$@"
      else
        ${forgejo} admin auth add-oauth "$@"
      fi
    '';
  # The Secret <app>-<secret> nixlab's secrets make (docs/adding-charts.md):
  # a chart reads it itself, and this entry's own sidecar the same way.
  secretName = secret: "forgejo-${secret}";
  secretDir = secret: "/nixlab/secrets/${secret}";
in
{
  # nixpkgs' forgejo-lts is the source of truth: the image's tag is its
  # version + "-rootless" (set by `nix run .#fix`, never bumped by Renovate).
  version = {
    follows = "nixpkgs";
    package = "forgejo-lts";
    tagSuffix = "-rootless";
  };
  meta = {
    category = "Development";
    title = "Forgejo";
    icon = "forgejo";
    description = "Git hosting (Forgejo), with pull mirrors of other repositories if you list them.";
    homepage = "https://forgejo.org";
    health = "/api/healthz";
    exposure = "lan";
    # Full runtime switching: native + Kubernetes (its chart), handover and
    # parity, both below (docs/catalog-entries.md, "Catalog tiers").
    tier = "popular";
    # Single sign-on (sso.enable): a login source "VPN" (forgejo-sso), and
    # VPN users get an account when they first sign in through it.
    sso.redirectPaths = [ "/user/oauth2/VPN/callback" ];
  };
  # The account "nixlab"'s password (the mirrors', and SQL CLI admin's):
  # generated (the Secret forgejo-admin-account, the value
  # forgejo_admin_account_password).
  secrets.admin-account.password.generate = 24;
  settings = {
    mirrors = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "https://github.com/nixlab-sh/nixlab" ];
      description = ''Repositories to keep mirrored, as clone URLs. They're owned by the account "nixlab", whose password is `nixlab secrets get forgejo_admin_account_password`.'';
    };
  };
  # Its data.
  volumes.var-lib-forgejo = data;
  native = {
    inherit port;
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
    # The admin account (above) and the mirrors: each missing one created
    # through Forgejo's API, owned by "nixlab". Both units start once
    # Forgejo is ready (it's Type=notify: systemd starts them when it says
    # it's serving), and fail when their own work does; only a mirror that
    # can't be cloned (no internet) is left for the next run.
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
        passwordFile = ''"$CREDENTIALS_DIRECTORY/admin-password"'';
      in
      {
        systemd.services.forgejo-admin = {
          description = "Make Forgejo's \"nixlab\" admin account";
          after = [ "forgejo.service" ];
          requires = [ "forgejo.service" ];
          wantedBy = [ "multi-user.target" ];
          path = [
            cfg.package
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
            LoadCredential = "admin-password:${app.secretFiles.admin-account.password}";
          };
          script = ''
            set -euo pipefail
            ${adminScript { inherit forgejo passwordFile; }}
          '';
        };
        systemd.services.forgejo-mirrors = lib.mkIf (mirrors != [ ]) {
          description = "Create Forgejo's pull mirrors";
          after = [
            "forgejo.service"
            "forgejo-admin.service"
          ];
          requires = [
            "forgejo.service"
            "forgejo-admin.service"
          ];
          wantedBy = [ "multi-user.target" ];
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
            LoadCredential = "admin-password:${app.secretFiles.admin-account.password}";
          };
          script = ''
            set -euo pipefail
            ${mirrorsScript {
              inherit
                forgejo
                api
                mirrors
                passwordFile
                ;
            }}
          '';
        };
        # Single sign-on: added or updated at every start (Forgejo has no
        # setting for it), with the client secret from its credential file.
        # A failure fails this unit, which retries (Forgejo itself keeps
        # running, without the login source).
        systemd.services.forgejo-sso = lib.mkIf (sso != null) {
          description = "Set up Forgejo's single sign-on";
          after = [ "forgejo.service" ];
          requires = [ "forgejo.service" ];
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
            # Adding the login source fetches Dex's discovery document: until
            # Dex answers, it fails, and tries again.
            Restart = "on-failure";
            RestartSec = "30s";
          };
          script = ssoScript {
            inherit forgejo sso;
            secretFile = ''"$CREDENTIALS_DIRECTORY/client-secret"'';
          };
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
  # The official forgejo-helm chart (pins/default.nix), rootless (its own
  # default), with SQLite (its own default too: it has no bundled
  # PostgreSQL or Valkey to turn off). nixlab makes its claim itself
  # (persistence.create = false; persistence.claimName takes it, through
  # catalog/handover/forgejo.nix's claims override).
  #
  # The install page is never open to whoever arrives first: INSTALL_LOCK
  # is always true (the chart's init containers write its config fresh at
  # every start, the same way the NixOS module does, so this is never
  # relied on as a one-time step). The "nixlab" admin account and the
  # mirrors are made the same way as natively (adminScript, mirrorsScript
  # above), from a sidecar next to the main container (extraContainers:
  # the chart has no init container of its own to add to), reading and
  # writing the same database file Forgejo has open, exactly as the native
  # units do (After=forgejo.service, not blocking it). It loops hourly
  # (the mirrors' own refresh), redoing the SSO login source each time too
  # (Forgejo has no setting for it, same as natively).
  kubernetes =
    app:
    let
      sso = app.sso or null;
      inherit (app) mirrors;
      forgejo = "forgejo";
      api = "http://127.0.0.1:${toString port}/api/v1";
      passwordFile = "${secretDir "admin-account"}/password";
      opsScript = ''
        set -u
        export GITEA_WORK_DIR=${data.kubernetes} GITEA_CUSTOM=${data.kubernetes}/gitea
        export GITEA_APP_INI=${data.kubernetes}/gitea/conf/app.ini GITEA_TEMP=/tmp/gitea
        export TMPDIR=/tmp/gitea HOME=${data.kubernetes}/gitea/git
        base=http://127.0.0.1:${toString port}
        while true; do
          if curl -fsS "$base/api/healthz" >/dev/null 2>&1; then
            ${adminScript { inherit forgejo passwordFile; }}
            ${mirrorsScript {
              inherit
                forgejo
                api
                mirrors
                passwordFile
                ;
            }}
            ${lib.optionalString (sso != null) (ssoScript {
              inherit forgejo sso;
              inherit (sso) secretFile;
            })}
          fi
          sleep 3600
        done
      '';
    in
    {
      chart = "forgejo-helm/forgejo";
      service = "forgejo-http";
      inherit port;
      values = {
        fullnameOverride = "forgejo";
        # Not the chart's own default (a newer Forgejo than nixpkgs' this
        # version pins, by itself): the same release natively (above).
        image.tag = forgejoVersion;
        # The chart's own admin bootstrap (gitea.admin.username defaults
        # to "gitea_admin", not empty, so it always tries): off. Its own
        # "nixlab" admin above is the only one (the password it would
        # give this one with no existingSecret is empty).
        gitea.admin.username = "";
        persistence = {
          create = false;
          mount = true;
        };
        podSecurityContext.fsGroup = 1000;
        containerSecurityContext = {
          allowPrivilegeEscalation = false;
          runAsNonRoot = true;
          runAsUser = 1000;
          capabilities.drop = [ "ALL" ];
        };
        gitea.config = {
          server = {
            DOMAIN = app.host;
            ROOT_URL = "https://${app.host}/";
            HTTP_PORT = port;
            DISABLE_SSH = true;
          };
          service = {
            DISABLE_REGISTRATION = sso == null;
            ALLOW_ONLY_EXTERNAL_REGISTRATION = sso != null;
          };
          session.COOKIE_SECURE = true;
          security.INSTALL_LOCK = true;
          # The same relative layout as natively (data above): its
          # database and its repositories under /data, Forgejo's work
          # directory there.
          database.PATH = "${data.kubernetes}/data/forgejo.db";
          repository.ROOT = "${data.kubernetes}/repositories";
          lfs.PATH = "${data.kubernetes}/data/lfs";
        }
        // lib.optionalAttrs (sso != null) {
          oauth2_client = {
            ENABLE_AUTO_REGISTRATION = true;
            USERNAME = "nickname";
            ACCOUNT_LINKING = "login";
            OPENID_CONNECT_SCOPES = "openid profile email";
          };
        };
        extraVolumes = [
          {
            name = "secret-admin-account";
            secret = {
              secretName = secretName "admin-account";
              defaultMode = 256; # 0400
            };
          }
        ]
        ++ lib.optional (sso != null) {
          name = "sso";
          secret = {
            inherit (sso) secretName;
            defaultMode = 256;
          };
        };
        extraContainers = [
          {
            name = "ops";
            image = images.forgejo;
            command = [
              "sh"
              "-c"
              opsScript
            ];
            securityContext = {
              allowPrivilegeEscalation = false;
              runAsNonRoot = true;
              runAsUser = 1000;
              capabilities.drop = [ "ALL" ];
            };
            volumeMounts = [
              {
                name = "data";
                mountPath = data.kubernetes;
              }
              {
                name = "secret-admin-account";
                mountPath = secretDir "admin-account";
                readOnly = true;
              }
            ]
            ++ lib.optional (sso != null) {
              name = "sso";
              mountPath = dirOf sso.secretFile;
              readOnly = true;
            };
          }
        ];
      };
    };
  # Both sides: the same URL and port, no sign-ups (SSO users still get an
  # account through it), the install page never open (natively the NixOS
  # module's own default; on Kubernetes, INSTALL_LOCK set explicitly),
  # cookies only over HTTPS, no SSH route, and the port reached only
  # through the gateway (natively the module doesn't open its own firewall
  # port; on Kubernetes no host port or host network, behind the
  # namespace's isolation).
  parity = {
    native =
      config:
      let
        s = config.services.forgejo.settings;
      in
      {
        disableRegistration = s.service.DISABLE_REGISTRATION;
        installLock = s.security.INSTALL_LOCK or true;
        cookieSecure = s.session.COOKIE_SECURE;
        disableSsh = s.server.DISABLE_SSH;
        # Both sides the same release (forgejoVersion above): a newer one
        # migrates the SQLite database, and an older one then refuses it
        # (a runtime switch back would be one-way). A mismatch here means
        # nixpkgs' forgejo-lts and the chart's pinned image drifted apart.
        inherit (config.services.forgejo.package) version;
        reachedBy =
          if
            !config.networking.firewall.enable || lib.elem port config.networking.firewall.allowedTCPPorts
          then
            "anyone"
          else
            "gateway";
      };
    kubernetes =
      k:
      let
        c = k.args.values.gitea.config;
      in
      {
        disableRegistration = c.service.DISABLE_REGISTRATION;
        installLock = c.security.INSTALL_LOCK;
        cookieSecure = c.session.COOKIE_SECURE;
        disableSsh = c.server.DISABLE_SSH;
        version = k.args.values.image.tag;
        reachedBy = "gateway";
      };
  };
  # Its own image's layout (data above) needs no override. No other widely
  # maintained Forgejo image exists to recognize (Gitea's images are a
  # different project since the fork, not assumed compatible). Its database
  # (data/forgejo.db, SQLite) is a plain file in that one volume: carried
  # with it, no load step of its own.
  import.database = "sqlite";
}
