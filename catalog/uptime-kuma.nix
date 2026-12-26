{ lib, images, ... }:

let
  port = 3001;
  # Its release, as its image's tag says ("-slim" dropped: nixpkgs builds it
  # from source, no such flavor): native follows the image (`version`
  # below), so both sides run this one.
  version = lib.removeSuffix "-slim" (
    lib.pipe images.uptime-kuma [
      (lib.splitString "@")
      lib.head
      (lib.splitString ":")
      lib.last
    ]
  );
  # Its data: /var/lib/uptime-kuma natively is /app/data in its image.
  # (Named as its volume was before volumes had names: its claim and
  # backups keep theirs.)
  data = {
    size = "2Gi";
    native = "/var/lib/uptime-kuma";
    kubernetes = "/app/data";
  };
  # What both sides start from, as Uptime Kuma's environment (natively its
  # NixOS module's settings, on Kubernetes the container's).
  settings = {
    # The gateway may be on another node, or a pod: natively the firewall
    # keeps the port to it, on Kubernetes the Service and the namespace's
    # isolation do.
    HOST = "0.0.0.0";
    PORT = toString port;
    # Its database in its data (SQLite), not a page asking anyone who comes
    # first which database to use.
    UPTIME_KUMA_DB_TYPE = "sqlite";
  };
  # Its admin account, "admin", with the generated password: Uptime Kuma
  # has no setting for it, and until it has an account its page lets anyone
  # who reaches it make the admin. So at its first start it runs on
  # localhost only (nobody else reaches it), the account is made through its
  # own setup call, and it stops; then it starts for real. Once: a mark in
  # its data says it's done (also when an admin was there already: that one
  # stays). Natively before its unit's start, on Kubernetes in an init
  # container. The same steps on both sides; where its files are differs.
  createAdmin = ''
    const { io } = require("socket.io-client");
    const password = require("fs").readFileSync(process.env.ADMIN_PASSWORD_FILE, "utf8").trim();
    // Its port as Uptime Kuma reads it (a value that isn't a number skipped).
    const port = [process.env.UPTIME_KUMA_PORT, process.env.PORT, 3001]
      .map((p) => parseInt(p))
      .find((p) => !isNaN(p));
    const done = (code, msg) => {
      console.log("uptime-kuma admin: " + msg);
      process.exit(code);
    };
    setTimeout(() => done(1, "no answer from Uptime Kuma in 10 minutes"), 600000);
    // Each try a connection of its own, given up after 15 seconds: while it
    // starts, a connection may land on its migration page (also on its
    // port), which never answers. A call made before its handlers are there
    // gets no answer either: asked again.
    let setupSent = false;
    const attempt = () => {
      const socket = io("http://127.0.0.1:" + port, {
        transports: ["websocket"],
        forceNew: true,
        reconnection: false,
        timeout: 5000,
      });
      let over = false;
      const retry = () => {
        if (over) return;
        over = true;
        socket.close();
        setTimeout(attempt, 1000);
      };
      const hung = setTimeout(retry, 15000);
      socket.on("connect_error", retry);
      socket.on("disconnect", retry);
      const ask = () =>
        socket.timeout(5000).emit("needSetup", (err, need) => {
          if (over) return;
          if (err) return ask();
          clearTimeout(hung);
          if (!need) return done(0, "an admin account is there already");
          if (setupSent) return done(1, "the account wasn't made");
          setupSent = true;
          socket.timeout(60000).emit("setup", "admin", password, (err, res) => {
            if (err) return done(1, "no answer to its setup");
            res.ok ? done(0, "made the account \"admin\"") : done(1, "the account wasn't made: " + res.msg);
          });
        });
      socket.once("connect", ask);
    };
    attempt();
  '';
  adminStep =
    {
      server,
      node,
      appDir,
      passwordFile,
    }:
    ''
      set -eu
      mark="''${DATA_DIR%/}/.nixlab-admin"
      if [ -e "$mark" ]; then exit 0; fi
      cd ${appDir}
      echo "uptime-kuma admin: its first start, on localhost only"
      HOST=127.0.0.1 UPTIME_KUMA_HOST=127.0.0.1 ${server} &
      pid=$!
      rc=0
      ADMIN_PASSWORD_FILE=${passwordFile} ${node} -e ${lib.escapeShellArg createAdmin} || rc=$?
      kill "$pid" 2>/dev/null || true
      wait "$pid" || true
      if [ "$rc" -eq 0 ]; then : > "$mark"; fi
      exit "$rc"
    '';
  # The settings the two sides share (parity), as the environment has them.
  shared = lib.attrNames settings;
  sharedOf = env: lib.filterAttrs (n: _: lib.elem n shared) env;
  # Where it listens: UPTIME_KUMA_HOST over HOST.
  listenOf = env: env.UPTIME_KUMA_HOST or env.HOST or null;
  noSlash = lib.removeSuffix "/";
