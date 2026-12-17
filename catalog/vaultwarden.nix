{ lib, images, ... }:

let
  port = 8222;
  # Native follows the image (pins/default.nix images.vaultwarden, Renovate's
  # own): nixpkgs' vaultwarden lags behind it, so its package (and its web
  # vault) are overridden below (native.extra) to the same release. Its
  # SQLite database isn't safe to open with an older Vaultwarden once a
  # newer one has migrated it (a runtime switch back would be one-way
  # otherwise): parity (below) checks this stays true.
  #
  # version follows the image's tag on its own (Renovate bumps
  # pins/default.nix, this changes with it): what doesn't follow on its own
  # is the source hash and cargoHash below (nix can't be computed here; a
  # build after a bump fails with "got: sha256-...", pasted in to fix it)
  # and webVaultVersion (Vaultwarden's own release notes say which web vault
  # it bundles; this doesn't move by version arithmetic).
  version = lib.pipe images.vaultwarden [
    (lib.splitString "@")
    lib.head
    (lib.splitString ":")
    lib.last
  ];
  # The web vault 1.37.5 (version above) bundles, from its release notes
  # (https://github.com/dani-garcia/vaultwarden/releases/tag/1.37.5).
  webVaultVersion = "2026.10.1+0";
  # Its data: /var/lib/vaultwarden natively is /data in its image.
  data = {
    size = "1Gi";
    native = "/var/lib/vaultwarden";
    kubernetes = "/data";
  };
  # What both sides start from, as Vaultwarden's settings (natively its
  # NixOS module's config, on Kubernetes the container's environment).
  # Not set on either side: ADMIN_TOKEN, so the admin page (/admin) is
  # disabled; to open it, give it on the side the app runs on.
  settingsOf =
    app:
    let
      sso = app.sso or null;
    in
    {
      DOMAIN = "https://${app.host}";
      # The gateway may be on another node, or a pod: natively the firewall
      # keeps the port to it, on Kubernetes the Service and the namespace's
      # isolation do.
      ROCKET_ADDRESS = "0.0.0.0";
      ROCKET_PORT = port;
      # No sign-ups: anyone who finds the page could otherwise make an
      # account. For your first one: SIGNUPS_ALLOWED = true on the side it
      # runs on (apps.vaultwarden.native.services.vaultwarden.config, or
      # apps.vaultwarden.kubernetes.env), push, sign up, then remove it.
      SIGNUPS_ALLOWED = false;
    }
    // lib.optionalAttrs (sso != null) {
      # Signing in through SSO; new accounts still follow sign-ups.
      # Vaultwarden reads any setting from <NAME>_FILE: the client secret
      # is a file on both sides, never a value.
      SSO_ENABLED = true;
      SSO_AUTHORITY = sso.issuer;
      SSO_CLIENT_ID = sso.clientId;
    };
  # A setting as the environment has it.
  str = v: if builtins.isBool v then lib.boolToString v else toString v;
  # The defaults the two sides share (parity): the settings above, the
  # admin page, and who reaches the port.
  shared = [
    "DOMAIN"
    "ROCKET_ADDRESS"
    "ROCKET_PORT"
    "SIGNUPS_ALLOWED"
    "SSO_ENABLED"
    "SSO_AUTHORITY"
    "SSO_CLIENT_ID"
  ];
  adminKeys = [
    "ADMIN_TOKEN"
    "ADMIN_TOKEN_FILE"
    "DISABLE_ADMIN_TOKEN"
  ];
  sharedOf = c: lib.mapAttrs (_: str) (lib.filterAttrs (n: v: lib.elem n shared && v != null) c);
