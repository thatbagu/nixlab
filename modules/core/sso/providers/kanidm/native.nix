# Kanidm without Kubernetes (contract.nix capabilities.native = true, like
# Authelia's): nixpkgs' services.kanidm.server, on the gateway's node (the
# same node Authelia's and oauth2-proxy's forward-auth run on), at
# https://auth.<domain>.
#
# Kanidm refuses plain HTTP on its own listener: a self-generated
# certificate (openssl, like the lab's own CA - never a secret in git)
# gives it one. The native gateway (modules/nixos/native/gateway) only
# gives a standalone provider its own site at auth.<domain> when it has a
# forward-auth endpoint of its own (Authelia's): Kanidm has none
# (contract.nix forwardAuth = null, the same as Dex's), so this file adds
# that site itself, reverse-proxying to Kanidm's own HTTPS with its
# certificate unverified (self-generated, never anyone else's to check).
#
# Provisioning is the same as kubernetes.nix's, as systemd oneshots
# instead of init containers and sidecars: `kanidmd` against the database
# directly, offline (domain rename, then idm_admin's password - it
# already exists, Kanidm's own built-in), then `kanidm` against its live
# API once it's up (every person, made there - it doesn't exist before
# that - then given its generated password Kanidm's own way, a reset
# token exchanged for a credential-update session, never a plain "set
# password"; OAuth2 clients, every one public: Kanidm never reads an
# admin-supplied secret back either).
{
  lib,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  derived,
  nixlab,
  secretsDir ? null,
  ...
}:

let
  service = (import ./contract.nix { inherit lib; }).service derived;
  inherit (service) port;
  here =
    derived.core.gateway.node == hostname && derived.ssoProvider == "kanidm" && derived.features.sso;
  host = derived.sso.host;
  instance = "main";
  # nixpkgs' own package has no default (its mkPackageOption: "Must be
  # set to an explicit version"; `pkgs.kanidm` alone throws, "removed"):
  # the newest this nixpkgs pin has (flake.lock) - 1.12, matching
  # pins/default.nix's kanidm-server image for once (nixpkgs usually lags
  # upstream's own releases here, same as any other versioned package;
  # kanidm_1_10 and kanidm_1_11 are both already end-of-life, removed).
  package = pkgs.kanidm_1_12;
  stateDir = "/var/lib/kanidm-${instance}";
  tlsDir = "${stateDir}/tls";
  # nixpkgs' own db_path is read-only (always /var/lib/<dbStateDirectory>/
  # kanidm.db - its own StateDirectory, never settable, even to its own
  # default): left out of serverSettings (services.kanidm.server.settings,
  # below - setting it there, even to this, is the same conflict), added
  # back only in this file's own copy of the config (environment.etc,
  # below), which still needs it (kanidmd itself refuses to start
  # without one: "No db_path set in configuration").
  dbStateDirectory = "kanidm";
  dbPath = "/var/lib/${dbStateDirectory}/kanidm.db";
  serverSettings = {
    version = "2";
    bindaddress = "127.0.0.1:${toString port}";
    domain = host;
    origin = "https://${host}";
    tls_chain = "${tlsDir}/cert.pem";
    tls_key = "${tlsDir}/key.pem";
    log_level = "info";
    role = "WriteReplica";
  };
  serverConfig = "/etc/kanidm-${instance}/server.toml";
  # Where kanidm-recover.service (below) finds the password `recover-
  # account` generated (RuntimeDirectory, owned by kanidm.service's own
  # user, below - /run, never persisted: kanidm-provision.service, on
  # the same boot, is the only reader).
  idmAdminPasswordFile = "/run/kanidm-${instance}/idm-admin-password";
  kanidmd = "${package}/bin/kanidmd";
  # `scripting`: kanidmd's own non-interactive mode (scripted output, no
  # colour/paging), like nixpkgs' own module uses for recover-account
  # from 1.9 on - domain rename (below) never takes it.
  kanidmdScripting = "${kanidmd} scripting";
  cli = "https://127.0.0.1:${toString port}";
  # Its own self-generated certificate's CA (kanidm-tls-cert's own, below:
  # a self-signed one is its own trust anchor) - that cert's SAN includes
  # 127.0.0.1 too, so this verifies properly instead of skipping
  # hostname/certificate checks (kanidm/tools' own --ca, KANIDM_CA_PATH).
  kanidmCli = "${package}/bin/kanidm --url ${cli} --ca ${tlsDir}/cert.pem";

  identities = lib.unique (
    lib.mapAttrsToList (n: u: derived.sso.identityOf n u) (
      lib.filterAttrs (_: u: u.enabled or false) derived.wireguardUsers
    )
  );
  passwordSecret = id: "nixlab-kanidm-password-${lib.toLower id}";

  # nixlab.sso.clients, keyed by id - never a plain list (the same as
  # kubernetes.nix reads it).
  clients = nixidyEnv.config.nixlab.sso.clients;
  clientIds = lib.attrNames clients;
  # Kanidm rejects anything else ("Invalid Url"): nixlab.net.originOf,
  # never a redirect URI's own scheme alone (the same as kubernetes.nix's).
  originOf = c: nixlab.net.originOf (lib.head c.redirectURIs);
  localhostRedirect = c: lib.hasInfix "://localhost" (lib.head c.redirectURIs);

  secretKey = name: {
    sopsFile = secretsDir + "/kanidm/kanidm.yaml";
    format = "yaml";
    key = "stringData/${name}";
  };
