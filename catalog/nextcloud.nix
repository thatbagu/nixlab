{ lib, ... }:

{
  meta = {
    category = "Files";
    description = "Files, calendar and contacts (Nextcloud), with its PostgreSQL and Redis inside the app. The account \"admin\" is for emergencies (single sign-on signs VPN users in).";
    homepage = "https://nextcloud.com";
    # Its page in docs/: signing in, backups, moving from the built-in one.
    guide = "./nextcloud.md";
    health = "/status.php";
    # Only your VPN users reach it, through the VPN (apps.nextcloud.exposure
    # to change it): your files aren't for every device on the LAN.
    exposure = "vpn";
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
  settings.dataSize = lib.mkOption {
    type = lib.types.str;
    default = "50Gi";
    description = "The size of its files' volume on Kubernetes.";
  };
  native = {
    port = 8380;
    state = app: {
      "/var/lib/nextcloud" = app.dataSize;
      "/var/lib/postgresql" = "10Gi";
      "/var/lib/nextcloud-dumps" = "10Gi";
    };
    # Backed up as the dumps (nextcloud-dump), not as the live database
    # files, which a backup copies while they change.
    noBackup = [ "/var/lib/postgresql" ];
    # Its module has no nextcloud.service: PHP-FPM runs Nextcloud (nginx in
    # front, oneshots for setup and cron). What its backup stops and
    # nixlab exec enters.
    unit = "phpfpm-nextcloud";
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
            adminpassFile = "/var/lib/nextcloud/admin-password";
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
      {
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

        # The admin password: made once, kept with the files.
        systemd.services.nextcloud-admin-password = {
          description = "Make Nextcloud's admin password";
          before = [ "nextcloud-setup.service" ];
          requiredBy = [ "nextcloud-setup.service" ];
          wantedBy = [ "multi-user.target" ];
          path = [ pkgs.coreutils ];
          serviceConfig.Type = "oneshot";
          script = ''
            f=${cfg.config.adminpassFile}
            if [ ! -s "$f" ]; then
              mkdir -p "$(dirname "$f")"
              (umask 077; head -c 24 /dev/urandom | base64 | tr -d '/+=' > "$f")
            fi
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
}
