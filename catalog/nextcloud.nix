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

  # The chart's own database (nixlab.database, next to the chart:
  # modules/apps/catalog.nix): the chart's externalDatabase, its ops
  # sidecar's environment, and its handover hooks' (libpq's PG* variables,
  # the password from its Secret: hooks.envFrom).
  db = {
    name = "nextcloud-db";
    namespace = "nextcloud";
    username = "nextcloud";
    database = "nextcloud";
  };
  dbHost = "${db.name}.${db.namespace}.svc.cluster.local";
  # Where its files are: natively (the NixOS module's datadir, its
  # default), and in the chart's pod (the official image's web root; its
  # claim holds the chart's subPaths of it, html/, config/, data/,
  # custom_apps/, themes/, tmp/ and root/: the chart's
  # templates/deployment.yaml).
  nativeDir = "/var/lib/nextcloud";
  chartDir = "/var/www/html";
  # Natively, its database's dumps (nextcloud-dump, nextcloud-final-dump)
  # and what's there: the latest dump; the mark that it's the one taken
  # as Nextcloud last stopped (none while it runs); a database handed
  # over from the chart, as SQL, for nextcloud-restore to load.
  dumpsDir = "/var/lib/nextcloud-dumps";
  dumpFile = "nextcloud.dump";
  stoppedMark = "stopped";
  handoverSql = "handover.sql";
  # The session settings a release's pg_dump writes at the top of a plain
  # dump that older servers don't have (an "unrecognized configuration
  # parameter" error), by the PostgreSQL release that added them: left out
  # when a newer release's dump loads into an older server (the native
  # side's, from the chart's: nextcloud-restore), and only then. Harmless
  # there: they only set the restore session's own limits.
  dumpSettingsSince = {
    "17" = [ "transaction_timeout" ];
  };
  # In its files' volume, at its top (beside Nextcloud's own directories,
  # none of which is this): its database on its way across a switch to
  # or from the chart (the handover's hooks put it there and take it); in
  # config/, the mark that its data just came across, by any switch
  # (Nextcloud's own steps after a switch look for it:
  # nextcloud-handover-config and nextcloud-restored natively and in its
  # NixOS image, the ops sidecar on the chart).
  dbDir = ".nixlab-db";
  dbSql = "nextcloud.sql";
  # (Holding the form it came from, the hooks' $FROM: "native",
  # "nixos-image", or the chart's, chartForm.)
  handedMark = ".nixlab-handover";
  # The chart's form, as a switch names it (the hooks' $FROM and $TO).
  chartForm = "chart";
  # The config.php keys each side's own configuration sets (natively the
  # NixOS module's override.config.php and nextcloud-handover-config; on
  # the chart its environment and config snippets): a switch between the
  # two drops them from config.php (which Nextcloud writes its whole
  # merged configuration to, the other side's included), then the side
  # it reaches sets its own. The rest (its instance id, secret, salt,
  # version, your own settings) goes along.
  sideKeys = [
    "apps_paths"
    "datadirectory"
    "dbhost"
    "dbport"
    "dbname"
    "dbuser"
    "dbpassword"
    "trusted_domains"
    "trusted_proxies"
    "overwriteprotocol"
    "overwritehost"
    "overwritewebroot"
    "overwritecondaddr"
    "overwrite.cli.url"
    "htaccess.RewriteBase"
    "memcache.local"
    "memcache.distributed"
    "memcache.locking"
    "redis"
    "log_type"
    "logfile"
    "syslog_tag"
    "default_certificates_bundle_path"
    "allow_local_remote_servers"
    "maintenance_window_start"
  ];
  # config.php rewritten for the side it's on now: php <it> <config.php>
  # <JSON { drop = [ keys ]; set = { key = value; }; }> (written whole,
  # then put in its place).
  rewriteConfig = ''
    <?php
    $file = $argv[1];
    $change = json_decode($argv[2], true);
    $CONFIG = [];
    require $file;
    foreach ($change['drop'] as $key) {
      unset($CONFIG[$key]);
    }
    $CONFIG = array_merge($CONFIG, $change['set']);
    $tmp = $file . '.nixlab-tmp';
    file_put_contents($tmp, "<?php\n\$CONFIG = " . var_export($CONFIG, true) . ";\n");
    chmod($tmp, 0640);
    rename($tmp, $file);
  '';
  # On the chart, what its own install writes to config.php but a switch
  # from the native side brings no install for: its database and host,
  # read from the chart's own environment (a snippet Nextcloud merges over
  # config.php, so a new database password applies too).
  chartConfig = ''
    <?php
    // nixlab (catalog/nextcloud.nix): Nextcloud came over from its NixOS
    // form, so the chart's install never wrote these. From the chart's
    // own environment.
    $CONFIG = [
      'dbtype' => 'pgsql',
      'dbhost' => getenv('POSTGRES_HOST'),
      'dbname' => getenv('POSTGRES_DB'),
      'dbuser' => getenv('POSTGRES_USER'),
      'dbpassword' => getenv('POSTGRES_PASSWORD'),
      'datadirectory' => getenv('NEXTCLOUD_DATA_DIR'),
      'trusted_domains' => array_values(array_filter(explode(' ', (string) getenv('NEXTCLOUD_TRUSTED_DOMAINS')))),
    ];
  '';
  chartConfigFile = "nixlab-chart.config.php";
  # A directory's entries moved into another (merged: an entry already
  # there is replaced), then the directory removed. (POSIX sh.)
  moveInto = from: to: ''
    if [ -d ${from} ]; then
      mkdir -p ${to}
      for f in ${from}/* ${from}/.[!.]* ${from}/..?*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        rm -rf "${to}/''${f##*/}"
        mv "$f" ${to}/
      done
      rm -rf ${from}
    fi
  '';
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
    title = "Nextcloud";
    icon = "nextcloud";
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
    # side is proven in real use. A runtime switch between the native
    # side and the chart carries its data, converted (handover below).
    kubernetesOptIn = true;
    # Full runtime switching: native + Kubernetes (its NixOS image by
    # default, its chart opt-in above), handover and parity, both below
    # (docs/catalog-entries.md, "Catalog tiers").
    tier = "popular";
    # Single sign-on (sso.enable): "Log in with VPN" on the login page
    # (user_oidc, set up by nextcloud-sso). With and without index.php:
    # Nextcloud links either way.
    # Going back to its database dump (nixlab restore nextcloud --db): the
    # path its dumps are in (restored first, with --as-of), and the request
    # its restore unit acts on at the next start.
    dbRestore = {
      dumps = dumpsDir;
      request = "${dumpsDir}/restore";
      # The exact name nextcloud-restore (below) looks for in `dumps`:
      # nixlab import data (tools/data/import.nix) copies --db-dump there
      # under this name, whatever the source file was itself called.
      inherit dumpFile;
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
  # Apache, PHP-FPM, PostgreSQL and Redis, all inside the one NixOS-image
  # pod the generic VM test's default runs (kubernetesOptIn above): over
  # half a bucket's whole capacity on its own, so it always gets one
  # (tests/generate/catalog.nix), never shared with (or guessed at from)
  # its own volumes below, which are disk, not memory.
  tests.resources = {
    memoryMi = 8192;
    cores = 2;
  };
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
        opt-in: not proven enough yet to be the default). A runtime switch
        between the native side and the chart carries its data: its files
        converted between the two layouts, its database as a dump
        (docs/nextcloud.md). Changing this setting while Nextcloud runs on
        Kubernetes isn't a runtime switch: go through native.
      '';
    };
  };
  # Its data. (Named as its volumes were before volumes had names: their
  # claims and backups keep theirs.) Natively and as its NixOS image, the
  # same three volumes at the same paths. With the chart as its Kubernetes
  # side (app.kubernetesSide takes its default, "nixosImage", everywhere
  # else: the catalog page, a lab that hasn't opted in), the chart has
  # one of them, its files (at the chart's web root, laid out its way:
  # convert below), and no local PostgreSQL: the database's and its
  # dumps' volumes are native only (kubernetes = null). A switch between
  # the two never snapshots those; its hooks carry the database across
  # instead (handover below), as a dump in the files' volume, into the
  # chart's own database (nixlab.database) or out of it.
  volumes =
    app:
    let
      chart = (app.kubernetesSide or "nixosImage") == "chart";
      nativeOnly = lib.optionalAttrs chart { kubernetes = null; };
    in
    {
      var-lib-nextcloud = {
        size = app.dataSize;
        native = nativeDir;
      }
      # On the chart, its files are www-data's (uid 33, the official
      # image's own user, the chart's pod's); its NixOS image's are its
      # own user's (nextcloud-handover-config).
      // lib.optionalAttrs chart {
        kubernetes = chartDir;
        owner.kubernetes = "33:33";
      };
      # Backed up as the dumps (nextcloud-dump), not as the live database
      # files, which a backup copies while they change.
      var-lib-postgresql = {
        size = "10Gi";
        native = "/var/lib/postgresql";
        backup = false;
      }
      // nativeOnly;
      var-lib-nextcloud-dumps = {
        size = "10Gi";
        native = dumpsDir;
      }
      // nativeOnly;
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
    # Nextcloud's own steps before it starts (its database restored or
    # loaded, its config.php for this side, its setup) wait for it too:
    # they read and change what the takeover restores.
    handoverUnits = [
      "postgresql-setup"
      "postgresql"
      "nextcloud-restore"
      "nextcloud-handover-config"
      "nextcloud-setup"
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
        # The module's installer no longer creates an admin user
        # (maintenance:install always passes --disable-admin-user, the
        # replacement nixpkgs gives for the removed config.adminuser /
        # config.adminpassFile): nextcloud-admin-password below creates it
        # itself, once, from the generated secret.
        adminUser = "admin";
        adminPasswordFile = app.secretFiles.admin-account.password;
        pg = config.services.postgresql.package;
        db' = cfg.config.dbname;
        php = lib.getExe config.services.phpfpm.pools.nextcloud.phpPackage;
        # occ as Nextcloud's user, from a root unit, natively and in its
        # NixOS image (no sudo there: the module's wrapper runs occ
        # itself for that user).
        occAs = "${pkgs.util-linux}/bin/setpriv --reuid=nextcloud --regid=nextcloud --init-groups ${pkgs.coreutils}/bin/env USER=nextcloud HOME=${cfg.home} ${occ}";
        # The dump (nextcloud-dump, nextcloud-final-dump).
        dumpScript = ''
          set -eu
          d=${dumpsDir}
          psql -q -d ${db'} -c "create table if not exists nixlab_database_id (id text not null)"
          psql -q -d ${db'} -c "insert into nixlab_database_id select md5(random()::text || clock_timestamp()::text) where not exists (select 1 from nixlab_database_id)"
          id=$(psql -tA -d ${db'} -c "select id from nixlab_database_id limit 1")
          pg_dump --format=custom ${db'} > "$d/${dumpFile}.tmp"
          mv "$d/${dumpFile}.tmp" "$d/${dumpFile}"
          printf '%s\n' "$id" > "$d/database-id.tmp"
          mv "$d/database-id.tmp" "$d/database-id"
        '';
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

        # The install no longer makes an admin user at all
        # (maintenance:install always passes --disable-admin-user now), so
        # this creates it once and then keeps its password the secret's
        # (adminPasswordFile): at every start, an admin that isn't there
        # yet is added (and put in the admin group); one whose password
        # isn't the secret's (an install from before with its own; a
        # restored dump; a new value) is set to it, so `nixlab secrets get
        # nextcloud_admin_account_password` is always the one. Checked
        # with Nextcloud's own user manager (no login attempt logged); a
        # check that can't run sets it anyway. The password is never on a
        # command line or in the journal. Again when PHP-FPM restarts
        # (natively, a new value restarts it).
        systemd.services.nextcloud-admin-password = {
          description = "Keep Nextcloud's admin account the secret's";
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
            LoadCredential = "admin-password:${adminPasswordFile}";
          };
          script =
            let
              user = adminUser;
              php = lib.getExe config.services.phpfpm.pools.nextcloud.phpPackage;
              webroot = config.services.nginx.virtualHosts.${cfg.hostName}.root;
              # Exits 0 when it's the password, 1 when it isn't (and 1 when
              # the user doesn't exist yet: checkPassword then returns false).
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
              if ! ${occ} user:info ${lib.escapeShellArg user} >/dev/null 2>&1; then
                echo "Creating the admin user (${user}) with the secret's password"
                OC_PASS="$(<"$CREDENTIALS_DIRECTORY/admin-password")" USER=nextcloud \
                  ${occ} user:add --password-from-env --display-name=${lib.escapeShellArg user} ${lib.escapeShellArg user}
                ${occ} group:adduser admin ${lib.escapeShellArg user}
              elif (cd ${webroot} && NEXTCLOUD_CONFIG_DIR=${cfg.datadir}/config ${php} -f ${check}) >/dev/null 2>&1; then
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
          script = dumpScript;
        };
        systemd.timers.nextcloud-dump = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "15min";
            OnUnitActiveSec = "1h";
          };
        };
        # And one more as Nextcloud stops (its units stop first: they start
        # after this one), PostgreSQL still up: the dump a switch to its
        # chart hands over (the handover's retire.before hook, once the app
        # has left this node), the database as Nextcloud left it. Next to
        # it, the mark that it's that one (gone again as Nextcloud starts:
        # while it runs, the latest dump is older than the database).
        systemd.services.nextcloud-final-dump = {
          description = "Dump Nextcloud's database as it stops";
          after = [
            "postgresql.service"
            "postgresql.target"
            "postgresql-setup.service"
            "nextcloud-restore.service"
          ];
          before = [
            "nextcloud-setup.service"
            "phpfpm-nextcloud.service"
            "nextcloud-cron.service"
          ];
          wantedBy = [ "multi-user.target" ];
          path = [ pg ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            TimeoutStopSec = "1h";
            User = "postgres";
            Group = "postgres";
            StateDirectory = "nextcloud-dumps";
            StateDirectoryMode = "0700";
            ExecStart = pkgs.writeShellScript "nextcloud-final-dump-start" ''
              rm -f ${dumpsDir}/${stoppedMark}
            '';
            ExecStop = pkgs.writeShellScript "nextcloud-final-dump" ''
              ${dumpScript}
              : > ${dumpsDir}/${stoppedMark}
            '';
          };
        };
        # And back from it, before Nextcloud starts: a database that's
        # empty (its volume lost), or isn't the one the dumps are of (a new
        # one, the files and dumps restored into a new cluster: backups
        # leave the live database out), is replaced by the dump; so is any,
        # when asked (a file "restore" next to it). A database handed over
        # from the chart (handoverSql, put there by the handover's
        # takeover.before hook: SQL, its PostgreSQL may be newer than this
        # one) replaces it too. Any other time, nothing.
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
            d=${dumpsDir}
            tables=$(psql -tA -d ${db'} -c "select count(*) from information_schema.tables where table_schema = 'public'")
            if [ -s "$d/${handoverSql}" ]; then
              echo "Its database came over from its chart: replacing the database with $d/${handoverSql}"
              if [ "$tables" != 0 ]; then
                dropdb ${db'}
                createdb --owner=${cfg.config.dbuser} ${db'}
              fi
              # Made by the chart's pg_dump, maybe of a newer release than
              # this PostgreSQL (its own, the dump's header says which):
              # the session settings that release's pg_dump writes and
              # this one doesn't know (dumpSettingsSince) left out, and
              # nothing else. Loaded as its own user (what it creates is
              # its), in one transaction, stopping at the first error:
              # all of it or none, and the start fails, saying so.
              here=${lib.versions.major pg.version}
              dumped=$(sed -n 's/^-- Dumped by pg_dump version \([0-9][0-9]*\).*/\1/p' "$d/${handoverSql}" | head -n 1)
              if [ -z "$dumped" ]; then
                echo "$d/${handoverSql} doesn't say which pg_dump made it: not loading it" >&2
                exit 1
              fi
              drop=""
              ${lib.concatStrings (
                lib.mapAttrsToList (release: settings: ''
                  if [ "$here" -lt ${release} ] && [ "$dumped" -ge ${release} ]; then
                    drop="$drop|${lib.concatStringsSep "|" settings}"
                  fi
                '') dumpSettingsSince
              )}
              sql=$(mktemp)
              if [ -n "$drop" ]; then
                echo "Dumped by pg_dump $dumped, loaded into PostgreSQL $here: leaving out its settings ''${drop#|}"
                sed -E "/^SET (''${drop#|}) = /d" "$d/${handoverSql}" > "$sql"
              else
                cp "$d/${handoverSql}" "$sql"
              fi
              if ! PGOPTIONS="-c role=${cfg.config.dbuser}" psql -X -q -v ON_ERROR_STOP=1 --single-transaction -d ${db'} -f "$sql"; then
                rm -f "$sql"
                echo "Loading Nextcloud's database from its chart (pg_dump $dumped) into PostgreSQL $here failed: nothing of it was loaded (one transaction), and Nextcloud doesn't start on a partial one. $d/${handoverSql} is kept. docs/nextcloud.md" >&2
                exit 1
              fi
              rm -f "$sql" "$d/${handoverSql}" "$d/restore"
              : > "$d/restored"
              exit 0
            fi
            [ -s "$d/${dumpFile}" ] || exit 0
            if [ -e "$d/restore" ]; then
              echo "Asked to ($d/restore): replacing the database with $d/${dumpFile}"
            elif [ "$tables" = 0 ]; then
              echo "The database is empty: restoring it from $d/${dumpFile}"
            else
              have=$(psql -tA -d ${db'} -c "select id from nixlab_database_id limit 1" 2>/dev/null || true)
              want=$(cat "$d/database-id" 2>/dev/null || true)
              if [ -z "$want" ] || [ "$have" = "$want" ]; then exit 0; fi
              echo "The database isn't the one its dumps are of: replacing it with $d/${dumpFile}"
            fi
            if [ "$tables" != 0 ]; then
              dropdb ${db'}
              createdb --owner=${cfg.config.dbuser} ${db'}
            fi
            pg_restore --no-owner --role=${cfg.config.dbuser} --dbname=${db'} "$d/${dumpFile}"
            rm -f "$d/restore"
            # Nextcloud's own steps after a restore follow its setup
            # (nextcloud-restored).
            : > "$d/restored"
          '';
        };
        # Its data came over (config/${handedMark} says from where: the
        # handover's takeover.before hook): its files given to this side's
        # Nextcloud user, and from its chart: config.php
        # rewritten for this side before its setup, the chart's own keys
        # (sideKeys) dropped, its database here (this module's) and its
        # data directory set; the NixOS module's override.config.php sets
        # the rest, as for any install. And never on the chart's layout
        # without that (its html/: a NixOS image on a claim the chart had,
        # kubernetesSide changed on Kubernetes, which isn't a switch that
        # converts): refused, saying how.
        systemd.services.nextcloud-handover-config = {
          description = "Nextcloud's files and config.php, after its data came over";
          before = [ "nextcloud-setup.service" ];
          requiredBy = [ "nextcloud-setup.service" ];
          wantedBy = [ "multi-user.target" ];
          # (As root: the files are given to Nextcloud's user below.)
          serviceConfig.Type = "oneshot";
          script = ''
            set -eu
            c=${cfg.datadir}/config
            from=$(cat "$c/${handedMark}" 2>/dev/null || true)
            if [ -e ${cfg.datadir}/html/version.php ] && [ "$from" != ${chartForm} ]; then
              echo "${cfg.datadir} has Nextcloud laid out as its chart has it (html/), which this side can't run: changing apps.nextcloud.kubernetesSide while it runs on Kubernetes doesn't convert it. Go through native: runtime = \"native\" (its data comes over, converted), then back. docs/nextcloud.md" >&2
              exit 1
            fi
            if [ "$from" = ${chartForm} ] && [ -s "$c/config.php" ]; then
              echo "Its data came over from its chart: config.php for this side"
              ${php} ${pkgs.writeText "nextcloud-rewrite-config.php" rewriteConfig} "$c/config.php" ${
                lib.escapeShellArg (
                  builtins.toJSON {
                    drop = sideKeys;
                    set = {
                      dbtype = "pgsql";
                      inherit (cfg.config) dbhost dbname dbuser;
                      dbpassword = "";
                      datadirectory = "${cfg.datadir}/data";
                    };
                  }
                )
              }
            fi
            # After any switch, its files are this side's Nextcloud user's:
            # the side it left's may be another uid (www-data on the chart,
            # the NixOS image's own user, whatever the restore gave them).
            if [ -n "$from" ]; then
              chown -R nextcloud:nextcloud ${cfg.datadir}
            fi
          '';
        };
        # After a restore, once Nextcloud is set up again: a new data
        # fingerprint, so sync clients re-check their files rather than
        # delete newer local copies (Nextcloud's backup guide), and its
        # repair. After a runtime switch (config/${handedMark}, left by the
        # handover's takeover.before hook, whichever side it came from:
        # its NixOS image's files and database too), its files rescanned
        # first: its file cache is the database's, which may not match the
        # files that came with it (a dump older than them, a crash),
        # maintenance mode off first (files:scan doesn't run in it). Only
        # then; never failing the start.
        systemd.services.nextcloud-restored = {
          description = "Nextcloud's steps after its database was restored, or its data came over";
          after = [ "nextcloud-setup.service" ];
          wants = [ "nextcloud-setup.service" ];
          before = [ "phpfpm-nextcloud.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig.Type = "oneshot";
          script = ''
            f=${dumpsDir}/restored h=${cfg.datadir}/config/${handedMark}
            [ -e "$f" ] || [ -e "$h" ] || exit 0
            if [ -e "$h" ]; then
              ${occAs} maintenance:mode --off || echo "maintenance:mode --off failed" >&2
            fi
            ${occAs} maintenance:data-fingerprint || echo "maintenance:data-fingerprint failed" >&2
            if [ -e "$h" ]; then
              ${occAs} files:scan --all || echo "files:scan failed" >&2
            fi
            ${occAs} maintenance:repair || echo "maintenance:repair failed" >&2
            rm -f "$f" "$h"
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
      # What the chart gives Nextcloud's own container (its
      # templates/_helpers.tpl: nextcloud.env), the ops sidecar's too: its
      # database, data directory and host (the config snippet a switch
      # from the native side leaves reads them: chartConfig).
      chartEnv = [
        {
          name = "POSTGRES_HOST";
          value = dbHost;
        }
        {
          name = "POSTGRES_DB";
          value = db.database;
        }
        {
          name = "POSTGRES_USER";
          valueFrom.secretKeyRef = {
            inherit (db) name;
            key = "username";
          };
        }
        {
          name = "POSTGRES_PASSWORD";
          valueFrom.secretKeyRef = {
            inherit (db) name;
            key = "password";
          };
        }
        {
          name = "NEXTCLOUD_DATA_DIR";
          value = "${chartDir}/data";
        }
        {
          name = "NEXTCLOUD_TRUSTED_DOMAINS";
          value = app.host;
        }
      ];
      opsScript = ''
        set -u
        export NEXTCLOUD_CONFIG_DIR=${chartDir}/config
        cd ${chartDir}
        # Its data just came over (the handover's takeover.before hook
        # left config/${handedMark}, from its NixOS form, converted by the
        # handover): once Nextcloud answers, its upgrade (none: the same
        # release on both sides), a new data fingerprint (sync clients
        # re-check their files rather than delete newer local copies), its
        # files rescanned (their paths are the chart's now, and its file
        # cache is the database's) and its repair, maintenance mode off
        # first (occ's app commands, files:scan's too, don't run in it);
        # then the mark goes. Tried again until it works (each is safe to
        # repeat).
        while [ -e config/${handedMark} ]; do
          if timeout 60 php occ status 2>/dev/null | grep -q 'installed: true' \
            && timeout 60 php occ maintenance:mode --off \
            && timeout 3600 php occ upgrade --no-interaction \
            && timeout 300 php occ maintenance:data-fingerprint \
            && timeout 86400 php occ files:scan --all \
            && timeout 3600 php occ maintenance:repair; then
            rm -f config/${handedMark}
            echo "nextcloud: its data came over: its files rescanned, repaired"
          else
            sleep 10
          fi
        done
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
              require "${chartDir}/lib/base.php";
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
      #
      # It also refuses a claim with Nextcloud laid out as its NixOS form
      # has it (config/override.config.php, store-apps/): a NixOS image's,
      # apps.nextcloud.kubernetesSide changed while it ran on Kubernetes,
      # which isn't a switch that converts it (a switch from native does:
      # the handover's conversion, catalog/nextcloud.nix handover).
      initScript = ''
        set -eu
        if [ -L /nixlab-init/config/override.config.php ] || [ -e /nixlab-init/store-apps ]; then
          echo "This volume has Nextcloud laid out as its NixOS form has it, which the chart can't run: changing apps.nextcloud.kubernetesSide while it runs on Kubernetes doesn't convert it. Go through native: runtime = \"native\", then back to Kubernetes (its data comes over, converted). docs/nextcloud.md" >&2
          exit 1
        fi
        mkdir -p /nixlab-init/data
        chown 33:33 /nixlab-init/data
        chmod 0770 /nixlab-init/data
      '';
    in
    {
      chart = "nextcloud/nextcloud";
      service = "nextcloud";
      port = 8080;
      database = db;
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
          # (The chart's default, said: chartEnv, the conversion.)
          datadir = "${chartDir}/data";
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
              env = chartEnv;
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
                  mountPath = chartDir;
                  subPath = "html";
                }
                {
                  name = "nextcloud-main";
                  mountPath = "${chartDir}/config";
                  subPath = "config";
                }
                {
                  name = "nextcloud-main";
                  mountPath = "${chartDir}/data";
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
          host = dbHost;
          inherit (db) database;
          existingSecret = {
            enabled = true;
            secretName = db.name;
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
  # Its runtime switches (docs/catalog-entries.md, "Hooks and
  # conversions"; the rest of its overrides: catalog/handover/nextcloud.nix).
  # Native <-> its NixOS image carries its volumes as they are (the same
  # layout on both sides). Native <-> its chart: the two lay its files out
  # differently and keep its database differently (natively PostgreSQL in
  # volumes of its own, native only; on the chart nixlab.database next to
  # it), so:
  # - its files' volume is converted (convert: the side it reaches moves
  #   them into its layout, and Nextcloud's own config for that side
  #   takes over config.php: the keys each side sets dropped, the chart's
  #   environment's or the native module's set);
  # - its database goes as a dump in that volume (dbDir), the hooks taking
  #   it out of one side's database and into the other's: natively the
  #   dump nextcloud-final-dump took as Nextcloud stopped, loaded there by
  #   nextcloud-restore (as SQL); on Kubernetes, in nixlab's PostgreSQL
  #   image, the chart's database (kept at rest, its claim only, while
  #   Nextcloud runs natively: modules/apps/catalog.nix), with pg_restore
  #   and pg_dump of that image's release (the newer of the two sides': it
  #   reads the native side's dumps; its plain SQL loads into the native
  #   one, nextcloud-restore handling that release's differences).
  # After every switch (all four), Nextcloud's own steps on the side it
  # reached (a new data fingerprint, a rescan of its files, its repair,
  # maintenance mode off): the takeover.before hook leaves the mark
  # (handedMark), and nextcloud-restored natively and in its NixOS image,
  # the ops sidecar on the chart, act on it (the hooks' image is
  # PostgreSQL's: no occ there, and the app isn't up yet).
  handover =
    let
      # (Each set, or the hook stops.)
      files = "\${VOLUME_VAR_LIB_NEXTCLOUD:?}";
      dumps = "\${VOLUME_VAR_LIB_NEXTCLOUD_DUMPS:?}";
      # On Kubernetes, the takeover: libpq's variables for the chart's
      # database (its Secret's password: envFrom below), and it answering
      # (served again as the app comes, next to it), up to 10 minutes.
      pgEnv = ''
        export PGHOST=${db.name} PGDATABASE=${db.database} PGUSER=${db.username} PGPASSWORD="''${password:-}"
        if [ -z "$PGPASSWORD" ]; then
          echo "No password for Nextcloud's database ($PGHOST): its Secret ${db.name} isn't there" >&2
          exit 1
        fi
        i=0
        until pg_isready -q -t 5; do
          i=$((i + 1))
          if [ "$i" -ge 120 ]; then
            echo "Nextcloud's database ($PGHOST) doesn't answer" >&2
            exit 1
          fi
          sleep 5
        done
      '';
      # The database's dump, in and out of the conversion's directory: the
      # conversion's dump (which also makes its load run on the side it
      # reaches) carries it there, its load puts it back for the hooks.
      carryDb = ''
        if [ -d ${dbDir} ]; then mv ${dbDir} .nixlab-convert/db; fi
      '';
      takeDb = ''
        rm -rf ./${dbDir}
        if [ -d .nixlab-convert/db ]; then mv .nixlab-convert/db ${dbDir}; fi
      '';
    in
    {
      convert = {
        volumes = [ "var-lib-nextcloud" ];
        # On Kubernetes: Nextcloud's own image, the chart's (its release,
        # its files, php, rsync).
        image = images.nextcloud;
        "native->${chartForm}" = {
          dump = carryDb;
          # The NixOS layout (config/, data/, store-apps/, nix-apps) into
          # the chart's subPaths: its apps from the app store into
          # custom_apps/, its links into the native side's store gone, the
          # image's Nextcloud in html/ as its entrypoint puts it there (so
          # it starts on it as is, never installing over it: the same
          # release, version.follows), the image's own config snippets it
          # doesn't have, config.php for the chart (the keys each side sets
          # dropped: the chart's config snippets set them, chartConfig its
          # database and host).
          load = ''
            ${takeDb}
            mkdir -p html config data custom_apps themes tmp root
            ${moveInto "store-apps" "custom_apps"}
            rm -rf ./nix-apps
            for f in config/* config/.[!.]*; do
              if [ -L "$f" ]; then rm -f "$f"; fi
            done
            rsync -rlD --delete --exclude-from=/upgrade.exclude /usr/src/nextcloud/ html/
            for d in data custom_apps themes; do
              if [ -z "$(ls -A "$d")" ]; then
                rsync -rlD --include "/$d/" --exclude '/*' /usr/src/nextcloud/ ./
              fi
            done
            for f in /usr/src/nextcloud/config/*.php; do
              [ -e "config/''${f##*/}" ] || cp "$f" config/
            done
            rsync -rlD --include '/version.php' --exclude '/*' /usr/src/nextcloud/ html/
            cat > /tmp/nixlab-rewrite-config.php <<'EOF'
            ${rewriteConfig}
            EOF
            php /tmp/nixlab-rewrite-config.php config/config.php ${
              lib.escapeShellArg (
                builtins.toJSON {
                  drop = sideKeys;
                  set = { };
                }
              )
            }
            cat > config/${chartConfigFile} <<'EOF'
            ${chartConfig}
            EOF
          '';
        };
        "${chartForm}->native" = {
          dump = carryDb;
          # The chart's layout back into the NixOS one: its custom_apps/
          # into store-apps/, the image's own files (html/, themes/, tmp/,
          # root/) gone (the NixOS module has Nextcloud in its package),
          # config/ only config.php (the chart's config snippets gone:
          # the module writes its own; nextcloud-handover-config rewrites
          # config.php for this side).
          load = ''
            ${takeDb}
            ${moveInto "custom_apps" "store-apps"}
            mkdir -p store-apps
            rm -rf ./html ./themes ./tmp ./root
            for f in config/* config/.[!.]* config/..?*; do
              [ -e "$f" ] || [ -L "$f" ] || continue
              [ "''${f##*/}" = config.php ] || rm -rf "./$f"
            done
          '';
        };
      };
      hooks = {
        # nixlab's PostgreSQL image: pg_dump, pg_restore, psql (the
        # chart's database's own release), a shell.
        image = images.postgres;
        # The chart's database's password (key password: $password), when
        # it has one (as its NixOS image, Nextcloud has none there).
        envFrom = [
          {
            secretRef = {
              inherit (db) name;
              optional = true;
            };
          }
        ];
        # The side it leaves, on its way to or from the chart: its
        # database, dumped into the files' volume.
        retire.before = {
          # The dump Nextcloud's last stop here took (nextcloud-final-dump):
          # its app is gone from this node by now, and PostgreSQL with it.
          # Without its mark (it didn't stop cleanly), the dump may be
          # older than the database: not handed over, saying how.
          native = ''
            if [ "$TO" = ${chartForm} ]; then
              if [ ! -e "${dumps}/${stoppedMark}" ] || [ ! -s "${dumps}/${dumpFile}" ]; then
                echo "Nextcloud's database wasn't dumped as it last stopped here (no ${dumps}/${stoppedMark}): its latest dump may be older than the database. Run it natively again (runtime = \"native\") and switch once it has stopped cleanly, or, to hand over the latest dump as it is ($(date -r "${dumps}/${dumpFile}" 2>/dev/null || echo none)), create ${dumps}/${stoppedMark}. docs/nextcloud.md" >&2
                exit 1
              fi
              rm -rf "${files}/${dbDir}"
              mkdir -p "${files}/${dbDir}"
              cp "${dumps}/${dumpFile}" "${files}/${dbDir}/${dumpFile}"
            fi
          '';
          # The chart's database, at rest by now (its pod gone with the
          # app: kept as its claim only, mounted here as $DATABASE_DATA,
          # modules/apps/catalog.nix): a server of its own started on it
          # for the dump, on a socket in a private directory it trusts (no
          # network), as the image's postgres user (the files' owner),
          # then stopped. Not while the database's own server may still
          # be on it (its postmaster.pid: gone once it stopped cleanly).
          # As plain SQL, which the native side's PostgreSQL loads
          # (nextcloud-restore: its release's differences handled there).
          kubernetes = ''
            if [ "$FROM" = ${chartForm} ]; then
              d="''${DATABASE_DATA:?}"
              if [ ! -s "$d/PG_VERSION" ]; then
                echo "Nextcloud's database isn't in $d (no PG_VERSION): nothing to hand over to the native side, which won't start without it. docs/nextcloud.md" >&2
                exit 1
              fi
              i=0
              while [ -e "$d/postmaster.pid" ]; do
                i=$((i + 1))
                if [ "$i" -ge 120 ]; then
                  echo "Nextcloud's database still has $d/postmaster.pid after 10 minutes: its server may still run on it (its pod not gone), or it didn't stop cleanly. Once no nextcloud-db pod is left, delete that file and the switch goes on. docs/nextcloud.md" >&2
                  exit 1
                fi
                sleep 5
              done
              # (The image's own way to drop to its user: gosu, su-exec
              # in older ones.)
              as_pg() {
                if command -v gosu >/dev/null; then gosu postgres "$@"
                elif command -v su-exec >/dev/null; then su-exec postgres "$@"
                else setpriv --reuid=postgres --regid=postgres --init-groups "$@"
                fi
              }
              run=$(mktemp -d)
              chown postgres:postgres "$run"
              printf 'local all all trust\n' > "$run/hba.conf"
              as_pg pg_ctl -D "$d" -w -t 600 -l "$run/log" \
                -o "-c listen_addresses= -c unix_socket_directories=$run -c hba_file=$run/hba.conf" \
                start || { cat "$run/log" >&2; exit 1; }
              trap 'as_pg pg_ctl -D "$d" -m fast -w stop >/dev/null || cat "$run/log" >&2' EXIT
              rm -rf "${files}/${dbDir}"
              mkdir -p "${files}/${dbDir}"
              as_pg pg_dump -h "$run" -U ${db.username} -d ${db.database} \
                --format=plain --no-owner --no-privileges > "${files}/${dbDir}/${dbSql}.partial"
              mv "${files}/${dbDir}/${dbSql}.partial" "${files}/${dbDir}/${dbSql}"
            fi
          '';
        };
        # The side it reaches: the database into its own, before Nextcloud
        # starts; on every switch, the mark for Nextcloud's own steps after
        # it (where it came from).
        takeover.before =
          let
            mark = ''
              if [ -d "${files}/config" ]; then
                printf '%s\n' "$FROM" > "${files}/config/${handedMark}"
                chown "$(stat -c %u:%g "${files}/config")" "${files}/config/${handedMark}"
              fi
            '';
          in
          {
            # For nextcloud-restore (it loads it as PostgreSQL's user,
            # before Nextcloud's setup).
            native = ''
              d="${files}/${dbDir}"
              if [ "$FROM" = ${chartForm} ] && [ -s "$d/${dbSql}" ]; then
                mkdir -p "${dumps}"
                cp "$d/${dbSql}" "${dumps}/${handoverSql}.partial"
                chown --reference="${dumps}" "${dumps}/${handoverSql}.partial"
                mv "${dumps}/${handoverSql}.partial" "${dumps}/${handoverSql}"
              fi
              rm -rf "''${d:?}"
              ${mark}
            '';
            # Into the chart's database, replacing what it had (a switch
            # back from native: its older copy).
            kubernetes = ''
              d="${files}/${dbDir}"
              if [ "$TO" = ${chartForm} ] && [ -s "$d/${dumpFile}" ]; then
                ${pgEnv}
                echo "Loading Nextcloud's database, handed over from its native side, into $PGDATABASE on $PGHOST"
                dropdb --if-exists --force --maintenance-db=postgres "$PGDATABASE"
                createdb --maintenance-db=postgres --owner="$PGUSER" "$PGDATABASE"
                pg_restore --no-owner --no-privileges --exit-on-error --single-transaction --dbname="$PGDATABASE" "$d/${dumpFile}"
              fi
              rm -rf "''${d:?}"
              ${mark}
            '';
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
  # The official library/nextcloud image's own layout (chartDir above,
  # mounted whole: the same single volume a Docker Compose setup typically
  # binds there too) needs no override. Other distributions (the Nextcloud
  # AIO appliance, linuxserver.io's own image) lay files out differently
  # enough that getting it wrong would silently corrupt an install: left
  # out until that's researched properly, rather than guessed at. Its
  # database is PostgreSQL, a server, not a plain file: meta.dbRestore
  # above is its load path (nextcloud-restore). After an import, the same
  # step a runtime switch takes once its data is in place (nextcloud-
  # restored, native and its NixOS image; the "ops" sidecar, its chart):
  # maintenance mode off, a new data fingerprint, its files rescanned
  # (their paths may be new to this install) and its repair.
  import = {
    database = "postgres";
    # Run as root (nixlab import data, natively or in its NixOS image):
    # nextcloud-occ itself only drops to Nextcloud's own user when it's
    # run as root in a container (native.extra's wrapper above); dropping
    # it here instead works the same on both (occAs, native.extra).
    after =
      lib.concatMapStringsSep " && "
        (
          cmd:
          "setpriv --reuid=nextcloud --regid=nextcloud --init-groups env USER=nextcloud HOME=${nativeDir} nextcloud-occ ${cmd}"
        )
        [
          "maintenance:mode --off"
          "maintenance:data-fingerprint"
          "files:scan --all"
          "maintenance:repair"
        ];
  };
}
