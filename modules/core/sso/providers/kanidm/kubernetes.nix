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
# native sidecar (an init container with restartPolicy Always, started
# before the rest), reachable only at 127.0.0.1, from there and from this
# pod's own later init containers.
#
# Its accounts are the VPN's own users (wireguardUsers, usersSource "vpn"),
# each with a generated password (sops, never in git). Kanidm never
# accepts one directly, for any account, including its own built-in
# idm_admin: `kanidmd recover-account` (checked against kanidm/server
# 1.12's own source, server/daemon/src/main.rs and server/core/src/
# admin.rs) always connects to kanidmd's own admin socket
# (adminbindpath, "${dataDir}/kanidmd.sock" by this image's own build
# profile - libs/profiles/container_generic.toml) - never offline, so it
# needs kanidmd itself already running (domain rename, below, is the
# only offline one: it bootstraps its own storage, before the server has
# ever started). Kanidm generates idm_admin's password itself and
# returns it (kanidmd_core's own handle_admin_recover_account) - never a
# nixlab-chosen one - printed only once, by `kanidmd` itself (its own
# scratch image has no shell of its own to redirect that output with).
# Running it as its own container's entrypoint, the way kanidm-domain-
# rename does, would have Kubernetes keep that in THIS POD'S OWN
# CONTAINER LOG (node log files, any log shipping) regardless of
# whether anything ever reads it back - so instead a dedicated sidecar
# (kubectl, already on its own image) execs the same binary inside the
# already-running `kanidmd` container, through the in-cluster API's
# `pods/exec` (its pod's own token, serviceAccountToken; a Role/
# RoleBinding, below, is the only thing that lets it `create` pods/exec
# in this namespace): the password only ever exists in that call's own
# response, which this sidecar's own shell captures without printing
# it, never in any container's log.
#
# A person (one of these, not built in) only gets a
# credential once it exists, which needs the live API (`kanidm person
# create`, a sidecar: unlike the server image, `kanidm/tools` has a
# shell and the `kanidm` client); giving it the generated password then
# takes Kanidm's own self-service flow (a reset token, exchanged for a
# credential-update session - never a plain "set password" of any kind:
# kanidm.github.io's docs, person.rs), in a second sidecar with curl and
# jq that waits for the first one's token instead of the live API
# directly. OAuth2 clients (nixlab.sso.clients) are made the same way as
# persons, every one public (contract.nix: Kanidm never reads an
# admin-supplied client secret back either).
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
  # Kanidm rejects anything else ("Invalid Url"): net.originOf, never a
  # redirect URI's own scheme alone (that was "http:", not "http://
  # localhost" - Kanidm's own `system oauth2 create-public` needs the
  # origin, not the scheme).
  originOf = c: net.originOf (lib.head c.redirectURIs);
  localhostRedirect = c: lib.hasInfix "://localhost" (lib.head c.redirectURIs);

  dataDir = "/data";
  configDir = "/etc/kanidm-config";
  serverConfig = "${configDir}/server.toml";
  tlsDir = "/tls";
  cli = "https://127.0.0.1:${toString port}";
  # Every `kanidm` call below is the same two flags: its own URL (this
  # pod, never the public one - it's reached before the route exists) and
  # its own certificate's CA (cert-manager's: the Certificate below asks
  # for 127.0.0.1 as a SAN too, so this verifies properly instead of
  # skipping hostname/certificate checks - kanidm/tools' own --ca,
  # KANIDM_CA_PATH).
  kanidmCli = "kanidm --url ${cli} --ca ${tlsDir}/ca.crt";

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

  # A kanidmd subcommand against the shared volume directly - its own
  # init container (Kubernetes runs a list of these in order, each to
  # completion, before the pod's containers start): domain rename
  # (nixpkgs runs it the same way, before the server has ever started,
  # and never with `scripting` - that's only for recover-account, below).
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
  tokensDir = "/tokens";
  # kanidm-provision (below) writes this once that person exists - its
  # own readiness marker for kanidm-set-passwords, which used to read a
  # reset token from it directly; that token is fetched fresh now
  # (adminTokenFile, below), because kanidm's own CLI
  # (`person credential create-reset-token`) tries to render a QR code
  # of the reset link unconditionally - ignoring --output json - and
  # returns with nothing printed at all if that fails, leaving this file
  # empty forever with no error anywhere to say why.
  tokenFile = id: "${tokensDir}/${id}";
  idmAdminPasswordFile = "${tokensDir}/.idm-admin-password";
  # idm_admin's own session token (kanidm-provision, below, captures it
  # right after logging in): kanidm-set-passwords has no `kanidm` CLI of
  # its own (images."curl-jq") to log in with, so it reads this instead,
  # to ask Kanidm's REST API directly for each person's reset-token
  # intent (/v1/person/<id>/_credential/_update_intent/<ttl>) - the same
  # endpoint the CLI's own create-reset-token calls internally
  # (libs/client/src/lib.rs, idm_person_account_credential_update_intent),
  # without its broken QR rendering.
  adminTokenFile = "${tokensDir}/.idm-admin-token";
  # kanidm-set-passwords (below) writes this once every identity's
  # password has actually been committed - the VM test's own readiness
  # gate (a kubectl exec checking for it) before alice logs in: neither
  # sidecar's own container ever exits (restartPolicy Always, sleep
  # infinity after its work - Kubernetes' native-sidecar pattern, the
  # same as kanidmd's own startupProbe gates on), so Running/Ready alone
  # never told "still provisioning" apart from "done".
  provisionedMarker = "${tokensDir}/.provisioned";
  envName = id: lib.toUpper (builtins.replaceStrings [ "-" "." ] [ "_" "_" ] id);
  # The in-cluster API server, every pod's own way in (never nixlab's net
  # helper: this isn't one of its apps, it's the Kubernetes platform
  # itself - the same address and token path any pod uses, kubectl
  # included). Only `get`-ing this pod itself and `create`-ing its
  # pods/exec (a Role/RoleBinding, below): nothing it does needs more.
  apiServer = "https://kubernetes.default.svc";
  saDir = "/var/run/secrets/kubernetes.io/serviceaccount";
  # idm_admin's password never printed anywhere but this call's own
  # response (the file header comment: no shell in kanidmd's own scratch
  # image to capture it with there, so this execs it, through the
  # in-cluster API, inside the already-running `kanidmd` container
  # instead of running it as its own, logged, container) - positioned
  # after kanidmd itself (below, a native sidecar with its own
  # startupProbe: the only thing that lets a *later* regular init
  # container like this one start concurrently with it instead of
  # deadlocking). `kanidmd scripting recover-account --help`: no `-c`
  # alias here, unlike domain rename's. Kubernetes retries a failing
  # regular init container itself (the pod's own restartPolicy), so no
  # retry loop is needed here either.
  captureIdmAdminPassword = {
    name = "kanidm-capture-idm-admin-password";
    image = images."alpine-k8s";
    env = [
      {
        name = "POD_NAME";
        valueFrom.fieldRef.fieldPath = "metadata.name";
      }
    ];
    volumeMounts = [
      {
        name = "kanidm-tokens";
        mountPath = tokensDir;
      }
    ];
    command = [
      "sh"
      "-c"
      ''
        set -eu
        out=$(kubectl --server=${apiServer} --certificate-authority=${saDir}/ca.crt \
          --token="$(cat ${saDir}/token)" -n ${namespace} exec "$POD_NAME" -c kanidmd -- \
          kanidmd scripting recover-account --config-path ${serverConfig} idm_admin)
        pw=$(printf '%s' "$out" | sed -n 's/.*"output":"\([^"]*\)".*/\1/p' | tail -1)
        [ -n "$pw" ] || { echo "$out" >&2; exit 1; }
        printf '%s' "$pw" > ${idmAdminPasswordFile}
      ''
    ];
  };
