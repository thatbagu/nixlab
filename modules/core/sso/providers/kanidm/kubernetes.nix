# Kanidm (sso.provider = "kanidm", contract.nix standalone = true): its own
# Deployment at auth.<domain> (nixlab.webApp), not the VPN pod's.
#
# Kanidm refuses plain HTTP on its own listener (unlike Dex's and Authelia's
# backends, which the gateway reaches over plain HTTP): a cert-manager
# Certificate gives it one, for its in-cluster Service name (lib/network/
# net.nix's serviceUrl, scheme = "https", through the `nixlab` argument).
# nixlab.webApp's own route still terminates the public TLS and speaks
# plain HTTP to the pod (every app's, Kanidm's included): a small Caddy
# sidecar is the pod's main container (the one the Service and route
# reach), translating that into Kanidm's own HTTPS, with its certificate
# unverified (it's cert-manager's own, reached over localhost in the same
# pod: nothing else ever sees this connection). Kanidm itself runs as a
# second container (`sidecars`), reachable only at 127.0.0.1, from there
# and from this pod's own init containers.
#
# Its accounts are the VPN's own users (wireguardUsers, usersSource "vpn"),
# each with a generated password (sops, never in git). Kanidm never
# accepts one directly, for any account but its own built-in idm_admin
# (`kanidmd recover-account`, offline against the database: like
# nixpkgs' own admin recovery, it bootstraps its storage itself, so it
# needs neither a prior server start nor a live one - domain rename,
# which nixpkgs runs the same way, before the server has ever started).
# A person (one of these, not built in) only gets that once it exists,
# which needs the live API (`kanidm person create`, a sidecar: unlike the
# server image, `kanidm/tools` has a shell and the `kanidm` client);
# giving it the generated password then takes Kanidm's own self-service
# flow (a reset token, exchanged for a credential-update session - never
# a plain "set password" of any kind: kanidm.github.io's docs, person.rs),
# in a second sidecar with curl and jq (already pinned, `curl-jq`) that
# waits for the first one's token instead of the live API directly.
# OAuth2 clients (nixlab.sso.clients) are made the same way as persons,
# every one public (contract.nix: Kanidm never reads an admin-supplied
# client secret back either).
{
  lib,
  config,
  vars,
  nixlab,
  ...
}:

