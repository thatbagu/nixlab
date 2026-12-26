# { lib, images, ... }: both the NixOS module (natively, or as a NixOS
# image on Kubernetes) and the official images and chart (on Kubernetes),
# at the same release as nixpkgs' immich (version.follows = "nixpkgs"
# below): Immich's own build (pnpm, its machine-learning half, vendored
# imagemagick/libheif/libraw sources) is too involved to override safely at
# an arbitrary tag, the way catalog/jellyfin.nix overrides a .NET build;
# nixpkgs already pins a matching PostgreSQL vector extension (VectorChord,
# pgvecto.rs's successor, removed from nixpkgs) for its immich, so following
# nixpkgs keeps that pairing for free instead of redoing it ourselves.
{ lib, images, ... }:

let
  port = 2283;
  # nixpkgs' own services.immich leaves "immich" a dynamically-allocated
  # system user (no entry in nixos/modules/misc/ids.nix, unlike e.g.
  # home-assistant's "hass"): fine for a host that keeps its own
  # /var/lib/nixos/uid-map, but the NixOS image (the default Kubernetes
  # side, lib/catalog/oci.nix) has no such state to persist it across a
  # rebuild or even a restart, so nothing can rely on it staying the same
  # uid from one boot to the next. Pinned here instead (native.nixos
  # below), the same reasoning nixpkgs' own ids.nix already applies to
  # services it can't leave dynamic, so `library`'s owner.kubernetes
  # always matches whoever restored data is handed to.
  immichUid = 10000;
  # Its release, read from the pinned server image's own tag ("v<version>":
  # immich-app/immich's docker tag convention). `nix run .#fix` moves this
  # pin with nixpkgs' immich (version.follows below); Renovate doesn't.
  immichVersion = lib.removePrefix "v" (
    lib.pipe images.immich [
      (lib.splitString "@")
      lib.head
      (lib.splitString ":")
      lib.last
    ]
  );
  immichTag = "v${immichVersion}";
  # Its machine-learning half: the same release, but a different
  # repository (pins/default.nix images.immich-machine-learning), so it
  # isn't moved by the mechanism above: pin it there too (by digest), at
  # this same tag, whenever images.immich moves. Caught here, not run
  # silently at the wrong release.
  mlTag =
    let
      t = lib.pipe images.immich-machine-learning [
        (lib.splitString "@")
        lib.head
        (lib.splitString ":")
        lib.last
      ];
    in
    if t == immichTag then
      t
    else
      throw "catalog/immich.nix: pins/default.nix images.immich-machine-learning (${t}) isn't images.immich's release (${immichTag}): pin ghcr.io/immich-app/immich-machine-learning:${immichTag} too (by digest), then run `nix run .#fix`.";

  # Its data: photos and videos, large and backed up. Natively
  # /var/lib/immich (the module's StateDirectory, also its mediaLocation
  # default); as a NixOS image (the default Kubernetes side), the same
  # local path either way, like modelCache's and database's below. Only
  # its (opt-in) chart has no way to make this volume itself ("library" in
  # its own values, at /data: catalog/handover/immich.nix gives it
  # nixlab's claim directly) - found testing the generic VM test's own
  # runtime switch, the first one to ever put this entry's Kubernetes side
  # through it: hard-coded to /data regardless, it left the claim its data
  # was actually restored into unmounted where the NixOS image's own
  # mediaLocation (/var/lib/immich) looks for it, which stayed empty.
  library = app: {
    size = app.librarySize;
    native = "/var/lib/immich";
    kubernetes = if (app.kubernetesSide or "nixosImage") == "chart" then "/data" else "/var/lib/immich";
    # The NixOS image's own "immich" (immichUid above, pinned so this
    # always matches it): without it, the takeover's restore leaves the
    # library owned by whoever ran it (the retire/takeover job, not
    # immich), and the server can't read back its own marker files under
    # it ("Failed to read (.../.immich): EACCES" - found testing the
    # generic VM test's runtime switch).
    owner.kubernetes = "${toString immichUid}:${toString immichUid}";
  };
  # Its machine-learning half's model cache: rebuilt from the internet if
  # it's lost, so kept but not backed up. As a NixOS image (the default
  # Kubernetes side), the same local path either way: a real claim, like
  # catalog/nextcloud.nix's volumes with its own nativeOnly. Only its
  # (opt-in) chart leaves it to its own machine-learning pod's emptyDir
  # instead (kubernetes = null there: no claim of nixlab's for it).
  modelCache = {
    size = "10Gi";
    native = "/var/cache/immich";
    backup = false;
  };
  # Its PostgreSQL, with the VectorChord vector extension: natively, and
  # as a NixOS image, nixpkgs' own services.postgresql (its extensions
  # below), the same local path either way, so it's carried the same as
  # any other volume there. Only its (opt-in) chart keeps it elsewhere
  # (nixlab.database, next to the chart, with its own image:
  # images.immich-postgres, PostgreSQL built with VectorChord, which the
  # platform's plain images.postgres isn't; kubernetes = null here, like
  # modelCache's). A live-files backup (crash-consistent), not a pg_dump
  # like catalog/nextcloud.nix's: this database holds metadata Immich can
  # rebuild (faces, thumbnails), not Nextcloud's only copy of users'
  # files, so the simpler backup is enough.
  database = {
    size = "10Gi";
    native = "/var/lib/postgresql";
  };

  # Single sign-on: made through Immich's own API (it has no config
  # setting that doesn't also freeze every other system setting to a
  # file), the same account and the same provider on both sides.
  adminEmail = "admin@immich.local";
  adminName = "nixlab";
  oauthOf = sso: {
    enabled = true;
    issuerUrl = "${sso.issuer}/.well-known/openid-configuration";
    inherit (sso) clientId;
    scope = "openid email profile";
    autoRegister = true;
  };
  # Makes the admin account (once: /api/auth/admin-sign-up refuses a
  # second one), the password generated (secrets.admin-account below): the
  # same REST call nixlab drives on both sides, as catalog/jellyfin.nix
  # drives Jellyfin's own wizard.
  adminScript =
    { passwordFile }:
    ''
      code=$(curl -s -o /tmp/immich-admin.json -w '%{http_code}' -X POST "$base/api/auth/admin-sign-up" \
        -H 'Content-Type: application/json' \
        -d "$(jq -n --arg e ${lib.escapeShellArg adminEmail} --arg n ${lib.escapeShellArg adminName} --arg p "$(cat ${passwordFile})" '{email:$e,name:$n,password:$p}')")
      if [ "$code" = 201 ]; then
        echo "immich admin: made the account ${adminEmail}"
      # Immich 4 (server/src/services/base.service.ts, requireSetupAvailable,
      # gated in front of the route itself now: server/src/middleware/
      # auth.guard.ts's `setup: true`) renamed this message; v3's was "The
      # server already has an admin" (server/src/services/auth.service.ts).
      # Still the same underlying state either way (SystemMetadataKey.Setup),
      # so still HTTP 400 regardless of which admin (or none) the body names.
      elif [ "$code" = 400 ] && grep -q 'Admin setup is not available' /tmp/immich-admin.json; then
        : # an admin account is there already
      else
        echo "immich admin: its setup didn't take (HTTP $code): $(cat /tmp/immich-admin.json)" >&2
        exit 1
      fi
    '';
  # Logs in as the admin account above, then PUTs its whole system
  # configuration back with the provider's oauth section replaced
  # (Immich's API takes it whole, not one section at a time: GET, change,
  # PUT). Never failing the rest: Immich works without it.
  ssoScript =
    { passwordFile, sso }:
    ''
      token=$(curl -sf -X POST "$base/api/auth/login" -H 'Content-Type: application/json' \
        -d "$(jq -n --arg e ${lib.escapeShellArg adminEmail} --arg p "$(cat ${passwordFile})" '{email:$e,password:$p}')" \
        | jq -r .accessToken) || { echo "immich sso: couldn't log in as ${adminEmail}" >&2; exit 0; }
      secret=$(cat ${sso.secretFile})
      curl -sf -H "Authorization: Bearer $token" "$base/api/system-config" \
        | jq --argjson oauth ${lib.escapeShellArg (builtins.toJSON (oauthOf sso))} --arg secret "$secret" \
            '.oauth = ($oauth + { clientSecret: $secret })' \
        | curl -sf -X PUT -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d @- "$base/api/system-config" >/dev/null \
        && echo "immich sso: its single sign-on is set" \
        || echo "immich sso: couldn't set its system configuration" >&2
    '';