in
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
    inherit port;
    nixos =
      app:
      let
        sso = app.sso or null;
      in
      {
        services.vaultwarden = {
          enable = true;
          config =
            settingsOf app
            // {
              # Its state (above), kept and backed up: the module's own
              # default depends on the node's stateVersion
              # (/var/lib/bitwarden_rs before 24.11).
              DATA_FOLDER = "/var/lib/vaultwarden";
            }
            // lib.optionalAttrs (sso != null) {
              SSO_CLIENT_SECRET_FILE = "/run/credentials/vaultwarden.service/client-secret";
            };
        };
      }
      // lib.optionalAttrs (sso != null) {
        systemd.services.vaultwarden.serviceConfig.LoadCredential = "client-secret:${sso.secretFile}";
      };
    # Its unit's own directory to match, whatever the stateVersion (the
    # module sets it, so it's forced here, not a default in nixos), and
    # what an earlier nixlab left in /var/lib/bitwarden_rs (not kept across
    # reboots, nor backed up) brought over once, never over data of its own.
    # (Only with the service on: apps.vaultwarden.native can turn it off.)
    extra =
      _:
      { config, pkgs, ... }:
      lib.mkIf config.services.vaultwarden.enable {
        # The same release as the image (version, webVaultVersion above):
        # nixpkgs' own vaultwarden and its webvault lag behind it.
        services.vaultwarden =
          let
            serverSrc = pkgs.fetchFromGitHub {
              owner = "dani-garcia";
              repo = "vaultwarden";
              tag = version;
              hash = "sha256-7r4vTThc98coMIOxPA61X/A8pLiAfPVJxJlWQY8yELw=";
            };
            webVaultSrc = pkgs.fetchFromGitHub {
              owner = "vaultwarden";
              repo = "vw_web_builds";
              tag = "v${webVaultVersion}";
              hash = "sha256-CIKhdCQwx1zS8rkOtZoG9WDxtweSmrCNL6HfZXi+mM8=";
            };
          in
          {
            package = pkgs.vaultwarden.overrideAttrs (old: {
              inherit version;
              src = serverSrc;
              # cargoDeps given directly (not cargoHash alone): its default
              # vendors the *original* cargoHash (nixpkgs' own, bound once
              # when the pinned nixpkgs' vaultwarden was built), not this
              # one, so left alone it mismatches the new source.
              cargoDeps = pkgs.rustPlatform.fetchCargoVendor {
                pname = "vaultwarden";
                inherit version;
                src = serverSrc;
                hash = "sha256-onyxPAt3bVsF9Zj0Z+rnXoUA0NQLabYxxGqzhnVHz/E=";
              };
              # 1.37.5 links zstd (nixpkgs' own fix for it, after the
              # version bump): not in the pinned nixpkgs' buildInputs yet.
              buildInputs = old.buildInputs ++ [ pkgs.zstd ];
            });
            webVaultPackage = pkgs.vaultwarden.webvault.overrideAttrs (_: {
              version = webVaultVersion;
              src = webVaultSrc;
              npmDepsFetcherVersion = 2;
              # npmDeps given directly, for the same reason as cargoDeps
              # above (its default would vendor the original npmDepsHash).
              npmDeps = pkgs.fetchNpmDeps {
                name = "vaultwarden-webvault-${webVaultVersion}-npm-deps";
                src = webVaultSrc;
                fetcherVersion = 2;
                hash = "sha256-NBhII5HySIkv0bCeWjH6MknX5NMp11Gwno7RnfCKgjc=";
              };
            });
          };
        systemd.services.vaultwarden.serviceConfig = {
          StateDirectory = lib.mkForce "vaultwarden";
          ExecStartPre = [
            "+${pkgs.writeShellScript "vaultwarden-from-bitwarden-rs" ''
              old=/var/lib/bitwarden_rs new=/var/lib/vaultwarden
              if [ -e "$old/db.sqlite3" ] && [ ! -e "$new/db.sqlite3" ]; then
                echo "bringing Vaultwarden's data over from $old"
                cp -a "$old/." "$new/"
                mv "$old" "$old.moved-to-vaultwarden"
              fi
            ''}"
          ];
        };
      };
  };
  # Its official image, as an unprivileged user (it runs as any user when
  # its port is above 1024), with its data in /data.
  kubernetes =
    app:
    let
      sso = app.sso or null;
    in
    {
      image = images.vaultwarden;
      runAsUser = 1000;
      container.securityContext.capabilities.drop = [ "ALL" ];
      env =
        settingsOf app
        // {
          DATA_FOLDER = "/data";
        }
        # (The Secret sso-vaultwarden, mounted there by the platform.)
        // lib.optionalAttrs (sso != null) { SSO_CLIENT_SECRET_FILE = sso.secretFile; };
    };
  volumes = { inherit data; };
  # Both sides: the same URL, port and sign-in settings, sign-ups off, the
  # admin page closed (no admin token, here or in a file of settings), and
  # the port reached only through the gateway (natively the module doesn't
  # open it in the firewall, nor serve it with its own nginx: the platform
  # opens it to the gateway; on
  # Kubernetes no host port or host network, behind the namespace's
  # isolation).
  parity = {
    native =
      config:
      let
        cfg = config.services.vaultwarden;
      in
      sharedOf cfg.config
      // {
        # Both sides the same release (version above): an older Vaultwarden
        # refuses a newer one's migrated database. A mismatch here means
        # the native override (native.extra) and the image drifted apart.
        inherit (cfg.package) version;
        # Where its data is, on Kubernetes' terms (its volume).
        dataFolder =
          if cfg.config.DATA_FOLDER == data.native then data.kubernetes else cfg.config.DATA_FOLDER;
        adminPage =
          if lib.any (n: (cfg.config.${n} or null) != null) adminKeys || cfg.environmentFile != [ ] then
            "open"
          else
            "closed";
        reachedBy =
          if
            !config.networking.firewall.enable
            || cfg.configureNginx
            || lib.elem cfg.config.ROCKET_PORT config.networking.firewall.allowedTCPPorts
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
        # The image's own tag (version above).
        inherit version;
        dataFolder = env.DATA_FOLDER or "data";
        adminPage =
          if lib.any (n: (env.${n} or null) != null || (args.secretEnv or { }) ? ${n}) adminKeys then
            "open"
          else
            "closed";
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
}