in
{
  config = lib.mkIf here {
    sops.secrets = lib.mkIf (secretsDir != null) (
      lib.listToAttrs (
        map (id: lib.nameValuePair (passwordSecret id) (secretKey "password-${id}")) identities
      )
    );

    # Its own (TLS) and nixpkgs' own database directory (db_path, read-
    # only: always /var/lib/<StateDirectory>, never this file's stateDir).
    nixlab.persist.directories = {
      ${stateDir} = { };
      "/var/lib/${dbStateDirectory}" = { };
    };

    environment.etc."kanidm-${instance}/server.toml".text = lib.concatStrings (
      lib.mapAttrsToList (k: v: ''${k} = "${v}"${"\n"}'') (serverSettings // { db_path = dbPath; })
    );

    systemd.services.kanidm-tls-cert = {
      description = "Kanidm's own certificate (self-generated, never anyone else's)";
      before = [ "kanidm.service" ];
      requiredBy = [ "kanidm.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # kanidm.service (below) reads this key as its own user (not
        # root) - recent openssl always creates -keyout at 0600, so
        # anyone else's read of it, root's own default included, is a
        # permission error (kanidmd's own: "Failed to configure TLS
        # acceptor ... PermissionDenied"). StateDirectory (not a plain
        # mkdir -p): stateDir needs to exist, owned by that user, before
        # this can create tlsDir under it.
        StateDirectory = "kanidm-${instance}";
        User = "kanidm";
        Group = "kanidm";
      };
      script = ''
        set -eu
        mkdir -p ${tlsDir}
        if [ ! -s ${tlsDir}/cert.pem ]; then
          ${lib.getExe' pkgs.openssl "openssl"} req -x509 -newkey rsa:2048 -nodes -days 3650 \
            -subj "/CN=${host}" -addext "subjectAltName=DNS:${host},IP:127.0.0.1" \
            -addext "basicConstraints=critical,CA:FALSE" \
            -keyout ${tlsDir}/key.pem -out ${tlsDir}/cert.pem
        fi
      '';
    };

    # Renaming its domain is offline (kanidmd against the database
    # directly), safe before the server has ever started, unlike
    # recovering idm_admin's password (below): kanidm/server 1.10's own
    # `recover-account` (checked against its source, server/daemon/src/
    # main.rs: submit_admin_req_json/_human) always connects to
    # kanidmd's own admin socket (adminbindpath) - never offline, so it
    # needs the server already running (kanidm.service, below).
    systemd.services.kanidm-domain-rename = lib.mkIf (secretsDir != null) {
      description = "Rename Kanidm's domain, offline, before its first start";
      before = [ "kanidm.service" ];
      requiredBy = [ "kanidm.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # The database's own directory (nixpkgs' db_path, read-only):
        # kanidm.service (below) manages the same one, but it hasn't
        # started yet (Before=kanidm.service) - this needs it to exist
        # first, owned by the same user either unit writes the database
        # as (kanidm.service's own, hardcoded there: not a NixOS option
        # to read, unlike Authelia's services.authelia.instances.*.user).
        StateDirectory = dbStateDirectory;
        User = "kanidm";
        Group = "kanidm";
      };
      script = ''
        set -eu
        ${kanidmd} domain rename -c ${serverConfig}
      '';
    };

    services.kanidm = {
      inherit package;
      server = {
        enable = true;
        settings = serverSettings;
      };
    };

    systemd.services.kanidm = lib.mkIf (secretsDir != null) {
      after = [
        "kanidm-tls-cert.service"
        "kanidm-domain-rename.service"
      ];
      requires = [
        "kanidm-tls-cert.service"
        "kanidm-domain-rename.service"
      ];
    };

    # idm_admin always exists already (Kanidm's own built-in), but
    # recovering its password needs the live server (above): Kanidm
    # never accepts a chosen one either (contract.nix) - it generates
    # one itself and returns it (kanidmd_core's own
    # handle_admin_recover_account), captured here into a RuntimeDirectory
    # file (never persisted, never a secret: a fresh one every boot,
    # like kanidm-provision.service re-reads it every boot too) instead
    # of forcing a nixlab-chosen value Kanidm would just ignore. The
    # script below never echoes `$out` except on failure (kanidmd's own
    # exit code, never its content, says which: a failed call's JSON is
    # always an error, never the password - kanidmd_core's own
    # handle_admin_recover_account again) - StandardOutput is still
    # "null" (never the journal) for this unit alone, belt and braces.
    systemd.services.kanidm-recover = lib.mkIf (secretsDir != null) {
      description = "Recover Kanidm's idm_admin password against its live admin socket";
      after = [ "kanidm.service" ];
      requires = [ "kanidm.service" ];
      path = [ pkgs.jq ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "kanidm-${instance}";
        User = "kanidm";
        Group = "kanidm";
        StandardOutput = "null";
      };
      script = ''
        set -eu
        ok=
        for _ in $(seq 1 60); do
          if out=$(${kanidmdScripting} recover-account --config-path ${serverConfig} idm_admin 2>&1); then
            ok=1
            break
          fi
          sleep 2
        done
        [ -n "$ok" ] || { echo "$out" >&2; exit 1; }
        printf '%s' "$out" | jq -r '.output' >${idmAdminPasswordFile}
        chmod 600 ${idmAdminPasswordFile}
      '';
    };

    systemd.services.kanidm-provision = lib.mkIf (secretsDir != null) {
      description = "Provision Kanidm's persons and OAuth2 clients against its live API";
      after = [
        "kanidm.service"
        "kanidm-recover.service"
      ];
      requires = [ "kanidm-recover.service" ];
      wants = [ "kanidm.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [
        pkgs.curl
        pkgs.jq
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -eu
        pass=$(cat ${idmAdminPasswordFile})
        for _ in $(seq 1 60); do
          KANIDM_PASSWORD="$pass" ${kanidmCli} login -D idm_admin && break
          sleep 2
        done
        # Kanidm's own built-in idm_all_persons carries credential_type_
        # minimum=mfa by default (server/lib/src/migration_data/*/
        # groups.rs, "MFA By Default") - every person's _credential/
        # _commit below would otherwise 500 (CU0004SessionInconsistent,
        # "MfaRequired": can_commit() rejects a password-only primary
        # credential against that policy), silently (curl's own exit
        # status ignores HTTP errors without -f, below) leaving every
        # account without any usable credential - the VM test's "alice
        # signs in" waited its own full timeout on exactly this before it
        # was caught. sso.requireMfa (default true) is the only setting
        # that may relax it, to "any" - never a hardcoded weakening here:
        # a real lab leaves it on, and only an explicit opt-out (the test
        # lab's own) drops it.
        ${lib.optionalString (!derived.sso.requireMfa) ''
          ${kanidmCli} group account-policy credential-type-minimum idm_all_persons any
        ''}
        # Each person: made through the live API (unlike idm_admin, above,
        # it doesn't exist yet to recover offline), then given its
        # generated password Kanidm's own way - never a plain "set
        # password" (no such thing exists): a reset token, exchanged for a
        # credential-update session (kanidmd_core's own routes,
        # /v1/credential/_exchange_intent, _update, _commit). curl's own
        # -f: a 500 here (the policy above, or anything else) must fail
        # this unit instead of leaving it "succeeded" with no credential
        # ever set - the VM test's own readiness gate (waitForUnit on this
        # unit) depends on that.
        ${lib.concatMapStrings (id: ''
          # `person get` on a name that doesn't exist is still Ok(None)
          # to the CLI (tools/cli/src/cli/person.rs) - "No matching
          # entries", exit 0, in every --output mode: never a failing
          # exit status, so `||` alone never ran `person create`.
          # Grepping for its own text is this CLI's only way to tell
          # the two apart.
          if ${kanidmCli} person get ${lib.escapeShellArg id} --output json 2>&1 | grep -q 'No matching entries'; then
            ${kanidmCli} person create ${lib.escapeShellArg id} ${lib.escapeShellArg id}
          fi
          token=$(${kanidmCli} person credential create-reset-token ${lib.escapeShellArg id} --ttl 600 \
            | sed -n 's/.*use-reset-token //p' | tr -d '[:space:]')
          intent=$(jq -n --arg t "$token" '$t')
          # --max-time: a hung kanidmd fails this unit instead of it
          # sitting "activating" forever with no signal - the same
          # reasoning as -f, above.
          resp=$(curl -sS -f --max-time 15 --cacert ${tlsDir}/cert.pem -X POST -H 'Content-Type: application/json' -d "$intent" ${cli}/v1/credential/_exchange_intent)
          session=$(echo "$resp" | jq -c '.[0]')
          newpass=$(cat ${config.sops.secrets.${passwordSecret id}.path})
          body=$(jq -n --arg pw "$newpass" --argjson st "$session" '[{"password": $pw}, $st]')
          curl -sS -f --max-time 15 --cacert ${tlsDir}/cert.pem -X POST -H 'Content-Type: application/json' -d "$body" ${cli}/v1/credential/_update >/dev/null
          curl -sS -f --max-time 15 --cacert ${tlsDir}/cert.pem -X POST -H 'Content-Type: application/json' -d "$session" ${cli}/v1/credential/_commit >/dev/null
        '') identities}
        ${lib.concatMapStrings (
          id:
          let
            c = clients.${id};
          in
          ''
            # `system oauth2 get` has the same "No matching entries",
            # exit 0 behaviour (tools/cli/src/cli/oauth2.rs) - the same
            # grep, above.
            if ${kanidmCli} system oauth2 get ${lib.escapeShellArg id} --output json 2>&1 | grep -q 'No matching entries'; then
              ${kanidmCli} system oauth2 create-public ${lib.escapeShellArg id} ${lib.escapeShellArg c.name} \
                ${lib.escapeShellArg (originOf c)}
              ${lib.concatMapStrings (uri: ''
                ${kanidmCli} system oauth2 add-redirect-url ${lib.escapeShellArg id} ${lib.escapeShellArg uri}
              '') c.redirectURIs}
              ${lib.optionalString (localhostRedirect c) ''
                ${kanidmCli} system oauth2 enable-localhost-redirects ${lib.escapeShellArg id}
              ''}
              ${kanidmCli} system oauth2 update-scope-map ${lib.escapeShellArg id} idm_all_persons openid profile email
            fi
          ''
        ) clientIds}
      '';
    };

    # The native gateway's own site for auth.<domain> (modules/nixos/
    # native/gateway) only exists when the selected provider has its own
    # forward-auth endpoint (Authelia's): Kanidm has none (contract.nix),
    # so it's added here instead - Caddy's internal CA for the public
    # side, Kanidm's own self-generated certificate unverified for the
    # one Caddy reaches it over (nothing else ever does).
    services.caddy.virtualHosts.${host} = {
      extraConfig = ''
        tls internal
        reverse_proxy ${cli} {
          transport http {
            tls_insecure_skip_verify
          }
        }
      '';
    };
  };
}
