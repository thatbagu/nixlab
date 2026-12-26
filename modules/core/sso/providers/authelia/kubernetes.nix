# Authelia (sso.provider = "authelia", contract.nix standalone = true): its
# own Deployment at auth.<domain> (nixlab.webApp), not the VPN pod's (Dex's
# niche, modules/k8s/platform/vpn/).
#
# Its accounts are the VPN's own users (wireguardUsers, the same identity
# Dex would vouch for: usersSource "vpn"), each with a generated password
# (sops, never in git) and a second factor of their own (TOTP or
# WebAuthn/passkeys, registered from Authelia's own portal: capabilities.mfa,
# capabilities.passkeys). Its OIDC clients are the same list every provider
# reads (nixlab.sso.clients: your own sso.clients, the catalog's apps with
# meta.sso, the platform's web UIs' own login).
#
# Authelia stores only hashes, never a plain secret (its users_database.yml
# and its confidential clients' secrets): an init container hashes each
# generated password (Argon2id) and client secret (PBKDF2) with the
# Authelia image's own `authelia crypto hash generate`, filling in the
# static configuration (ConfigMap) at every start - cheap, and correct the
# moment a secret rotates. Its OIDC issuer key (RSA, asymmetric: nixlab's
# `generate` only makes random values, not keypairs) is made once by the
# same init container, kept on its own volume: self-generated, like the
# lab's own CA, never a secret in git. Storage: SQLite on its own volume,
# backed up like any app's (nixlab.webApp's `storage`).
#
# A module of nixlab's top-level evaluation (modules/top-level.nix): its
# nixidy module, nixlab.modules.nixidy.sso, self-gated (Kubernetes on,
# sso.enable, sso.provider = "authelia") like a DNS provider's.
{
  nixlab.modules.nixidy.sso =
    {
      lib,
      config,
      ...
    }:

    let
      # The lab, read from the top-level evaluation (this evaluation's own
      # nixlab.top option: modules/top-level.nix), not from module arguments
      # threaded in through extraSpecialArgs.
      inherit (config.nixlab.top) lab;
      vars = lab.settings._nixlab.derived;
      nixlab = lab.library;
      inherit (nixlab) images;
      on = vars.kube && vars.features.sso && vars.ssoProvider == "authelia";
      # Its name, namespace and own port: defined once (contract.nix's
      # `service`), not typed again here.
      service = (import ./contract.nix { inherit lib; }).service vars;
      inherit (service) name namespace port;
      inherit (vars.sso) host; # auth.<domain>: the same Dex would use
      # The static configuration's own ConfigMap (configuration.yml, below):
      # its name, so the volume that mounts it and the resource that creates
      # it (extraResources) can't drift apart.
      configMapName = "${name}-config";

      # "alice" -> "ALICE"; "sso-forgejo" -> "SSO_FORGEJO" (an env var's name).
      envName = id: lib.toUpper (builtins.replaceStrings [ "-" "." ] [ "_" "_" ] id);

      # Who's signing in: the VPN's enabled users, by the identity single
      # sign-on gives them (vars.sso.identityOf) - several devices may share
      # one, so each identity gets one account.
      rawUsers = lib.mapAttrsToList (n: u: {
        id = vars.sso.identityOf n u;
        admin = (u.group or null) == "admin";
      }) (lib.filterAttrs (_: u: u.enabled or false) vars.wireguardUsers);
      identities = lib.unique (map (u: u.id) rawUsers);
      adminIdentities = lib.unique (map (u: u.id) (lib.filter (u: u.admin) rawUsers));
      passwordKey = id: "password-${id}";

      # Every OIDC client (nixlab.sso.clients: your own, the catalog's apps
      # with meta.sso, the web UIs' login), the same list Dex would read.
      inherit (config.nixlab.sso) clients;
      confidentialIds = lib.attrNames (lib.filterAttrs (_: c: !c.public) clients);
      # Each confidential client's generated secret is already a Secret in its
      # own namespace (modules/k8s/platform/core/secrets.nix ssoAppSecrets, for
      # the app); Authelia's own init container (configInit, below) reads a
      # plain secretKeyRef, which can't cross namespaces, so it needs the same
      # value copied into its own namespace too - the standalone provider's own
      # version of Dex's copy (dexSecrets, into the VPN's namespace instead).
      # `.name` (vars.sso.valueName, not `.generate`) keeps both copies the
      # same generated value (nixlab secrets' own grouping, by sopsSecretName).
      clientSecrets = lib.listToAttrs (
        map (
          id:
          lib.nameValuePair (vars.sso.secretName id) {
            client-secret.name = vars.sso.valueName id;
          }
        ) confidentialIds
      );

      oidcKeyDir = "/data/oidc";
      generatedDir = "/generated";
      usersFile = "${generatedDir}/users_database.yml";
      clientsFile = "${generatedDir}/clients.yml";

      # Placeholder tokens (core/vpn/'s client configs do the same:
      # __PASTE_<NAME>_PRIVATE_KEY_HERE__), replaced by the init container once
      # it has hashed the real value: the generated files never hold a secret
      # read permission wouldn't already give the pod.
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
      # nixlab's own, so nobody sees Authelia's consent page either (Dex's
      # analogue is its oauth2.skipApprovalScreen, above) - Authelia's own
      # per-client consent_mode (authelia.com/configuration/identity-providers/
      # openid-connect/clients/): "implicit" grants consent automatically,
      # without even persisting it, the same as Dex skipping its screen; its
      # default ("auto") would still interrupt most clients here with
      # /consent/openid/decision.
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
          # The portal asks for a password; a second factor is each user's own
          # choice (capabilities.mfa, capabilities.passkeys), not required yet.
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

      # Authelia's own configuration (session, storage, the OIDC provider): the
      # static part, read with the generated clients.yml (--config takes
      # several files, deep-merged) and users_database.yml (authentication_
      # backend.file.path). session.cookies' `authelia_url` is the portal
      # itself; `default_redirection_url` would be where visiting it directly
      # (not through a protected app) lands - nixlab has no such landing page
      # of its own, and Authelia docs require it differ from `authelia_url`
      # when set, so it's left unset (authelia.com/configuration/session/
      # introduction, default_redirection_url: optional).
      staticConfig = builtins.toJSON {
        theme = "light";
        server.address = "tcp://0.0.0.0:${toString port}";
        log.level = "info";
        telemetry.metrics.enabled = false;
        authentication_backend.file = {
          path = usersFile;
          password.algorithm = "argon2";
        };
        access_control.default_policy = "one_factor";
        session.cookies = [
          {
            inherit (vars) domain;
            authelia_url = "https://${host}";
          }
        ];
        storage.local.path = "/data/db.sqlite3";
        # No SMTP wired in yet: notifications (password resets, new 2FA
        # device confirmations) land in this file instead of an inbox
        # (docs/sso.md, Limits).
        notifier = {
          disable_startup_check = true;
          filesystem.filename = "/data/notification.txt";
        };
      };

      # The OIDC issuer key, as its own `--config` file (deep-merged with the
      # two above, like Authelia's own nixpkgs module does for the same option:
      # nixos/modules/services/security/authelia.nix's oidcJwksConfigFile):
      # `jwks[].key` takes the PEM itself, not a path (`key_file` isn't an
      # Authelia option), read by Authelia's own templating
      # (X_AUTHELIA_CONFIG_FILTERS=template, below) with its documented
      # `secret`/`mindent`/`msquote` filters (authelia.com/reference/guides/
      # templating) - never `builtins.toJSON`, which would escape this value's
      # quotes into `\"` and break the template parser (it runs on the file's
      # raw text, before any YAML/JSON parsing).
      jwksYaml = ''
        identity_providers:
          oidc:
            jwks:
              - key_id: main
                algorithm: RS256
                key: {{ secret "${oidcKeyDir}/private.pem" | mindent 10 "|" | msquote }}
      '';

      # Hash every password and client secret once their plain value is in the
      # init container's own environment (never written to a file): Authelia's
      # own `crypto hash generate`, the same binary that will read the result.
      hashUser = id: ''
        hash=$(authelia crypto hash generate argon2 --password "$RAW_PASSWORD_${envName id}" --no-confirm 2>/dev/null | sed -n 's/^Digest: //p')
        sed -i "s#${userToken id}#$hash#" ${usersFile}
      '';
      hashClient = id: ''
        hash=$(authelia crypto hash generate pbkdf2 --password "$RAW_SECRET_${envName id}" --no-confirm 2>/dev/null | sed -n 's/^Digest: //p')
        sed -i "s#${clientToken id}#$hash#" ${clientsFile}
      '';

      configInit = {
        name = "authelia-config";
        image = images.authelia;
        command = [
          "sh"
          "-c"
          ''
            set -eu
            mkdir -p ${oidcKeyDir} ${generatedDir}
            [ -f ${oidcKeyDir}/private.pem ] || authelia crypto pair rsa generate --directory ${oidcKeyDir} --file.private-key private.pem --file.public-key public.pem --bits 4096
            cat > ${usersFile} <<'NIXLAB_USERS'
            ${usersYaml}
            NIXLAB_USERS
            cat > ${clientsFile} <<'NIXLAB_CLIENTS'
            ${clientsYaml}
            NIXLAB_CLIENTS
            ${lib.concatMapStrings hashUser identities}
            ${lib.concatMapStrings hashClient confidentialIds}
          ''
        ];
        env =
          map (id: {
            name = "RAW_PASSWORD_${envName id}";
            valueFrom.secretKeyRef = {
              inherit name;
              key = passwordKey id;
            };
          }) identities
          ++ map (id: {
            name = "RAW_SECRET_${envName id}";
            valueFrom.secretKeyRef = {
              name = vars.sso.secretName id;
              key = "client-secret";
            };
          }) confidentialIds;
        volumeMounts = [
          {
            name = "authelia-data";
            mountPath = "/data";
          }
          {
            name = "generated";
            mountPath = generatedDir;
          }
        ];
      };
    in
    {
      # Gated attribute by attribute (nixlab.webApp's own: applications and
      # its nixlab.* options), not around the whole: the module system reads
      # a mkIf's attribute names to merge it, and webApp comes from the
      # shared library, read here through config (nixlab.top, itself under
      # nixlab) - a mkIf around webApp's whole result would need config to
      # know config's own shape. webAppNixlab: webApp's nixlab.* options,
      # checked against what it actually returns (on, a mismatch is an
      # error, never a silently dropped option).
      config =
        let
          app = nixlab.webApp {
            inherit name host port;
            image = images.authelia;
            healthcheck = "/api/health";
            storage."/data" = "1Gi";
            initContainers = [ configInit ];
            # Without this, Kubernetes' own Docker-link env vars for every
            # Service (AUTHELIA_PORT, AUTHELIA_PORT_80_TCP, ... - its own name
            # matches Authelia's env-var binding for its deprecated top-level
            # `port` key) collide with `server.address` above: Authelia refuses
            # to start ("the new key already exists ... but the deprecated keys
            # and the new key can't both be configured").
            pod.enableServiceLinks = false;
            extraVolumes = [
              {
                name = "config";
                configMap.name = configMapName;
              }
              {
                name = "generated";
                emptyDir = { };
              }
              {
                name = "secrets";
                secret.secretName = name;
              }
            ];
            extraMounts = [
              {
                name = "config";
                mountPath = "/config";
                readOnly = true;
              }
              {
                name = "generated";
                mountPath = generatedDir;
                readOnly = true;
              }
              {
                name = "secrets";
                mountPath = "/secrets";
                readOnly = true;
              }
            ];
            args = [
              "--config"
              "/config/configuration.yml"
              "--config"
              "/config/jwks.yml"
              "--config"
              "${clientsFile}"
            ];
            env = {
              X_AUTHELIA_CONFIG_FILTERS = "template";
              # The scalar secrets Authelia itself reads as files (its own
              # documented _FILE-suffixed environment variables, from the
              # "secrets" volume above): no hashing, generated hex is already
              # the value it wants.
              AUTHELIA_SESSION_SECRET_FILE = "/secrets/session-secret";
              AUTHELIA_STORAGE_ENCRYPTION_KEY_FILE = "/secrets/storage-encryption-key";
              AUTHELIA_IDENTITY_PROVIDERS_OIDC_HMAC_SECRET_FILE = "/secrets/oidc-hmac-secret";
              AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET_FILE = "/secrets/reset-password-jwt-secret";
            };
            # Every secret Authelia needs: its own Secret (its name, the four
            # above - read as files - and each user's password, hashed by the
            # init container, never stored as it is), and each confidential
            # client's own copy (clientSecrets, above), so its secretKeyRef
            # (configInit's env, above) never crosses namespaces.
            secrets = {
              ${name} = {
                session-secret.generate = 32;
                storage-encryption-key.generate = 32;
                oidc-hmac-secret.generate = 32;
                reset-password-jwt-secret.generate = 32;
              }
              // lib.listToAttrs (map (id: lib.nameValuePair (passwordKey id) { generate = 24; }) identities);
            }
            // clientSecrets;
            extraResources = [
              {
                apiVersion = "v1";
                kind = "ConfigMap";
                metadata = {
                  name = configMapName;
                  inherit namespace;
                };
                data."configuration.yml" = staticConfig;
                data."jwks.yml" = jwksYaml;
              }
            ];
          };
          webAppNixlab = [
            "appSecrets"
            "auth"
            "backupVolumes"
            "gateway"
            "healthchecks"
            "isolation"
          ];
          nixlabOf =
            k:
            if lib.attrNames app.nixlab == webAppNixlab then
              app.nixlab.${k}
            else
              throw "Authelia's kubernetes.nix: nixlab.webApp now sets nixlab.${builtins.toJSON (lib.attrNames app.nixlab)}, not ${builtins.toJSON webAppNixlab}: update webAppNixlab";
        in
        {
          applications = lib.mkIf on app.applications;
          nixlab = lib.genAttrs webAppNixlab (k: lib.mkIf on (nixlabOf k));
        };
    };
}