in
{
  # The image is the source of truth (Renovate bumps its tag): nixpkgs'
  # uptime-kuma lags behind it, so natively its package is overridden to the
  # same release (app.nativePackage), from its GitHub tag, by the hashes
  # `nix run .#fix` writes (pins/lock.json native.uptime-kuma).
  version = {
    follows = "image";
    tagSuffix = "-slim";
    sources.uptime-kuma = {
      owner = "louislam";
      repo = "uptime-kuma";
      npm = true;
    };
    override =
      {
        pkgs,
        version,
        sources,
      }:
      # npmDeps given directly (not npmDepsHash alone): its default would
      # vendor the pinned nixpkgs' own npmDepsHash against this newer
      # source, which mismatches.
      pkgs.uptime-kuma.overrideAttrs (_: {
        inherit version;
        inherit (sources.uptime-kuma) src npmDeps;
      });
  };
  meta = {
    category = "Monitoring";
    title = "Uptime Kuma";
    icon = "uptime-kuma";
    description = "Watch your sites and services, with notifications when one goes down. Its account \"admin\" is made at its first start: its password is `nixlab secrets get uptime_kuma_admin_account_password` (change it in its settings after, if you like).";
    homepage = "https://github.com/louislam/uptime-kuma";
    health = "/";
    exposure = "lan";
    # Full runtime switching: native + Kubernetes (its image), handover and
    # parity, both below (docs/catalog-entries.md, "Catalog tiers").
    tier = "popular";
  };
  # The admin account's password: generated (the Secret
  # uptime-kuma-admin-account, the value uptime_kuma_admin_account_password).
  secrets.admin-account.password.generate = 24;
  volumes.app-data = data;
  native = {
    inherit port;
    nixos = _: {
      services.uptime-kuma = {
        enable = true;
        inherit settings;
      };
    };
    # Its admin account at its first start (above), the password read with
    # LoadCredential. (Only with the service on: apps.uptime-kuma.native can
    # turn it off.)
    extra =
      app:
      { config, pkgs, ... }:
      let
        cfg = config.services.uptime-kuma;
      in
      lib.mkIf cfg.enable {
        # The same release as the image (version above): nixpkgs' own
        # uptime-kuma lags behind it.
        services.uptime-kuma.package = app.nativePackage pkgs;
        systemd.services.uptime-kuma.serviceConfig = {
          LoadCredential = [ "admin-password:${app.secretFiles.admin-account.password}" ];
          ExecStartPre = [
            "${pkgs.writeShellScript "uptime-kuma-admin" (adminStep {
              server = "${cfg.package}/bin/uptime-kuma-server";
              node = "${pkgs.nodejs}/bin/node";
              appDir = "${cfg.package}/lib/node_modules/uptime-kuma";
              passwordFile = ''"$CREDENTIALS_DIRECTORY/admin-password"'';
            })}"
          ];
          # Its first start runs its database's migrations twice over.
          TimeoutStartSec = "15min";
        };
      };
  };
  # Its official image (the slim one) as its own unprivileged user, node
  # (uid 1000: the image's files are its, and nothing in it starts as root
  # to hand them over), with its data in /app/data.
  kubernetes =
    app:
    let
      env = settings // {
        DATA_DIR = "/app/data/";
      };
      passwordFile = app.secretFiles.admin-account.password;
      noPrivileges = {
        allowPrivilegeEscalation = false;
        capabilities.drop = [ "ALL" ];
      };
    in
    {
      image = images.uptime-kuma;
      runAsUser = 1000;
      # Its ping monitors: the image's ping carries a file capability
      # (NET_RAW), which can't even start without it in the bounding set.
      # Left there only: as uid 1000 without privilege escalation it's never
      # held (ping gets nothing from its file), and ping uses an ICMP socket,
      # allowed for its group below.
      container.securityContext = noPrivileges // {
        capabilities = {
          drop = [ "ALL" ];
          add = [ "NET_RAW" ];
        };
      };
      # No variables for the namespace's Services: the Service uptime-kuma
      # would give it UPTIME_KUMA_PORT=tcp://..., one of its own settings.
      pod.enableServiceLinks = false;
      pod.securityContext.sysctls = [
        {
          name = "net.ipv4.ping_group_range";
          value = "1000 1000";
        }
      ];
      inherit env;
      # (After the runtime switch's restore, which comes first.)
      initContainers = [
        {
          name = "admin";
          image = images.uptime-kuma;
          command = [
            "sh"
            "-c"
            (adminStep {
              server = "node server/server.js";
              node = "node";
              appDir = "/app";
              inherit passwordFile;
            })
          ];
          env = lib.mapAttrsToList (name: value: { inherit name value; }) env;
          # Its data volume (webApp names it after its path) and its
          # Secret, as the app's container has them.
          volumeMounts = [
            {
              name = "uptime-kuma-app-data";
              mountPath = "/app/data";
            }
            {
              name = "secret-admin-account";
              mountPath = dirOf passwordFile;
              readOnly = true;
            }
          ];
          securityContext = noPrivileges;
        }
      ];
    };
  # Both sides: the same address, port and database, its data, the admin
  # account made at the first start (its setup page never open to others),
  # and the port reached only through the gateway (natively the module
  # doesn't open it in the firewall: the platform opens it to the gateway;
  # on Kubernetes no host port or host network, behind the namespace's
  # isolation).
  parity = {
    native =
      config:
      let
        env = config.services.uptime-kuma.settings;
        svc = config.systemd.services.uptime-kuma.serviceConfig;
      in
      sharedOf env
      // {
        # Both sides the same release (version above, "-slim" aside: the
        # image's own flavor, not a different Uptime Kuma). A mismatch
        # here means the native override (version.override) and the image
        # drifted apart.
        inherit (config.services.uptime-kuma.package) version;
        listen = listenOf env;
        # Where its data is, on Kubernetes' terms (its volume).
        dataDir = if noSlash env.DATA_DIR == data.native then data.kubernetes else noSlash env.DATA_DIR;
        adminSetup =
          if
            lib.any (lib.hasInfix "uptime-kuma-admin") (lib.toList (svc.ExecStartPre or [ ]))
            && lib.any (lib.hasPrefix "admin-password:") (lib.toList (svc.LoadCredential or [ ]))
          then
            "closed"
          else
            "open";
        reachedBy =
          if
            !config.networking.firewall.enable
            || lib.elem (lib.toInt env.PORT) config.networking.firewall.allowedTCPPorts
          then
            "anyone"
          else
            "gateway";
      };
    kubernetes =
      k:
      let
        inherit (k) args;
        env = args.env or { };
      in
      sharedOf env
      // {
        # The image's own tag (version above, "-slim" dropped).
        inherit version;
        listen = listenOf env;
        dataDir = noSlash (env.DATA_DIR or "/app/data");
        adminSetup =
          if
            lib.any (c: lib.any (lib.hasInfix ".nixlab-admin") (c.command or [ ])) (args.initContainers or [ ])
          then
            "closed"
          else
            "open";
        reachedBy =
          if
            !(args.isolation or true)
            || (args.pod.hostNetwork or false)
            || lib.any (p: p ? hostPort) (args.container.ports or [ ])
          then
            "anyone"
          else
            "gateway";
      };
  };
  # Its own image's layout (data above) needs no override; the project
  # publishes the only maintained image (no linuxserver.io or hotio build
  # exists). Its database (kuma.db, SQLite) is a plain file in that one
  # volume: carried with it, no load step of its own.
  import.database = "sqlite";
}