in
{
  config = lib.mkIf on (
    nixlab.webApp {
      inherit name namespace host;
      # kanidm-capture-idm-admin-password (below) execs into kanidmd
      # itself through the in-cluster API: the only thing this pod
      # needs its own ServiceAccount token for.
      serviceAccountToken = true;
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
        {
          name = "kanidmd";
          image = images."kanidm-server";
          # Never "scripting": nixpkgs' own module doesn't prefix it on
          # the long-running server either, only recover-account (below).
          # A native sidecar (restartPolicy Always, like kanidm-provision
          # and kanidm-set-passwords below): started here, before the
          # pod's main container (Caddy), so later init containers - the
          # ones that need it live, like kanidm-capture-idm-admin-
          # password, next - can run concurrently with it instead of
          # deadlocking (a regular, blocking init container never gets
          # to start before EVERY init container before it, this one
          # included, is done; this one is only "done" once its
          # startupProbe passes, not once it exits - it never does).
          args = [
            "kanidmd"
            "server"
            "-c"
            serverConfig
          ];
          inherit (kanidmdStep [ ]) volumeMounts;
          restartPolicy = "Always";
          # Its own API, not just the port: a bare TCP accept doesn't mean
          # kanidmd is actually answering HTTP yet (a client reaching it
          # that early gets a 500, never its real 200 - its database isn't
          # initialised either; the init containers after this one, which
          # wait on this probe, would otherwise start against it too soon).
          startupProbe = {
            httpGet = {
              path = "/status";
              inherit port;
              scheme = "HTTPS";
            };
            periodSeconds = 2;
            failureThreshold = 60;
          };
          resources = {
            requests = {
              cpu = "50m";
              memory = "128Mi";
            };
            limits.memory = "512Mi";
          };
        }
        captureIdmAdminPassword
        {
          name = "kanidm-provision";
          image = images."kanidm-tools";
          # A native sidecar: started here (before Kanidm itself answers),
          # kept running once it does - the provisioning loop below waits
          # for it with its own retries, not a second tool.
          restartPolicy = "Always";
          volumeMounts = [
            {
              name = "kanidm-tokens";
              mountPath = tokensDir;
            }
            {
              name = "kanidm-tls";
              mountPath = tlsDir;
              readOnly = true;
            }
          ];
          command = [
            "/bin/bash"
            "-c"
            ''
              set -eu
              # Fixed, not the image's own passwd/NSS fallback: this
              # script's own later read of the CLI's session cache (its
              # own tools/cli/src/cli/session.rs, under $HOME/.cache)
              # must resolve to the exact same path the login just below
              # wrote it to.
              export HOME=/tmp
              pass=$(cat ${idmAdminPasswordFile})
              for _ in $(seq 1 60); do
                KANIDM_PASSWORD="$pass" ${kanidmCli} login -D idm_admin && break
                sleep 2
              done
              # idm_admin's own session token, for kanidm-set-passwords
              # (adminTokenFile, above) - grep/sed, not jq: unlike
              # kanidm-set-passwords' own image (curl-jq), this one
              # (kanidm-tools) is never guaranteed to have jq, only the
              # shell this already runs under. A JWT's own shape (three
              # base64url parts joined by literal dots) is distinctive
              # enough among this cache file's few other, shorter values
              # (the empty instance name, idm_admin's own spn).
              admintoken=$(
                grep -o '"[A-Za-z0-9_=-]\{10,\}\.[A-Za-z0-9_=-]\{10,\}\.[A-Za-z0-9_=-]\{10,\}"' "$HOME/.cache/kanidm_tokens" \
                  | head -1 | tr -d '"'
              )
              [ -n "$admintoken" ] || { echo "could not read idm_admin's own session token" >&2; exit 1; }
              printf '%s' "$admintoken" > ${adminTokenFile}
              # Kanidm's own built-in idm_all_persons carries
              # credential_type_minimum=mfa by default (server/lib/src/
              # migration_data/*/groups.rs, "MFA By Default") - every
              # person's _credential/_commit (kanidm-set-passwords, next)
              # would otherwise 500 (CU0004SessionInconsistent,
              # "MfaRequired": can_commit() rejects a password-only
              # primary credential against that policy) and leave every
              # account without any usable credential. sso.requireMfa
              # (default true) is the only setting that may relax it, to
              # "any" - never a hardcoded weakening here: a real lab
              # leaves it on (its identities add their own passkey/TOTP,
              # self-service, after - the last subtest's own check), and
              # only an explicit opt-out (the test lab's own) drops it.
              ${lib.optionalString (!vars.sso.requireMfa) ''
                ${kanidmCli} group account-policy credential-type-minimum idm_all_persons any
              ''}
              ${lib.concatMapStrings (id: ''
                # `person get` on a name that doesn't exist is still
                # Ok(None) to the CLI (tools/cli/src/cli/person.rs) -
                # "No matching entries", exit 0, in every --output mode:
                # never a failing exit status, so `||` alone never ran
                # `person create`. Grepping for its own text is this
                # CLI's only way to tell the two apart.
                if ${kanidmCli} person get ${lib.escapeShellArg id} --output json 2>&1 | grep -q 'No matching entries'; then
                  ${kanidmCli} person create ${lib.escapeShellArg id} ${lib.escapeShellArg id}
                fi
                printf ready > ${tokenFile id}
              '') identities}
              ${lib.concatMapStrings (
                id:
                let
                  c = clients.${id};
                in
                ''
                  # `system oauth2 get` has the same "No matching
                  # entries", exit 0 behaviour (tools/cli/src/cli/
                  # oauth2.rs) - the same grep, above.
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
              sleep infinity
            ''
          ];
        }
        {
          name = "kanidm-set-passwords";
          image = images."curl-jq";
          # curl-jq publishes only ":latest" - needs IfNotPresent (above).
          imagePullPolicy = "IfNotPresent";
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
            {
              name = "kanidm-tls";
              mountPath = tlsDir;
              readOnly = true;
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
              # Every step below fails loud (its own stderr line: who,
              # which call, its HTTP status - never a secret: no password,
              # reset token, bearer token or session body) instead of a
              # silent, endless wait with nothing in this container's own
              # log to say why (the exact failure mode the CLI's own
              # create-reset-token has, kanidm-provision's own comment,
              # above - raw REST calls here never hide a failure behind
              # `-f` alone, which only checked the LAST command of a pipe:
              # a failing curl piped straight into jq, the shape this had
              # before, left jq to fail on empty input, or not fail at all
              # on a response with no matching field). A progress line
              # before and after every step too (no secret in any of
              # them): a previous run's own log was empty start to finish
              # with the pod still Running the whole time - this says
              # which step that was stuck in, if it happens again.
              # `timeout`, not only curl's own --max-time, in case this
              # image's curl ever ignores it (unconfirmed, cheap to rule
              # out): every call bounded twice, never only by bash
              # waiting on a child that never returns.
              echo "set-passwords: waiting for idm_admin's own session token" >&2
              ok=
              for _ in $(seq 1 60); do [ -s ${adminTokenFile} ] && { ok=1; break; }; sleep 2; done
              [ -n "$ok" ] || { echo "set-passwords: idm_admin's own session token never appeared" >&2; exit 1; }
              admintoken=$(cat ${adminTokenFile})
              echo "set-passwords: got idm_admin's own session token" >&2
              ${lib.concatMapStrings (id: ''
                echo "set-passwords: ${id}: waiting for kanidm-provision" >&2
                ok=
                for _ in $(seq 1 120); do [ -s ${tokenFile id} ] && { ok=1; break; }; sleep 2; done
                [ -n "$ok" ] || { echo "set-passwords: ${id}: kanidm-provision never marked it ready" >&2; exit 1; }
                echo "set-passwords: ${id}: requesting a reset-token intent" >&2
                intentResp=$(timeout 20 curl -sS --max-time 15 --cacert ${tlsDir}/ca.crt -w '\n%{http_code}' -H "Authorization: Bearer $admintoken" ${cli}/v1/person/${id}/_credential/_update_intent/600)
                intentCode=$(printf '%s' "$intentResp" | tail -1)
                [ "$intentCode" = 200 ] || { echo "set-passwords: ${id}: _update_intent failed, HTTP $intentCode" >&2; exit 1; }
                token=$(printf '%s' "$intentResp" | sed '$d' | jq -r '.token')
                [ -n "$token" ] && [ "$token" != null ] || { echo "set-passwords: ${id}: _update_intent gave no token" >&2; exit 1; }
                intent=$(jq -n --arg t "$token" '$t')
                echo "set-passwords: ${id}: exchanging it for a credential-update session" >&2
                exResp=$(timeout 20 curl -sS --max-time 15 --cacert ${tlsDir}/ca.crt -w '\n%{http_code}' -X POST -H 'Content-Type: application/json' -d "$intent" ${cli}/v1/credential/_exchange_intent)
                exCode=$(printf '%s' "$exResp" | tail -1)
                [ "$exCode" = 200 ] || { echo "set-passwords: ${id}: _exchange_intent failed, HTTP $exCode" >&2; exit 1; }
                session=$(printf '%s' "$exResp" | sed '$d' | jq -c '.[0]')
                [ -n "$session" ] && [ "$session" != null ] || { echo "set-passwords: ${id}: _exchange_intent gave no session" >&2; exit 1; }
                body=$(jq -n --arg pw "$PASSWORD_${envName id}" --argjson st "$session" '[{"password": $pw}, $st]')
                echo "set-passwords: ${id}: setting the password in that session" >&2
                updCode=$(timeout 20 curl -sS --max-time 15 --cacert ${tlsDir}/ca.crt -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d "$body" ${cli}/v1/credential/_update)
                [ "$updCode" = 200 ] || { echo "set-passwords: ${id}: _update failed, HTTP $updCode" >&2; exit 1; }
                echo "set-passwords: ${id}: committing it" >&2
                commitCode=$(timeout 20 curl -sS --max-time 15 --cacert ${tlsDir}/ca.crt -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d "$session" ${cli}/v1/credential/_commit)
                [ "$commitCode" = 200 ] || { echo "set-passwords: ${id}: _commit failed, HTTP $commitCode" >&2; exit 1; }
                echo "set-passwords: ${id}: done" >&2
              '') identities}
              touch ${provisionedMarker}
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
      secrets.${name} = lib.listToAttrs (
        map (id: lib.nameValuePair (passwordKey id) { generate = 24; }) identities
      );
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
            # kanidmCli (above) reaches it at 127.0.0.1, not inClusterHost
            # (it's reached before the route exists): a SAN for it too, so
            # hostname verification passes against that address.
            ipAddresses = [ "127.0.0.1" ];
          };
        }
        # kanidm-capture-idm-admin-password (above) only ever execs into
        # this pod's own kanidmd container (its ServiceAccount is
        # "default", unnamed above: serviceAccountToken only automounts
        # it) - nothing else in this namespace needs pods/exec either.
        # Never pods/log: that would keep idm_admin's recovered password
        # in whatever reads the pod's log back out, every time, not just
        # this one call's own response.
        {
          apiVersion = "rbac.authorization.k8s.io/v1";
          kind = "Role";
          metadata = {
            name = "${name}-recover-idm-admin-exec";
            inherit namespace;
          };
          rules = [
            {
              apiGroups = [ "" ];
              resources = [ "pods" ];
              verbs = [ "get" ];
            }
            {
              apiGroups = [ "" ];
              resources = [ "pods/exec" ];
              verbs = [ "create" ];
            }
          ];
        }
        {
          apiVersion = "rbac.authorization.k8s.io/v1";
          kind = "RoleBinding";
          metadata = {
            name = "${name}-recover-idm-admin-exec";
            inherit namespace;
          };
          subjects = [
            {
              kind = "ServiceAccount";
              name = "default";
              inherit namespace;
            }
          ];
          roleRef = {
            apiGroup = "rbac.authorization.k8s.io";
            kind = "Role";
            name = "${name}-recover-idm-admin-exec";
          };
        }
      ];
    }
  );
}