in
{
  # nixpkgs' immich is the source of truth: the image's tag is its version
  # (set by `nix run .#fix`, never bumped by Renovate).
  version = {
    follows = "nixpkgs";
    tagPrefix = "v";
  };
  meta = {
    category = "Media";
    title = "Immich";
    icon = "immich";
    description = "Back up and browse your photos and videos, with face recognition and search. The account \"${adminName}\" (email ${adminEmail}) is made at its first start: its password is `nixlab secrets get immich_admin_account_password`.";
    homepage = "https://immich.app";
    health = "/api/server/ping";
    exposure = "lan";
    # Single sign-on (sso.enable): "Login with VPN" on the login page.
    sso.redirectPaths = [
      "/auth/login"
      "/user-settings"
    ];
    # Full runtime switching: native + Kubernetes (its NixOS image by
    # default, its chart opt-in below), handover and parity, both below
    # (docs/catalog-entries.md, "Catalog tiers").
    tier = "popular";
    # Its Kubernetes side is opt-in (apps.immich.kubernetesSide = "chart",
    # below): a NixOS image stays the default and the fallback
    # (apps.immich.nixosImage) because the chart's database can't be
    # carried to or from native yet (catalog/handover/immich.nix): a NixOS
    # image can, being the same NixOS configuration either way, the same
    # reasoning as catalog/nextcloud.nix's (there, parity not yet proven;
    # here, the switch itself).
    kubernetesOptIn = true;
  };
  # The admin account's password: generated (the Secret
  # immich-admin-account, the value immich_admin_account_password).
  secrets.admin-account.password.generate = 24;
  # tests/generate/catalog.nix's own generic VM test packs entries by what
  # they declare needing (tests.resources), never by their volumes
  # (librarySize below, ~100Gi, is disk, not memory): PostgreSQL, Redis,
  # the server and machine-learning, all in one NixOS-image pod, want more
  # than a shared bucket's share, so its own declared need alone (over half
  # a bucket's whole capacity) already puts it in a bucket of its own,
  # with nothing else to starve or be starved by. Still covered by its own
  # VM test too (tests/vm/catalog-immich.nix): what the generic one never
  # does for any entry, an authenticated API call.
  tests.resources = {
    memoryMi = 8192;
    cores = 2;
  };
  settings = {
    librarySize = lib.mkOption {
      type = lib.types.str;
      default = "100Gi";
      description = "The size of its library (photos and videos) on Kubernetes.";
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
        of its own), or "chart" (the official immich-app/immich-charts
        chart, opt-in: its database can't be carried to or from native yet,
        docs/catalog-entries.md). Changing this setting while Immich runs
        on Kubernetes isn't a runtime switch: go through native.
      '';
    };
  };
  # On its (opt-in) chart, its model cache and its database aren't at
  # these local paths at all (catalog/nextcloud.nix's chart/nativeOnly is
  # the same idea): no claim of nixlab's for either there.
  volumes =
    app:
    let
      chart = (app.kubernetesSide or "nixosImage") == "chart";
      nativeOnly = lib.optionalAttrs chart { kubernetes = null; };
    in
    {
      var-lib-immich = library app;
      var-cache-immich = modelCache // nativeOnly;
      var-lib-postgresql = database // nativeOnly;
    };
  native = {
    inherit port;
    unit = "immich-server";
    # Its database's own units, gated the same way catalog/nextcloud.nix's
    # are: postgresql-setup's initdb could otherwise run (and make a
    # fresh, empty cluster) before a node move's takeover has classified
    # the volume.
    handoverUnits = [
      "postgresql-setup"
      "postgresql"
    ];
    nixos = app: {
      services.immich = {
        enable = true;
        host = "0.0.0.0";
        inherit port;
        mediaLocation = (library app).native;
      };
      # A cache: nothing to keep (catalog/nextcloud.nix's
      # services.redis.servers.nextcloud.save = [] is the same idea).
      services.redis.servers.immich.save = [ ];
    };
    extra =
      app:
      {
        config,
        pkgs,
        lib,
        ...
      }:
      let
        cfg = config.services.immich;
        sso = app.sso or null;
      in
      lib.mkIf cfg.enable {
        # Pinned (immichUid above): the NixOS image rebuilds this user
        # fresh every time, with nothing persisted to keep nixpkgs' own
        # dynamic allocation the same uid twice running. Behind the same
        # `cfg.enable` as nixpkgs' own `users.users.immich` (services'
        # own module, mkIf cfg.enable): unconditional, it outlived
        # services.immich.enable = false (the generic VM test's runtime
        # switch forces every member off on the system it's building for
        # the other side), leaving `users.users.immich` with only a uid
        # and neither isSystemUser nor a group - nixpkgs' own assertions
        # caught it ("Exactly one of ... isSystemUser and ... isNormalUser
        # must be set").
        users.users.immich.uid = immichUid;
        users.groups.immich.gid = immichUid;
        # ProtectHome (the module's own commonServiceConfig) leaves this
        # service no real $HOME (systemd's own placeholder for one,
        # /var/empty, is read-only): gunicorn (machine-learning's own
        # server) writes a control socket under $HOME/.gunicorn now, which
        # failed there ("Operation not permitted"). /var/cache/immich is
        # already this service's own writable directory (CacheDirectory,
        # XDG_CACHE_HOME above it).
        systemd.services.immich-machine-learning.environment.HOME = "/var/cache/immich";
        systemd.services.immich-admin = {
          description = "Make Immich's admin account, and its single sign-on";
          after = [ "immich-server.service" ];
          requires = [ "immich-server.service" ];
          wantedBy = [ "multi-user.target" ];
          path = [
            pkgs.curl
            pkgs.jq
            pkgs.coreutils
            pkgs.gnugrep
          ];
          serviceConfig = {
            Type = "oneshot";
            LoadCredential = "admin-password:${app.secretFiles.admin-account.password}";
            # Its first start also runs its database's migrations.
            TimeoutStartSec = "15min";
          };
          script = ''
            set -eu
            base=http://127.0.0.1:${toString port}
            for _ in $(seq 1 150); do
              curl -fsS "$base/api/server/ping" >/dev/null 2>&1 && break
              sleep 2
            done
            ${adminScript { passwordFile = ''"$CREDENTIALS_DIRECTORY/admin-password"''; }}
            ${lib.optionalString (sso != null) (ssoScript {
              passwordFile = ''"$CREDENTIALS_DIRECTORY/admin-password"'';
              inherit sso;
            })}
          '';
        };
      };
  };
  # Its official images (server, machine-learning) and the official chart
  # (immich-app/immich-charts, pins/default.nix), with its own PostgreSQL
  # (nixlab.database, next to the chart) and the chart's own bundled
  # Valkey (its queue and cache: losing it is harmless, so no claim of
  # nixlab's for it either, the same choice as the model cache above).
  #
  # The chart's own default image tag (and, in newer releases,
  # IMMICH_CONFIG_MACHINE_LEARNING_URLS over the older
  # IMMICH_MACHINE_LEARNING_URL) track its own, newer appVersion: both set
  # explicitly here, to the release this entry actually runs (immichTag),
  # the same "equivalent defaults" reasoning as every other entry's
  # (docs/catalog-entries-writing.md).
  kubernetes =
    app:
    let
      sso = app.sso or null;
      db = {
        name = "immich-db";
        namespace = "immich";
        username = "immich";
        database = "immich";
        storage = database.size;
        image = images.immich-postgres;
      };
      secretName = secret: "immich-${secret}";
      secretDir = secret: "/nixlab/secrets/${secret}";
      opsScript = ''
        set -u
        base=http://127.0.0.1:${toString port}
        while true; do
          if curl -fsS "$base/api/server/ping" >/dev/null 2>&1; then
            ${adminScript { passwordFile = "${secretDir "admin-account"}/password"; }}
            ${lib.optionalString (sso != null) (ssoScript {
              passwordFile = "${secretDir "admin-account"}/password";
              inherit sso;
            })}
          fi
          sleep 3600
        done
      '';
    in
    {
      chart = "immich-app/immich";
      service = "immich-server";
      inherit port;
      database = db;
      values = {
        controllers.main.containers.main = {
          image.tag = immichTag;
          env = {
            DB_HOSTNAME = "${db.name}.${db.namespace}.svc.cluster.local";
            DB_DATABASE_NAME = db.database;
            DB_USERNAME.valueFrom.secretKeyRef = {
              inherit (db) name;
              key = "username";
            };
            DB_PASSWORD.valueFrom.secretKeyRef = {
              inherit (db) name;
              key = "password";
            };
            # The release this entry runs (immichTag above): the chart's
            # own default name for this variable (and, in newer releases,
            # its name) tracks the chart's own, newer appVersion instead.
            IMMICH_MACHINE_LEARNING_URL = "http://immich-machine-learning:${toString port}";
          };
        };
        machine-learning.controllers.main.containers.main.image.tag = mlTag;
        immich.metrics.enabled = false;
        valkey.enabled = true;
        server.controllers.main.containers = {
          ops = {
            image = images.curl-jq;
            command = [
              "sh"
              "-c"
              opsScript
            ];
            securityContext = {
              allowPrivilegeEscalation = false;
              capabilities.drop = [ "ALL" ];
            };
          };
        };
        server.persistence = {
          "${secretName "admin-account"}" = {
            enabled = true;
            type = "secret";
            name = secretName "admin-account";
            defaultMode = 256; # 0400
            # Its controller is "main" in every component's own rendered
            # context (the chart's own templates, catalog/_page.nix-style
            # merge): the "ops" container, added above, is the one that
            # reads it.
            advancedMounts.main.ops = [
              {
                path = secretDir "admin-account";
                readOnly = true;
              }
            ];
          };
        }
        // lib.optionalAttrs (sso != null) {
          "${sso.secretName}" = {
            enabled = true;
            type = "secret";
            name = sso.secretName;
            defaultMode = 256;
            advancedMounts.main.ops = [
              {
                path = dirOf sso.secretFile;
                readOnly = true;
              }
            ];
          };
        };
      };
    };
  # Both sides: the same release (immichTag above: a newer server migrates
  # the database forward, and an older one then refuses it, the same
  # reasoning as catalog/nextcloud.nix's), the admin setup never open to
  # whoever arrives first (both drive the same REST call), and the port
  # reached only through the gateway (natively the module doesn't open its
  # own firewall port; on Kubernetes no host port or host network, behind
  # the namespace's isolation).
  parity = {
    native =
      config:
      let
        cfg = config.services.immich;
      in
      {
        version = "v${cfg.package.version}";
        adminSetup = "closed";
        reachedBy =
          if
            !config.networking.firewall.enable
            || cfg.openFirewall
            || lib.elem cfg.port config.networking.firewall.allowedTCPPorts
          then
            "anyone"
          else
            "gateway";
      };
    kubernetes =
      k:
      let
        inherit (k) args;
      in
      {
        version = args.values.controllers.main.containers.main.image.tag;
        adminSetup = "closed";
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
  # ghcr.io/immich-app/immich-server's own layout (library above, at /data
  # when its chart is picked: the same path its chart's own
  # existingClaim takes, catalog/handover/immich.nix) needs no override;
  # no other maintained distribution of it exists. Its database
  # (PostgreSQL with the VectorChord extension) is a server, not a plain
  # file, kept local on both sides (database above): import.database isn't
  # declared yet (no load path exists for it: catalog/handover/immich.nix's
  # own move.enable = false says the same about a runtime switch to its
  # chart, for the same reason).
}
