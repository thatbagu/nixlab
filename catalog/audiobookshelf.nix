# { lib, images, ... }: both the NixOS module (natively, or as a NixOS
# image on Kubernetes) and its official image (ghcr.io/advplyr/
# audiobookshelf, on Kubernetes): no maintained Helm chart exists, so it's
# run directly, the way catalog/jellyfin.nix and catalog/home-assistant.nix
# run theirs.
{ lib, images, ... }:

let
  port = 8000;
  # Its account, made at its first start (adminStep below): Audiobookshelf's
  # own setup never closes on its own (whoever reaches "/init" first claims
  # it), so this races it, the same way catalog/immich.nix's own admin
  # setup does (never bound to localhost first, the way
  # catalog/jellyfin.nix's is: unlike Jellyfin's wizard, a second "/init"
  # just answers 500, "there's an account already", so losing the race
  # costs nothing but a log line).
  rootUsername = "root";
  # Its data: everything under its config and metadata directories.
  # Natively both are under /var/lib/audiobookshelf (the module's own
  # dataDir, "config" and "metadata" as its own subdirectories of it, its
  # own defaults, relative to its WorkingDirectory); its image instead
  # keeps them at /config and /metadata, two separate paths (its own
  # documented volumes), so CONFIG_PATH and METADATA_PATH are pointed at
  # subdirectories of this one claim on Kubernetes (dataEnv below): the
  # same two-directory layout either way, one claim, one restic
  # repository.
  data = {
    size = "5Gi";
    native = "/var/lib/audiobookshelf";
    kubernetes = "/data";
  };
  # Its image's own default port is 80 (its Dockerfile's own ENV PORT):
  # PORT below moves it to match `port` (the module's own default, picked
  # instead so native, binding it with no special privilege, doesn't need
  # one).
  # Its backups' directory: Audiobookshelf stores it in its own database
  # on first start and prefers that stored path afterwards, so a switch
  # between runtimes would keep the other side's path (which doesn't exist
  # there). BACKUP_PATH in the environment always wins over the stored
  # value, so both sides set their own.
  backupPath = root: "${root}/metadata/backups";
  dataEnv = {
    CONFIG_PATH = "${data.kubernetes}/config";
    METADATA_PATH = "${data.kubernetes}/metadata";
    BACKUP_PATH = backupPath data.kubernetes;
    PORT = toString port;
  };
  # Makes the root account (idempotent: "/init" answers 500 once one
  # exists), then, with single sign-on, signs in as it and PATCHes its
  # auth settings (its only way to set an OpenID Connect provider: no
  # setting of its own reads it from a file or the environment). Never
  # failing the rest: Audiobookshelf works without either. The same steps
  # natively (a oneshot unit, once Audiobookshelf itself answers) and on
  # Kubernetes (a sidecar, since Audiobookshelf's own image has neither
  # curl nor jq: images.curl-jq instead, looping the same way
  # catalog/immich.nix's own ops sidecar does).
  adminStep =
    { passwordFile, sso }:
    ''
      base=http://127.0.0.1:${toString port}
      for _ in $(seq 1 150); do
        curl -fsS "$base/healthcheck" >/dev/null 2>&1 && break
        sleep 2
      done
      code=$(curl -s -o /tmp/audiobookshelf-init.json -w '%{http_code}' -X POST "$base/init" \
        -H 'Content-Type: application/json' \
        -d "$(jq -n --arg u ${lib.escapeShellArg rootUsername} --arg p "$(cat ${passwordFile})" '{newRoot:{username:$u,password:$p}}')") || code=000
      if [ "$code" = 200 ]; then
        echo 'audiobookshelf admin: made the account "${rootUsername}"'
      elif [ "$code" = 500 ]; then
        : # a root account is there already
      else
        echo "audiobookshelf admin: its setup didn't take (HTTP $code): $(cat /tmp/audiobookshelf-init.json)" >&2
      fi
      ${lib.optionalString (sso != null) ''
        token=$(curl -sf -X POST "$base/login" -H 'Content-Type: application/json' \
          -d "$(jq -n --arg u ${lib.escapeShellArg rootUsername} --arg p "$(cat ${passwordFile})" '{username:$u,password:$p}')" \
          | jq -r '.user.accessToken') || token=""
        if [ -n "$token" ] && [ "$token" != "null" ]; then
          secret=$(cat ${sso.secretFile})
          curl -sf -X PATCH "$base/api/auth-settings" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
            -d "$(jq -n \
                --arg iss ${lib.escapeShellArg sso.issuer} \
                --arg cid ${lib.escapeShellArg sso.clientId} \
                --arg sec "$secret" \
                '{authActiveAuthMethods: ["local","openid"], authOpenIDIssuerURL: $iss, authOpenIDClientID: $cid, authOpenIDClientSecret: $sec, authOpenIDAutoRegister: true}')" \
            >/dev/null \
            && echo "audiobookshelf sso: its single sign-on is set" \
            || echo "audiobookshelf sso: couldn't set its auth settings" >&2
        else
          echo "audiobookshelf sso: couldn't log in as ${rootUsername}" >&2
        fi
      ''}
    '';
