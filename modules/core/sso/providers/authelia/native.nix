# Authelia without Kubernetes (contract.nix capabilities.native = true,
# unlike Dex): nixpkgs' services.authelia.instances, on the gateway's node
# (gateway.node, the same node oauth2-proxy runs on for apps.<name>.auth),
# at https://auth.<domain>. The same shape as kubernetes.nix (users from
# the VPN's own (wireguardUsers), hashed passwords, OIDC clients from
# nixlab.sso.clients), generated into files nixpkgs' module reads instead
# of a ConfigMap: everything Authelia itself only ever sees as a hash
# (users' passwords, confidential clients' secrets) is still hashed by
# Authelia's own `authelia crypto hash generate`, in a oneshot before it
# starts, never written out as it was given.
#
# A module of nixlab's top-level evaluation (modules/top-level.nix): its
# NixOS module, nixlab.modules.nixos.sso.
{
  nixlab.modules.nixos.sso =
    {
      lib,
      config,
      pkgs,
      ...
    }:

    let
      # The lab, read from the top-level evaluation (this evaluation's own
      # nixlab.top option: modules/top-level.nix), not from module arguments
      # threaded in through specialArgs.
      inherit (config.nixlab.top) lab;
      hostname = config.networking.hostName;
      inherit (lab.settings._nixlab) derived;
      nixlab = lab.library;
      inherit (lab) secretsDir;
      # Its own port: defined once (contract.nix's `service`), not typed again
      # here.
      service = (import ./contract.nix { inherit lib; }).service derived;
      here =
        derived.core.gateway.node == hostname && derived.ssoProvider == "authelia" && derived.features.sso;
      inherit (derived.sso) host;
      instance = "main";
      envName = id: lib.toUpper (builtins.replaceStrings [ "-" "." ] [ "_" "_" ] id);

      rawUsers = lib.mapAttrsToList (n: u: {
        id = derived.sso.identityOf n u;
        admin = (u.group or null) == "admin";
      }) (lib.filterAttrs (_: u: u.enabled or false) derived.wireguardUsers);
      identities = lib.unique (map (u: u.id) rawUsers);
      adminIdentities = lib.unique (map (u: u.id) (lib.filter (u: u.admin) rawUsers));

      inherit (lab.render.nixlab.sso) clients;
      confidentialIds = lib.attrNames (lib.filterAttrs (_: c: !c.public) clients);

      stateDir = "/var/lib/authelia-${instance}";
      generatedDir = "${stateDir}/generated";
      oidcKeyDir = "${stateDir}/oidc";
      usersFile = "${generatedDir}/users_database.yml";
      clientsFile = "${generatedDir}/clients.yml";

      userToken = id: "__AUTHELIA_PASSWORD_${envName id}__";
      clientToken = id: "__AUTHELIA_CLIENT_SECRET_${envName id}__";

      usersYaml = builtins.toJSON {
        users = lib.listToAttrs (
          map (
            id:
            lib.nameValuePair id (
              {
                displayname = id;
                password = userToken id;
                email = "${id}@${host}";
              }
              // lib.optionalAttrs (lib.elem id adminIdentities) { groups = [ "admins" ]; }
            )
          ) identities
        );
      };
      # core/sso/default.nix's clientsAreFirstParty: every client here is
      # nixlab's own, so nobody sees Authelia's consent page (kubernetes.nix's
      # own consentMode, the same reasoning, for the other runtime).
      consentMode = if nixlab.core.sso.clientsAreFirstParty then "implicit" else "auto";
      clientOf =
        id:
        let
          c = clients.${id};
        in
        {
          client_id = id;
          client_name = c.name;
          redirect_uris = c.redirectURIs;
          consent_mode = consentMode;
          authorization_policy = "one_factor";
        }
        // (
          if c.public then
            {
              public = true;
              token_endpoint_auth_method = "none";
            }
          else
            { client_secret = clientToken id; }
        );
      clientsYaml = builtins.toJSON {
        identity_providers.oidc.clients = map clientOf (lib.attrNames clients);
      };

      # Where each generated secret's plain value is, for the oneshot to hash:
      # the same secrets/k8s/ file the cluster would use (platform/core/
      # secrets.nix's own names), unlocked here by sops-nix.
      passwordSecret = id: "nixlab-authelia-password-${lib.toLower id}";
      secretKey = name: {
        sopsFile = secretsDir + "/authelia/authelia.yaml";
        format = "yaml";
        key = "stringData/${name}";
      };
      # Authelia itself opens these four directly (nixpkgs' services.authelia:
      # sessionSecretFile, storageEncryptionKeyFile, jwtSecretFile,
      # oidcHmacSecretFile are plain environment variables, not LoadCredential=
      # - unlike oidcIssuerPrivateKeyFile, which it has none of here, the key
      # being self-generated): sops-nix's default owner (root, mode 0400)
      # isn't its own user (services.authelia.instances.${instance}.user),
      # so they need it.
      mainServiceSecret =
        name:
        secretKey name
        // {
          owner = config.services.authelia.instances.${instance}.user;
          inherit (config.services.authelia.instances.${instance}) group;
        };
    in
    {
      config = lib.mkIf here {
        sops.secrets = lib.mkIf (secretsDir != null) (
          {
            nixlab-authelia-session-secret = mainServiceSecret "session-secret";
            nixlab-authelia-storage-encryption-key = mainServiceSecret "storage-encryption-key";
            nixlab-authelia-oidc-hmac-secret = mainServiceSecret "oidc-hmac-secret";
            nixlab-authelia-reset-password-jwt-secret = mainServiceSecret "reset-password-jwt-secret";
          }
          // lib.listToAttrs (
            map (id: lib.nameValuePair (passwordSecret id) (secretKey "password-${id}")) identities
          )
          // lib.listToAttrs (
            map (
              id:
              lib.nameValuePair "nixlab-authelia-client-${lib.toLower id}" {
                sopsFile = secretsDir + "/${id}/sso-${id}.yaml";
                format = "yaml";
                key = "stringData/client-secret";
              }
            ) confidentialIds
          )
        );

        nixlab.persist.directories.${stateDir} = { };

        systemd.services.authelia-config = lib.mkIf (secretsDir != null) {
          description = "Generate Authelia's users and OIDC clients (hashed, from nixlab's secrets)";
          before = [ "authelia-${instance}.service" ];
          requiredBy = [ "authelia-${instance}.service" ];
          path = [ pkgs.authelia ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            StateDirectory = "authelia-${instance}";
          };
          script = ''
            set -eu
            mkdir -p ${oidcKeyDir} ${generatedDir}
            [ -f ${oidcKeyDir}/private.pem ] || authelia crypto pair rsa generate --directory ${oidcKeyDir} --file.private-key private.pem --file.public-key public.pem --bits 4096
            cat > ${usersFile} <<'NIXLAB_USERS'
            ${usersYaml}
            NIXLAB_USERS
            cat > ${clientsFile} <<'NIXLAB_CLIENTS'
            ${clientsYaml}
            NIXLAB_CLIENTS
            ${lib.concatMapStrings (id: ''
              hash=$(authelia crypto hash generate argon2 --password "$(cat ${
                config.sops.secrets.${passwordSecret id}.path
              })" --no-confirm 2>/dev/null | sed -n 's/^Digest: //p')
              sed -i "s#${userToken id}#$hash#" ${usersFile}
            '') identities}
            ${lib.concatMapStrings (id: ''
              hash=$(authelia crypto hash generate pbkdf2 --password "$(cat ${
                config.sops.secrets."nixlab-authelia-client-${lib.toLower id}".path
              })" --no-confirm 2>/dev/null | sed -n 's/^Digest: //p')
              sed -i "s#${clientToken id}#$hash#" ${clientsFile}
            '') confidentialIds}
          '';
        };

        services.authelia.instances.${instance} = {
          enable = true;
          settings = {
            theme = "light";
            server.address = "tcp://127.0.0.1:${toString service.port}";
            log.level = "info";
            telemetry.metrics.enabled = false;
            authentication_backend.file = {
              path = usersFile;
              password.algorithm = "argon2";
            };
            access_control.default_policy = "one_factor";
            session.cookies = [
              {
                inherit (derived) domain;
                authelia_url = "https://${host}";
                # `default_redirection_url` is where visiting Authelia directly
                # (not through a protected app) lands - optional, and must
                # differ from `authelia_url` when set (authelia.com/
                # configuration/session/introduction); nixlab has no landing
                # page of its own to point it at, so it's left unset.
              }
            ];
            storage.local.path = "${stateDir}/db.sqlite3";
            notifier = {
              disable_startup_check = true;
              filesystem.filename = "${stateDir}/notification.txt";
            };
          };
          # The OIDC issuer key: nixpkgs' own module option for it
          # (secrets.oidcIssuerPrivateKeyFile, not `jwks[].key_file` under
          # `settings` - not an Authelia option), which loads the PEM as a
          # systemd credential and writes Authelia's own documented
          # `jwks[].key` templating (`{{ secret ... | mindent ... | msquote }}`,
          # X_AUTHELIA_CONFIG_FILTERS=template) for us - nixos/modules/
          # services/security/authelia.nix's oidcJwksConfigFile.
          secrets = {
            oidcIssuerPrivateKeyFile = "${oidcKeyDir}/private.pem";
          }
          // lib.optionalAttrs (secretsDir != null) {
            sessionSecretFile = config.sops.secrets.nixlab-authelia-session-secret.path;
            storageEncryptionKeyFile = config.sops.secrets.nixlab-authelia-storage-encryption-key.path;
            jwtSecretFile = config.sops.secrets.nixlab-authelia-reset-password-jwt-secret.path;
            oidcHmacSecretFile = config.sops.secrets.nixlab-authelia-oidc-hmac-secret.path;
          };
          # `clients.yml`'s identity_providers.oidc.clients, merged over
          # `settings` above (nixpkgs' module deep-merges its own config
          # file with `settingsFiles`).
          settingsFiles = [ clientsFile ];
        };

        systemd.services."authelia-${instance}" = {
          after = [ "authelia-config.service" ];
          requires = [ "authelia-config.service" ];
        };
      };
    };
}