let
  inherit (nixlab) images net;
  on = vars.features.sso && vars.ssoProvider == "kanidm";
  service = (import ./contract.nix { inherit lib; }).service vars;
  inherit (service) name namespace port;
  host = vars.sso.host; # auth.<domain>: the same Dex and Authelia would use
  certSecret = "${name}-tls";
  # The in-cluster hostname its own Certificate is for (not the Service's
  # port: that's 80, Caddy's, never 8443 - which nothing outside this pod
  # reaches).
  inClusterHost = lib.removePrefix "https://" (
    net.serviceUrl {
      inherit name namespace;
      scheme = "https";
    }
  );

  # Who's signing in: the VPN's enabled users, by the identity single
  # sign-on gives them (vars.sso.identityOf) - the same as Authelia's.
  identities = lib.unique (
    lib.mapAttrsToList (n: u: vars.sso.identityOf n u) (
      lib.filterAttrs (_: u: u.enabled or false) vars.wireguardUsers
    )
  );
  passwordKey = id: "password-${id}";

  # Every OIDC client (nixlab.sso.clients, keyed by id - never a plain
  # list: Authelia's kubernetes.nix reads it the same way): Kanidm never
  # reads an admin-supplied secret back (contract.nix), so every one is
  # public here, whatever nixlab's own client asked for (its `public`) -
  # PKCE instead, the same flow the vm-test client already uses against
  # Dex and Authelia.
  clients = config.nixlab.sso.clients;
  clientIds = lib.attrNames clients;
  originOf = c: lib.head (lib.splitString "/" (lib.head c.redirectURIs));
  localhostRedirect = c: lib.hasInfix "://localhost" (lib.head c.redirectURIs);

  dataDir = "/data";
  configDir = "/etc/kanidm-config";
  serverConfig = "${configDir}/server.toml";
  tlsDir = "/tls";
  cli = "https://127.0.0.1:${toString port}";
  # Every `kanidm` call below is the same four flags: its own URL (this
  # pod, never the public one - it's reached before the route exists) and
  # accepting its certificate without question (cert-manager's own,
  # unverified for the same reason Caddy's reverse_proxy is, above).
  kanidmCli = "kanidm --url ${cli} --accept-invalid-certs --skip-hostname-verification";

  # Its static configuration: no secret in it (the certificate is a
  # mounted file, read by its path; nothing else here is sensitive) - a
  # ConfigMap, unlike Authelia's own init container (which hashes secrets
  # into its generated files).
  serverToml = ''
    version = "2"
    bindaddress = "0.0.0.0:${toString port}"
    domain = "${host}"
    origin = "https://${host}"
    tls_chain = "${tlsDir}/tls.crt"
    tls_key = "${tlsDir}/tls.key"
    db_path = "${dataDir}/kanidm.db"
    log_level = "info"
    role = "WriteReplica"
  '';
  # The pod's own front door (the Service, the route): plain HTTP in,
  # Kanidm's own HTTPS out, on localhost.
  caddyfile = ''
    :80 {
      reverse_proxy ${cli} {
        transport http {
          tls_insecure_skip_verify
        }
      }
    }
  '';

  # A kanidmd subcommand against the shared volume directly (never the
  # live server: recover-account and domain rename both bootstrap their
  # own storage, the reasoning above) - its own init container (Kubernetes
  # runs a list of these in order, each to completion, before the pod's
  # containers start): domain rename first (nixpkgs runs it the same way,
  # before the server has ever started, and never with `scripting` - that's
  # only for recover-account, below), then every account's password.
  kanidmdStep = argv: {
    image = images."kanidm-server";
    args = [ "kanidmd" ] ++ argv;
    volumeMounts = [
      {
        name = "kanidm-data";
        mountPath = dataDir;
      }
      {
        name = "kanidm-config";
        mountPath = configDir;
        readOnly = true;
      }
      {
        name = "kanidm-tls";
        mountPath = tlsDir;
        readOnly = true;
      }
    ];
  };
  # idm_admin always exists already (Kanidm's own built-in): recovering
  # its password is safe offline, before the server has ever started.
  # (A person doesn't exist yet at this point: provisioning them, and
  # giving them a password, both need the live API, below.)
  recoverIdmAdmin = {
    name = "kanidm-recover-idm-admin";
    inherit (kanidmdStep [ ]) image volumeMounts;
    # `scripting`: kanidmd's own non-interactive mode (scripted output, no
    # colour/paging), like nixpkgs' own module uses for recover-account
    # from 1.9 on - domain rename (above) never takes it. kanidm/server
    # 1.12's own `recover-account --help`: `--config-path` (no `-c` alias
    # here, unlike domain rename's), and no `--from-environment` of its
    # own any more - KANIDM_RECOVER_ACCOUNT_PASSWORD alone is enough.
    args = [
      "kanidmd"
      "scripting"
      "recover-account"
      "--config-path"
      serverConfig
      "idm_admin"
    ];
    env = [
      {
        name = "KANIDM_RECOVER_ACCOUNT_PASSWORD";
        valueFrom.secretKeyRef = {
          inherit name;
          key = "idm-admin-password";
        };
      }
    ];
  };
  tokensDir = "/tokens";
  tokenFile = id: "${tokensDir}/${id}";
  envName = id: lib.toUpper (builtins.replaceStrings [ "-" "." ] [ "_" "_" ] id);