in
{
  # nixpkgs' audiobookshelf is the source of truth: the image's tag is its
  # version (set by `nix run .#fix`, never bumped by Renovate).
  version.follows = "nixpkgs";
  meta = {
    category = "Media";
    title = "Audiobookshelf";
    icon = "audiobookshelf";
    description = "Your audiobook and podcast server. Its account \"${rootUsername}\" is made at its first start: its password is `nixlab secrets get audiobookshelf_admin_account_password`.";
    homepage = "https://www.audiobookshelf.org";
    health = "/healthcheck";
    exposure = "lan";
    # Single sign-on (sso.enable): its own "Login with OpenId" button.
    sso.redirectPaths = [ "/auth/openid/callback" ];
  };
  # The root account's password: generated (the Secret
  # audiobookshelf-admin-account, the value
  # audiobookshelf_admin_account_password).
  secrets.admin-account.password.generate = 24;
  volumes.data = data;
  native = {
    inherit port;
    nixos = _: {
      services.audiobookshelf = {
        enable = true;
        # The gateway may be on another node (the firewall still keeps the
        # port to it): its module's own default, localhost only, never
        # reaches it.
        host = "0.0.0.0";
        inherit port;
      };
    };
    # Its account (above), made after it's up (a separate unit, since its
    # module has no preStart of its own to add to). Only with the service
    # on: apps.audiobookshelf.native can turn it off. BACKUP_PATH is here
    # too, not in `nixos` above: unconditional there, it outlived
    # services.audiobookshelf.enable = false (the generic VM test's
    # runtime switch forces every member off on the system it's building
    # for the other side), leaving systemd.services.audiobookshelf with
    # only an environment and no ExecStart - systemd's own "Service has no
    # ExecStart=, ExecStop=, or SuccessAction=. Refusing." (found testing
    # the generic VM test's runtime switch, the same way Immich's pinned
    # uid once did).
    extra =
      app:
      {
        config,
        pkgs,
        lib,
        ...
      }:
      lib.mkIf config.services.audiobookshelf.enable {
        systemd.services.audiobookshelf.environment.BACKUP_PATH = backupPath data.native;
        systemd.services.audiobookshelf-admin = {
          description = "Make Audiobookshelf's root account, and its single sign-on";
          after = [ "audiobookshelf.service" ];
          requires = [ "audiobookshelf.service" ];
          wantedBy = [ "multi-user.target" ];
          path = [
            pkgs.curl
            pkgs.jq
            pkgs.coreutils
          ];
          serviceConfig = {
            Type = "oneshot";
            LoadCredential = "admin-password:${app.secretFiles.admin-account.password}";
            TimeoutStartSec = "10min";
          };
          script = adminStep {
            passwordFile = ''"$CREDENTIALS_DIRECTORY/admin-password"'';
            sso = app.sso or null;
          };
        };
      };
  };
  # Its official image, as its own unprivileged user (uid 1000: any port
  # above 1024 binds without a privilege neither side has), its data at
  # the paths above.
  kubernetes =
    app:
    let
      sso = app.sso or null;
    in
    {
      image = images.audiobookshelf;
      runAsUser = 1000;
      container.securityContext = {
        allowPrivilegeEscalation = false;
        capabilities.drop = [ "ALL" ];
      };
      env = dataEnv;
      sidecars = [
        {
          name = "admin";
          image = images.curl-jq;
          # Pinned by digest (pins/default.nix), but its own tag is
          # "latest" (nothing else upstream): Kubernetes' own default
          # imagePullPolicy for that tag is Always, so every restart
          # re-pulls it instead of using what's already on the node -
          # found testing the generic VM test's runtime switch, whose
          # VMs have no internet (ImagePullBackOff, "no such host").
          imagePullPolicy = "IfNotPresent";
          command = [
            "sh"
            "-c"
            ''
              while true; do
                ${adminStep {
                  passwordFile = "/nixlab/secrets/admin-account/password";
                  inherit sso;
                }}
                sleep 3600
              done
            ''
          ];
          securityContext = {
            allowPrivilegeEscalation = false;
            capabilities.drop = [ "ALL" ];
          };
          volumeMounts = [
            {
              name = "secret-admin-account";
              mountPath = "/nixlab/secrets/admin-account";
              readOnly = true;
            }
          ]
          ++ lib.optional (sso != null) {
            name = "sso";
            mountPath = "/nixlab/secrets/sso";
            readOnly = true;
          };
        }
      ];
    };
  # Its own library (audiobooks, podcasts), added from its own UI, pointed
  # at folders of your own: not wired up here, the same as
  # catalog/jellyfin.nix's own media (docs/nas.md): nixlab has no mechanism
  # yet for a Kubernetes pod to mount one of the NAS's shares, nor, for a
  # native app, a share from a node outside the NAS. Point it at a library
  # some other way (e.g. a path already on the node, bind-mounted in
  # through apps.audiobookshelf.kubernetes.extraMounts / .native), or add
  # it once nixlab has that mechanism.
  #
  # Both sides: the same port, listening beyond localhost, the root
  # account never open to whoever arrives first for long (adminStep
  # above), and the port reached only through the gateway (natively the
  # module doesn't open its own firewall port; on Kubernetes no host port
  # or host network, behind the namespace's isolation).
  parity = {
    native =
      config:
      let
        cfg = config.services.audiobookshelf;
      in
      {
        inherit (cfg) host port;
        adminSetup = if config.systemd.services ? audiobookshelf-admin then "raced" else "open";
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
        host = "0.0.0.0";
        inherit port;
        adminSetup =
          if
            lib.any (c: lib.hasInfix "/init" (lib.concatStringsSep " " (c.command or [ ]))) (
              args.sidecars or [ ]
            )
          then
            "raced"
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
}
