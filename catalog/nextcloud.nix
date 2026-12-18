{ lib, images, ... }:

let
  # nixpkgs' nextcloud33 (native.extra's pkgs.nextcloud33 override below),
  # the chart's image pinned to the same release (parity.version): a newer
  # image migrates its database forward, and an older one then refuses it
  # (docs/catalog-entries.md's Forgejo note: a runtime switch back would be
  # one-way). Read from its image's tag (pins/default.nix images.nextcloud),
  # which follows nixpkgs (`version` below): `nix run .#fix` moves it with
  # nextcloud33, Renovate doesn't.
  nextcloudVersion = lib.removeSuffix "-${flavor}" (
    lib.pipe images.nextcloud [
      (lib.splitString "@")
      lib.head
      (lib.splitString ":")
      lib.last
    ]
  );
  # The chart's own flavor suffix (library/nextcloud's apache tag): kept
  # off the version everywhere else (nixpkgs', parity's) so the two stay
  # comparable.
  flavor = "apache";
in
{
  # nixpkgs' nextcloud33 is the source of truth: the image's tag is its
  # version + "-apache" (set by `nix run .#fix`, never bumped by Renovate).
  version = {
    follows = "nixpkgs";
    package = "nextcloud33";
    tagSuffix = "-${flavor}";
  };
  meta = {
    category = "Files";
    description = "Files, calendar and contacts (Nextcloud), with its PostgreSQL and Redis inside the app. The account \"admin\" is for emergencies (single sign-on signs VPN users in): its password is `nixlab secrets get nextcloud_admin_account_password`.";
    homepage = "https://nextcloud.com";
    # Its page in docs/: signing in, backups, moving from the built-in one.
    guide = "./nextcloud.md";
    health = "/status.php";
    # Only your VPN users reach it, through the VPN (apps.nextcloud.exposure
    # to change it): your files aren't for every device on the LAN.
    exposure = "vpn";
    # Its Kubernetes side is opt-in (apps.nextcloud.kubernetesSide =
    # "chart", below): a NixOS image stays the default and the fallback
    # (apps.nextcloud.nixosImage) until the chart's parity with the native
    # side is proven in real use. move.enable = false (catalog/handover/
    # nextcloud.nix): switching to the chart is a fresh install.
    kubernetesOptIn = true;
    # Single sign-on (sso.enable): "Log in with VPN" on the login page
    # (user_oidc, set up by nextcloud-sso). With and without index.php:
    # Nextcloud links either way.
    # Going back to its database dump (nixlab restore nextcloud --db): the
    # path its dumps are in (restored first, with --as-of), and the request
    # its restore unit acts on at the next start.
    dbRestore = {
      dumps = "/var/lib/nextcloud-dumps";
      request = "/var/lib/nextcloud-dumps/restore";
      # Natively, the units stopped then started for it (on Kubernetes the
      # pod restarts): the restore runs before Nextcloud's setup.
      native = {
        stop = [
          "phpfpm-nextcloud.service"
          "nextcloud-cron.timer"
        ];
        start = [
          "nextcloud-setup.service"
          "nextcloud-restored.service"
          # (The dump's admin password may not be the secret's.)
          "nextcloud-admin-password.service"
          "phpfpm-nextcloud.service"
          "nextcloud-cron.timer"
        ];
      };
    };
    sso.redirectPaths = [
      "/apps/user_oidc/code"
      "/index.php/apps/user_oidc/code"
    ];
  };
  # The admin account's password: generated (the Secret nextcloud-admin-account,
  # the value nextcloud_admin_account_password), its file app.secretFiles.admin-account.password.
  secrets.admin-account.password.generate = 24;
  settings = {
    dataSize = lib.mkOption {
      type = lib.types.str;
      default = "50Gi";
      description = "The size of its files' volume on Kubernetes.";
    };
    kubernetesSide = lib.mkOption {
      type = lib.types.enum [
        "nixosImage"
        "chart"
      ];
      default = "nixosImage";
      description = ''
        Its Kubernetes side, when it runs there: the default, "nixosImage"
        (its NixOS configuration, as every entry without a Kubernetes side
        of its own), or "chart" (the official nextcloud/helm chart,
        opt-in: not proven enough yet to be the default). Switching to the
        chart is a fresh install (move.enable = false): refused while
        Nextcloud has data on the side you're switching from, unless
        apps.nextcloud.fresh = true.
      '';
    };
  };
  # Its data. (Named as its volumes were before volumes had names: their
  # claims and backups keep theirs.) The chart's own layout differs
  # enough (one volume, no local database) that it gets its own list,
  # only when it's the one actually running (app.kubernetesSide takes its
  # default, "nixosImage", everywhere else: the catalog page, a lab that
  # hasn't opted in).
  volumes =
    app:
    if app.runtime == "kubernetes" && (app.kubernetesSide or "nixosImage") == "chart" then
      {
        var-lib-nextcloud = {
          size = app.dataSize;
          kubernetes = "/var/www/html";
        };
      }
    else
      {
        var-lib-nextcloud = {
          size = app.dataSize;
          native = "/var/lib/nextcloud";
        };
        # Backed up as the dumps (nextcloud-dump), not as the live database
        # files, which a backup copies while they change.
        var-lib-postgresql = {
          size = "10Gi";
          native = "/var/lib/postgresql";
          backup = false;
        };
        var-lib-nextcloud-dumps = {
          size = "10Gi";
          native = "/var/lib/nextcloud-dumps";
        };
      };
  native = {
    port = 8380;
    # Its module has no nextcloud.service: PHP-FPM runs Nextcloud (nginx in
    # front, oneshots for setup and cron). What its backup stops and
    # nixlab logs shows.
    unit = "phpfpm-nextcloud";
    # Its database's own units: PostgreSQL manages /var/lib/postgresql
    # itself (no StateDirectory=, ReadWritePaths= or WorkingDirectory= of
    # its own for the takeover's gating to find, lib/native-state.nix
    # handoverUnitsOf), so postgresql-setup's initdb (and postgresql
    # itself) could otherwise run - and create a fresh, empty cluster -
    # before the takeover's classified the volume, which would then see
    # it as data of its own and refuse to restore (CONFLICT).
    handoverUnits = [
      "postgresql-setup"
      "postgresql"
    ];
    nixos =
      app:
      let
        sso = app.sso or null;
      in
      {
        services.nextcloud = {
          enable = true;
          hostName = app.host;
          https = true;
          database.createLocally = true;
          configureRedis = true;
          config = {
            dbtype = "pgsql";
            adminuser = "admin";
            # The generated secret (secrets.admin-account.password), where it runs.
            adminpassFile = app.secretFiles.admin-account.password;
          };
          settings = {
            overwriteprotocol = "https";
            "overwrite.cli.url" = "https://${app.host}";
            # The gateway or the VPN's Caddy in front: the client's address
            # is theirs to say (X-Forwarded-For).
            trusted_proxies = app.proxies or [ ];
            # Heavy background jobs at night (from 01:00 UTC).
            maintenance_window_start = 1;
          }
          // (
            if sso == null then
              { }
            else
              {
                # Dex answers at a private address (the VPN's Service), which
                # Nextcloud refuses to call otherwise.
                allow_local_remote_servers = true;
              }
          );
        };
        # A cache: nothing to keep.
        services.redis.servers.nextcloud.save = [ ];
        # The gateway may be on another node (the firewall still keeps the
        # port to it).
        services.nginx.virtualHosts.${app.host}.listen = [
          {
            addr = "0.0.0.0";
            port = 8380;
          }
        ];
      };
    extra =
      app:
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        cfg = config.services.nextcloud;
        sso = app.sso or null;
        occ = lib.getExe cfg.occ;
        pg = config.services.postgresql.package;
        db = cfg.config.dbname;
      in
      # Only with the service on (as catalog/jellyfin.nix, catalog/
      # vaultwarden.nix and catalog/uptime-kuma.nix's own native.extra):
      # apps.nextcloud.native can turn it off, and the generic VM test
      # (tests/generate/catalog.nix) forces services.nextcloud.enable off
      # on the system it builds for Kubernetes while still importing this
      # module (the native module list stays imported either way) - its
      # own admin-password unit read config.services.nginx and
      # phpfpm.pools.nextcloud, which only nextcloud's own module fills in
      # while it's enabled.
      lib.mkIf cfg.enable {
        # Pinned (over the module's default for the system's stateVersion,
        # under yours): Nextcloud upgrades one major version at a time.
        services.nextcloud.package = lib.mkOverride 900 pkgs.nextcloud33;
        services.nextcloud.extraApps = lib.mkIf (sso != null) {
          inherit (cfg.package.packages.apps) user_oidc;
        };
        # With the internal CA, the bundle that trusts Dex's certificate too
        # (over the module's own, the system's).
        services.nextcloud.settings.default_certificates_bundle_path = lib.mkIf (
          sso != null && sso.caFile or null != null
        ) (lib.mkOverride 90 sso.caFile);

        # The module's update-db checks that Nextcloud is installed without
        # the config directory (unlike its cron), so Nextcloud looked in its
        # read-only package and logged "Cannot write into config directory!"
        # at every start.
        systemd.services.nextcloud-update-db.environment.NEXTCLOUD_CONFIG_DIR = "${cfg.datadir}/config";

        # nextcloud-occ for root in a NixOS image (kubectl exec): the
        # module's wrapper needs $USER (kubectl exec sets none) and then sudo
        # or runuser, which the pod can't use (no setuid wrappers, PAM). As
        # the user nextcloud, it runs occ directly.
        environment.systemPackages = lib.mkIf config.boot.isContainer [
          (lib.hiPrio (
            pkgs.writeShellScriptBin "nextcloud-occ" ''
              if [ "$(${pkgs.coreutils}/bin/id -u)" = 0 ]; then
                exec ${pkgs.util-linux}/bin/setpriv --reuid=nextcloud --regid=nextcloud --init-groups \
                  ${pkgs.coreutils}/bin/env USER=nextcloud HOME=${cfg.home} ${occ} "$@"
              fi
              USER=''${USER:-$(${pkgs.coreutils}/bin/id -un)} exec ${occ} "$@"
            ''
          ))
        ];

        # The admin password is the secret's (adminpassFile), which setup
        # only reads when it installs Nextcloud: at every start after it,
        # an admin password that isn't the secret's (an install from
        # before, which made its own; a restored dump; a new value) is set
        # to it, so `nixlab secrets get nextcloud_admin_account_password` is always
        # the one. Checked with Nextcloud's own user manager (no login
        # attempt logged); a check that can't run sets it anyway. The
        # password is never on a command line or in the journal. Again
        # when PHP-FPM restarts (natively, a new value restarts it).
        systemd.services.nextcloud-admin-password = {
          description = "Keep Nextcloud's admin password the secret's";
          after = [ "nextcloud-setup.service" ];
          requires = [ "nextcloud-setup.service" ];
          before = [ "phpfpm-nextcloud.service" ];
          partOf = [ "phpfpm-nextcloud.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = "nextcloud";
            Group = "nextcloud";
            LoadCredential = "admin-password:${cfg.config.adminpassFile}";
          };
          script =
            let
              user = cfg.config.adminuser;
              php = lib.getExe config.services.phpfpm.pools.nextcloud.phpPackage;
              webroot = config.services.nginx.virtualHosts.${cfg.hostName}.root;
              # Exits 0 when it's the password, 1 when it isn't.
              check = pkgs.writeText "nextcloud-admin-password-check.php" ''
                <?php
                require_once getcwd() . '/lib/base.php';
                $pass = rtrim(file_get_contents(getenv('CREDENTIALS_DIRECTORY') . '/admin-password'), "\n");
                $users = \OCP\Server::get(\OCP\IUserManager::class);
                $ok = method_exists($users, 'checkPasswordNoLogging')
                  ? $users->checkPasswordNoLogging(${builtins.toJSON user}, $pass)
                  : $users->checkPassword(${builtins.toJSON user}, $pass);
                exit($ok === false ? 1 : 0);
              '';
            in
            ''
              set -u
              if (cd ${webroot} && NEXTCLOUD_CONFIG_DIR=${cfg.datadir}/config ${php} -f ${check}) >/dev/null 2>&1; then
                echo "The admin password is the secret's"
              else
                echo "Setting the admin password to the secret's (nextcloud_admin_account_password)"
                OC_PASS="$(<"$CREDENTIALS_DIRECTORY/admin-password")" USER=nextcloud \
                  ${occ} user:resetpassword --password-from-env ${lib.escapeShellArg user}
              fi
              # The password installs from before made themselves: no
              # longer the one.
              rm -f /var/lib/nextcloud/admin-password || true
            '';
        };

        # The database's dump, for backups: the live files change while
        # they're copied. Hourly, the latest one kept (backups keep the
        # history), written whole before it replaces the last. Next to it,
        # the database's id (kept in it too): which database the dumps are
        # of.
        systemd.services.nextcloud-dump = {
          description = "Dump Nextcloud's database";
          after = [ "postgresql.target" ];
          path = [ pg ];
          serviceConfig = {
            Type = "oneshot";
            # A local dump takes minutes; one still going after an hour
            # (when the next is due) is stopped.
            TimeoutStartSec = "1h";
            User = "postgres";
            Group = "postgres";
            StateDirectory = "nextcloud-dumps";
            StateDirectoryMode = "0700";
          };
          script = ''
            set -eu
            d=/var/lib/nextcloud-dumps
            psql -q -d ${db} -c "create table if not exists nixlab_database_id (id text not null)"
            psql -q -d ${db} -c "insert into nixlab_database_id select md5(random()::text || clock_timestamp()::text) where not exists (select 1 from nixlab_database_id)"
            id=$(psql -tA -d ${db} -c "select id from nixlab_database_id limit 1")
            pg_dump --format=custom ${db} > "$d/nextcloud.dump.tmp"
            mv "$d/nextcloud.dump.tmp" "$d/nextcloud.dump"
            printf '%s\n' "$id" > "$d/database-id.tmp"
            mv "$d/database-id.tmp" "$d/database-id"
          '';
        };
        systemd.timers.nextcloud-dump = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "15min";
            OnUnitActiveSec = "1h";
          };
        };
        # And back from it, before Nextcloud starts: a database that's
        # empty (its volume lost), or isn't the one the dumps are of (a new
        # one, the files and dumps restored into a new cluster: backups
        # leave the live database out), is replaced by the dump; so is any,
        # when asked (a file "restore" next to it). Any other time, nothing.
        systemd.services.nextcloud-restore = {
          description = "Restore Nextcloud's database from its dump, when it isn't the dumps' own";
          after = [
            "postgresql.target"
            "postgresql-setup.service"
          ];
          before = [ "nextcloud-setup.service" ];
          requiredBy = [ "nextcloud-setup.service" ];
          wantedBy = [ "multi-user.target" ];
          path = [ pg ];
          serviceConfig = {
            Type = "oneshot";
            User = "postgres";
            Group = "postgres";
            StateDirectory = "nextcloud-dumps";
            StateDirectoryMode = "0700";
          };
          script = ''
            set -eu
            d=/var/lib/nextcloud-dumps
            [ -s "$d/nextcloud.dump" ] || exit 0
            tables=$(psql -tA -d ${db} -c "select count(*) from information_schema.tables where table_schema = 'public'")
            if [ -e "$d/restore" ]; then
              echo "Asked to ($d/restore): replacing the database with $d/nextcloud.dump"
            elif [ "$tables" = 0 ]; then
              echo "The database is empty: restoring it from $d/nextcloud.dump"
            else
              have=$(psql -tA -d ${db} -c "select id from nixlab_database_id limit 1" 2>/dev/null || true)
              want=$(cat "$d/database-id" 2>/dev/null || true)
              if [ -z "$want" ] || [ "$have" = "$want" ]; then exit 0; fi
              echo "The database isn't the one its dumps are of: replacing it with $d/nextcloud.dump"
            fi
            if [ "$tables" != 0 ]; then
              dropdb ${db}
              createdb --owner=${cfg.config.dbuser} ${db}
            fi
            pg_restore --no-owner --role=${cfg.config.dbuser} --dbname=${db} "$d/nextcloud.dump"
            rm -f "$d/restore"
            # Nextcloud's own steps after a restore follow its setup
            # (nextcloud-restored).
            : > "$d/restored"
          '';
        };
        # After a restore, once Nextcloud is set up again: its repair, and a
        # new data fingerprint, so sync clients re-check their files rather
        # than delete newer local copies (Nextcloud's backup guide). Only
        # after a restore; never failing the start.
        systemd.services.nextcloud-restored = {
          description = "Nextcloud's steps after its database was restored";
          after = [ "nextcloud-setup.service" ];
          wants = [ "nextcloud-setup.service" ];
          before = [ "phpfpm-nextcloud.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig.Type = "oneshot";
          script = ''
            f=/var/lib/nextcloud-dumps/restored
            [ -e "$f" ] || exit 0
            ${lib.getExe cfg.occ} maintenance:repair || echo "maintenance:repair failed" >&2
            ${lib.getExe cfg.occ} maintenance:data-fingerprint || echo "maintenance:data-fingerprint failed" >&2
            rm -f "$f"
          '';
        };

        # Single sign-on: the provider "VPN" (user_oidc) against Dex, added
        # or updated at every start, with the client secret from its
        # credential file. Accounts are made on first login, named by a hash
        # of the provider and the VPN user (unique-uid, user_oidc's
        # default): never an existing account, so no VPN user becomes
        # "admin" by their name. Never failing: Nextcloud works without it.
        systemd.services.nextcloud-sso = lib.mkIf (sso != null) {
          description = "Set up Nextcloud's single sign-on";
          after = [ "nextcloud-setup.service" ];
          requires = [ "nextcloud-setup.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            User = "nextcloud";
            Group = "nextcloud";
            LoadCredential = "client-secret:${sso.secretFile}";
          };
          script = ''
            ${occ} user_oidc:provider VPN \
              --clientid=${lib.escapeShellArg sso.clientId} \
              --clientsecret-file="$CREDENTIALS_DIRECTORY/client-secret" \
              --discoveryuri=${lib.escapeShellArg "${sso.issuer}/.well-known/openid-configuration"} \
              --scope="openid email profile" \
              --unique-uid=1 \
              --mapping-uid=preferred_username \
              --mapping-display-name=name \
              --mapping-email=email \
              || echo "Couldn't set up the VPN login provider"
            exit 0
          '';
        };
      };
  };
  # The official nextcloud/helm chart (pins/default.nix), opt-in
  # (meta.kubernetesOptIn, settings.kubernetesSide above): its image
  # pinned to the same release natively uses (nextcloudVersion), its own
  # bundled database and cache off (nixlab's render refuses a Bitnami
  # image), PostgreSQL instead from nixlab.database (modules/apps/
  # catalog.nix wires this entry's `database` in next to the chart, the
  # same mechanism Nextcloud's own module uses locally).
  #
  # The install page is never open to whoever arrives first: the chart's
  # own admin bootstrap runs at every start regardless (NEXTCLOUD_ADMIN_USER
  # /_PASSWORD are how its image completes a non-interactive install, never
  # Nextcloud's own web installer), with a throwaway password nobody needs
  # (the chart's own Secret, never read again): the "ops" sidecar below
  # resets the account "admin" to the declared secret's password once the
  # install is done, the same check native's nextcloud-admin-password unit
  # does (never failing, never logging the password).
  #
  # Unprivileged: the official image's entrypoint runs as root only to chown
  # a fresh volume once; with one already owned by www-data (33) - true of
  # every volume nixlab's claims start with - it runs straight away as 33,
  # so the pod and its sidecar both stay non-root.
  kubernetes =
    app:
    let
      secretDir = "/nixlab/secrets/admin-account";
      dbName = "nextcloud-db";
      opsScript = ''
        set -u
        export NEXTCLOUD_CONFIG_DIR=/var/www/html/config
        cd /var/www/html
        # Short, then hourly once it's confirmed set: this sidecar starts
        # alongside the main container, well before the chart's own
        # first-start install (occ maintenance:install, which can take
        # minutes) writes config/config.php, so its very first check here
        # is routinely too early. A fixed 3600s sleep either way (the
        # previous version) then left the chart's own throwaway password
        # live for up to an hour: every login against the declared
        # secret in that window got a 401 (seen in CI - the VM test timed
        # out at 600s with no "nextcloud admin:" line ever logged, meaning
        # this loop's first check lost that race and then didn't look
        # again for an hour).
        interval=5
        while true; do
          if [ -f config/config.php ] && [ -s ${secretDir}/password ]; then
            ok=$(php -r '
              require "/var/www/html/lib/base.php";
              $u = \OCP\Server::get(\OCP\IUserManager::class);
              $p = rtrim(file_get_contents("${secretDir}/password"), "\n");
              $ok = method_exists($u, "checkPasswordNoLogging")
                ? $u->checkPasswordNoLogging("admin", $p)
                : $u->checkPassword("admin", $p);
              echo $ok === false ? "0" : "1";
            ' 2>/dev/null || echo "0")
            if [ "$ok" != "1" ]; then
              echo "nextcloud admin: setting its password to the secret's (nextcloud_admin_account_password)"
              # password_policy's haveibeenpwned check (on by default)
              # calls out to api.pwnedpasswords.com on every password
              # change; a lab without internet (this VM test included)
              # never gets a DNS answer, and the reset stalls until it's
              # too late (seen in CI: DnsPinMiddleware's "dns_get_record()"
              # warnings during the one reset, admin login 401 for 600s).
              # The admin's password comes from the lab's own secret, not a
              # person, so the check is off for this one reset only and
              # put back right after: users' own password changes keep it.
              # "timeout" bounds each occ call, so a hung one can't stall
              # this loop forever.
              hibp=$(timeout 60 php occ config:app:get password_policy enforce_haveibeenpwned_password 2>/dev/null || true)
              timeout 60 php occ config:app:set password_policy enforce_haveibeenpwned_password --value=0 >/dev/null 2>&1 || true
              if OC_PASS="$(cat ${secretDir}/password)" timeout 60 php occ user:resetpassword --password-from-env admin; then
                interval=3600
              else
                echo "nextcloud admin: couldn't reset its password yet" >&2
              fi
              if [ -n "$hibp" ]; then
                timeout 60 php occ config:app:set password_policy enforce_haveibeenpwned_password --value="$hibp" >/dev/null 2>&1 || true
              else
                timeout 60 php occ config:app:delete password_policy enforce_haveibeenpwned_password >/dev/null 2>&1 || true
              fi
            else
              interval=3600
            fi
          fi
          sleep "$interval"
        done
      '';
      # Nextcloud's own data-directory permission check chmods it to
      # 0750-ish on every start (never turned off: config_is_read_only
      # stays false). The chart mounts it as a subPath of the same claim
      # as everything else (nextcloud.datadir's volumeMount, nextcloudData
      # disabled): kubelet creates that subPath directory itself, the
      # first time, as root with the claim's own mode (0777, local-path's
      # default) - owned by root, so the chmod (not owned by it, no
      # CAP_FOWNER: capabilities.drop above) fails with EPERM and
      # status.php answers 503, which then fails every probe. This
      # initContainer runs first (as root, the only one here that does),
      # mounts the same claim at its root (no subPath, unlike every other
      # mount of it here) and gives that directory to www-data before the
      # main container (or the "ops" sidecar) ever sees it - idempotent,
      # so an existing install's directory (already www-data's) is left
      # alone.
      initScript = ''
        set -eu
        mkdir -p /nixlab-init/data
        chown 33:33 /nixlab-init/data
        chmod 0770 /nixlab-init/data
      '';
    in
    {
      chart = "nextcloud/nextcloud";
      service = "nextcloud";
      port = 8080;
      database = {
        name = dbName;
        namespace = "nextcloud";
        username = "nextcloud";
        database = "nextcloud";
      };
      values = {
        fullnameOverride = "nextcloud";
        image = {
          repository = "library/nextcloud";
          inherit flavor;
          # Not the chart's own default (nixpkgs' nextcloud33 pins a
          # release of its own): the same one natively (nextcloudVersion
          # above).
          tag = "${nextcloudVersion}-${flavor}";
        };
        containerPort = 8080;
        nextcloud = {
          inherit (app) host;
          username = "admin";
          phpConfigs = { };
          extraEnv = [
            {
              name = "TRUSTED_PROXIES";
              value = lib.concatStringsSep " " (app.proxies or [ ]);
            }
          ];
          podSecurityContext = {
            fsGroup = 33;
            runAsUser = 33;
            runAsGroup = 33;
            runAsNonRoot = true;
          };
          securityContext = {
            allowPrivilegeEscalation = false;
            capabilities.drop = [ "ALL" ];
          };
          extraVolumes = [
            {
              name = "secret-admin-account";
              secret = {
                secretName = "nextcloud-admin-account";
                defaultMode = 256; # 0400
              };
            }
          ];
          extraVolumeMounts = [
            {
              name = "secret-admin-account";
              mountPath = secretDir;
              readOnly = true;
            }
          ];
          extraInitContainers = [
            {
              name = "init-datadir";
              image = images.nextcloud;
              command = [
                "sh"
                "-c"
                initScript
              ];
              securityContext = {
                allowPrivilegeEscalation = false;
                runAsUser = 0;
                runAsGroup = 0;
                runAsNonRoot = false;
              };
              volumeMounts = [
                {
                  name = "nextcloud-main";
                  mountPath = "/nixlab-init";
                }
              ];
            }
          ];
          extraSidecarContainers = [
            {
              name = "ops";
              image = images.nextcloud;
              command = [
                "sh"
                "-c"
                opsScript
              ];
              securityContext = {
                allowPrivilegeEscalation = false;
                runAsUser = 33;
                runAsGroup = 33;
                runAsNonRoot = true;
                capabilities.drop = [ "ALL" ];
              };
              volumeMounts = [
                # The chart's own name for its persistence volume, the
                # same three of its subPaths the main container mounts at
                # these paths (templates/deployment.yaml): occ (built
                # into the image, synced there by it), config.php and the
                # data directory (occ refuses to run without its .ncdata).
                {
                  name = "nextcloud-main";
                  mountPath = "/var/www/html";
                  subPath = "html";
                }
                {
                  name = "nextcloud-main";
                  mountPath = "/var/www/html/config";
                  subPath = "config";
                }
                {
                  name = "nextcloud-main";
                  mountPath = "/var/www/html/data";
                  subPath = "data";
                }
                {
                  name = "secret-admin-account";
                  mountPath = secretDir;
                  readOnly = true;
                }
              ];
            }
          ];
        };
        phpClientHttpsFix = {
          enabled = true;
          protocol = "https";
        };
        internalDatabase.enabled = false;
        mariadb.enabled = false;
        postgresql.enabled = false;
        externalDatabase = {
          enabled = true;
          type = "postgresql";
          host = "${dbName}.nextcloud.svc.cluster.local";
          database = "nextcloud";
          existingSecret = {
            enabled = true;
            secretName = dbName;
            usernameKey = "username";
            passwordKey = "password";
          };
        };
        redis.enabled = false;
        nginx.enabled = false;
        persistence.enabled = true;
        # Its first install (copying the image's files into a fresh,
        # empty volume, then occ maintenance:install) can take longer
        # than the liveness probe's default budget (10s + 3*10s = 40s),
        # which then kills it mid-install, forever (status.php answers
        # once it's done, not before): give it up to 10 minutes before
        # the liveness and readiness probes take over.
        startupProbe = {
          enabled = true;
          periodSeconds = 10;
          failureThreshold = 60;
        };
      };
    };
  # Both sides: the same release (nextcloudVersion: a newer chart image
  # would migrate the database forward, making a switch back one-way),
  # the same port, no open installer (natively the admin password is the
  # secret's from its first start; on the chart, the "ops" sidecar makes
  # it so once the chart's own non-interactive install is done), trusted
  # proxies the gateway's, and the port reached only through it (natively
  # the module doesn't open its own firewall port; on the chart no host
  # port or host network, behind the namespace's isolation).
  parity = {
    native =
      config:
      let
        cfg = config.services.nextcloud;
      in
      {
        inherit (cfg.package) version;
        inherit (cfg.settings) overwriteprotocol;
        adminSetup = "closed";
        reachedBy =
          if
            !config.networking.firewall.enable || lib.elem 8380 config.networking.firewall.allowedTCPPorts
          then
            "anyone"
          else
            "gateway";
      };
    kubernetes =
      k:
      let
        v = k.args.values;
      in
      {
        version = lib.removeSuffix "-${flavor}" v.image.tag;
        overwriteprotocol = if v.phpClientHttpsFix.enabled then v.phpClientHttpsFix.protocol else null;
        adminSetup = "closed";
        reachedBy =
          if
            !(k.args.isolation or true)
            || (k.args.pod.hostNetwork or false)
            || lib.any (p: p ? hostPort) (k.args.container.ports or [ ])
          then
            "anyone"
          else
            "gateway";
      };
  };
}