in
{
  config = lib.mkIf on (
    nixlab.webApp {
      inherit name namespace host;
      image = images.caddy;
      port = 80;
      command = [
        "caddy"
        "run"
        "--config"
        "${configDir}/Caddyfile"
        "--adapter"
        "caddyfile"
      ];
      healthcheck = "/status";
      resources = {
        requests = {
          cpu = "10m";
          memory = "32Mi";
        };
        limits.memory = "64Mi";
      };
      extraMounts = [
        {
          name = "kanidm-config";
          mountPath = configDir;
          readOnly = true;
        }
      ];
      claims.data = "1Gi";
      initContainers = [
        (
          (kanidmdStep [
            "domain"
            "rename"
            "-c"
            serverConfig
          ])
          // {
            name = "kanidm-domain-rename";
          }
        )
        recoverIdmAdmin
        {
          name = "kanidm-provision";
          image = images."kanidm-tools";
          # A native sidecar: started here (before Kanidm itself answers),
          # kept running once it does - the provisioning loop below waits
          # for it with its own retries, not a second tool.
          restartPolicy = "Always";
          env = [
            {
              name = "KANIDM_PASSWORD";
              valueFrom.secretKeyRef = {
                inherit name;
                key = "idm-admin-password";
              };
            }
          ];
          volumeMounts = [
            {
              name = "kanidm-tokens";
              mountPath = tokensDir;
            }
          ];
          command = [
            "/bin/bash"
            "-c"
            ''
              set -eu
              for _ in $(seq 1 60); do
                ${kanidmCli} login -D idm_admin && break
                sleep 2
              done
              ${lib.concatMapStrings (id: ''
                ${kanidmCli} person get ${lib.escapeShellArg id} --output json >/dev/null 2>&1 \
                  || ${kanidmCli} person create ${lib.escapeShellArg id} ${lib.escapeShellArg id}
                ${kanidmCli} person credential create-reset-token ${lib.escapeShellArg id} --ttl 600 \
                  | sed -n 's/.*use-reset-token //p' | tr -d '[:space:]' > ${tokenFile id}
              '') identities}
              ${lib.concatMapStrings (
                id:
                let
                  c = clients.${id};
                in
                ''
                  if ! ${kanidmCli} system oauth2 get ${lib.escapeShellArg id} --output json >/dev/null 2>&1; then
                    ${kanidmCli} system oauth2 create-public ${lib.escapeShellArg id} ${lib.escapeShellArg c.name} \
                      ${lib.escapeShellArg (originOf c)}
                    ${lib.concatMapStrings (uri: ''
                      ${kanidmCli} system oauth2 add-origin ${lib.escapeShellArg id} ${lib.escapeShellArg uri}
                    '') c.redirectURIs}
                    ${lib.optionalString (localhostRedirect c) ''
                      ${kanidmCli} system oauth2 enable-public-localhost ${lib.escapeShellArg id}
                    ''}
                    ${kanidmCli} system oauth2 update-scope-map ${lib.escapeShellArg id} idm_all_persons openid profile email
                  fi
                ''
              ) clientIds}
              sleep infinity
            ''
          ];
        }
        {
          name = "kanidm-set-passwords";
          image = images."curl-jq";
          # A second native sidecar (the first's own image has no curl or
          # jq, Kanidm's server image no shell at all): give each person
          # the generated password its reset token now allows, through
          # the self-service credential-update session it starts
          # (kanidm.github.io/kanidm's docs, no "set password" of any
          # other kind - verified against kanidmd_core's own routes:
          # /v1/credential/_exchange_intent, _update, _commit).
          restartPolicy = "Always";
          volumeMounts = [
            {
              name = "kanidm-tokens";
              mountPath = tokensDir;
            }
          ];
          env = map (id: {
            name = "PASSWORD_${envName id}";
            valueFrom.secretKeyRef = {
              inherit name;
              key = passwordKey id;
            };
          }) identities;
          command = [
            "sh"
            "-c"
            ''
              set -eu
              ${lib.concatMapStrings (id: ''
                for _ in $(seq 1 120); do [ -s ${tokenFile id} ] && break; sleep 2; done
                token=$(cat ${tokenFile id})
                intent=$(jq -n --arg t "$token" '$t')
                resp=$(curl -sk -X POST -H 'Content-Type: application/json' -d "$intent" ${cli}/v1/credential/_exchange_intent)
                session=$(echo "$resp" | jq -c '.[0]')
                body=$(jq -n --arg pw "$PASSWORD_${envName id}" --argjson st "$session" '[{"Password": $pw}, $st]')
                curl -sk -X POST -H 'Content-Type: application/json' -d "$body" ${cli}/v1/credential/_update >/dev/null
                curl -sk -X POST -H 'Content-Type: application/json' -d "$session" ${cli}/v1/credential/_commit >/dev/null
              '') identities}
              sleep infinity
            ''
          ];
        }
      ];
      extraVolumes = [
        {
          name = "kanidm-config";
          configMap.name = "${name}-config";
        }
        {
          name = "kanidm-tls";
          secret.secretName = certSecret;
        }
        {
          # Each person's reset token, from kanidm-provision to kanidm-
          # set-passwords (above): neither a secret (single-use, short-
          # lived) nor data to keep.
          name = "kanidm-tokens";
          emptyDir = { };
        }
      ];
      secrets.${name} = {
        idm-admin-password.generate = 24;
      }
      // lib.listToAttrs (map (id: lib.nameValuePair (passwordKey id) { generate = 24; }) identities);
      extraResources = [
        {
          apiVersion = "v1";
          kind = "ConfigMap";
          metadata = {
            name = "${name}-config";
            inherit namespace;
          };
          data = {
            "server.toml" = serverToml;
            "Caddyfile" = caddyfile;
          };
        }
        {
          apiVersion = "cert-manager.io/v1";
          kind = "Certificate";
          metadata = {
            name = certSecret;
            inherit namespace;
          };
          spec = {
            secretName = certSecret;
            issuerRef = {
              name = vars.tls.defaultIssuer;
              kind = "ClusterIssuer";
            };
            dnsNames = [ inClusterHost ];
          };
        }
      ];
      sidecars = [
        {
          name = "kanidmd";
          image = images."kanidm-server";
          # Never "scripting": nixpkgs' own module doesn't prefix it on
          # the long-running server either, only recover-account (above).
          args = [
            "kanidmd"
            "server"
            "-c"
            serverConfig
          ];
          inherit (kanidmdStep [ ]) volumeMounts;
          resources = {
            requests = {
              cpu = "50m";
              memory = "128Mi";
            };
            limits.memory = "512Mi";
          };
        }
      ];
    }
  );
}
