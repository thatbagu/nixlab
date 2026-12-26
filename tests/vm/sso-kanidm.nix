# NixOS VM test of Kanidm as the SSO provider (sso.provider = "kanidm"):
# its own login (a generated password, fetched from its Secret, like
# Authelia's: no zero-click VPN vouching), an OIDC client getting a token
# with PKCE, the generic oauth2-proxy in front of an app (apps.<name>.auth,
# Kanidm's own forward-auth is null, like Dex's), and that registering a
# second factor is reachable.
#
# Kanidm's own REST protocol (never documented as raw JSON, only through
# its CLI and WebUI): /v1/auth's stepped login (Init2/Begin/Cred) is
# browser-internal and unsupported for a direct client (kanidm/kanidm#
# 3672, #4195 - its maintainers point at the CLI or OAuth2 instead), so
# alice's own login below drives `kanidm login` - it threads its session
# id through a header, not a cookie, which is exactly what raw curl here
# couldn't do. The OAuth2 authorisation code flow's consent step
# (kanidmd_core's own server/core/src/https/oauth2.rs: a first
# authorisation returns ConsentRequested, not a redirect, until
# /oauth2/authorise/permit is asked with its token) stays on raw curl -
# that's the supported, documented path apps themselves use.
{
  allPodsReady,
  pkgs,
  images,
  k,
  mkVmLab,
  mkVmTest,
  vmNode,
  ssoKanidmVmOverrides,
  authApps,
}:

let
  inherit (pkgs) lib;
  lab = mkVmLab {
    overrides = ssoKanidmVmOverrides;
    extraAppModules = [ authApps ];
  };
  ip = "192.168.1.193";
  domain = "yourdomain.example.com";
  authHost = "auth.${domain}";
  listener = host: "https-${lib.replaceStrings [ "." ] [ "-" ] host}";
  curl =
    host: extra:
    "curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${host}:443:${ip} ${extra} https://${host}";

  # vm-test (tests/labs/network.nix) is a public client: Kanidm requires
  # PKCE for every one (kanidm.github.io/kanidm/stable/integrations/
  # oauth2.html). $verifier: a random code_verifier (RFC 7636);
  # $challenge: its S256 code_challenge, in pure coreutils (no openssl in
  # this image).
  pkce = ''
    verifier=$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=\n')
    hex=$(printf '%s' "$verifier" | sha256sum | cut -d' ' -f1)
    esc=$(printf '%s' "$hex" | sed 's/\(..\)/\\x\1/g')
    challenge=$(printf "$esc" | base64 | tr '+/' '-_' | tr -d '=\n')
  '';

  # alice (tests/labs.nix' baseVars wireguardUsers): its generated
  # password, fetched from its Secret (never a fixture: nixlab generates
  # one per-install, docs/secrets.md) - kanidm-set-passwords has already
  # given it to Kanidm by the time the subtest below waits on its own
  # completion marker (kanidm-provision and kanidm-set-passwords are
  # native sidecars: a readiness wait on the Deployment alone doesn't
  # tell them apart from "still provisioning", unlike the regular init
  # containers before them).
  fetchPassword = "pass=$(${k} -n kanidm get secret kanidm -o jsonpath='{.data.password-alice}' | base64 -d)";
  authJar = "/tmp/jar.txt";
  # alice's own raw token (login, below, writes it too): server/core/src/
  # https/oauth2.rs's own routes (authorise, its permit, /oauth2/token)
  # extract identity through AuthorisationHeaders, never
  # VerifiedClientInformation - the Authorization header only, no cookie
  # fallback (unlike /v1/person/*/_credential/_update, the last subtest
  # below) - so the OIDC subtest sends this as one instead of the cookie
  # jar it can't use there.
  authToken = "/tmp/alice-token";
  # The CLI (nixpkgs' own kanidm_1_12, environment.systemPackages below -
  # native.nix's own comment on the package) against the real route a
  # browser takes too - the gateway's own hostname and certificate, same
  # as every curl call in this file (never 127.0.0.1, never skipping
  # verification).
  kanidmCli = "kanidm --url https://${authHost} --ca /tmp/ca.crt";
  tokenCache = "$HOME/.cache/kanidm_tokens";
  # `kanidm login` never touches ${authJar} (its own session is a bearer
  # token, cached at ${tokenCache} - tools/cli/src/cli/session.rs,
  # keyed by alice's spn): the second-factor subtest below still wants
  # her session in that cookie jar, unchanged, so this bridges the one
  # token `login` just cached into it as Kanidm's own "bearer" cookie
  # (proto/src/internal/mod.rs' COOKIE_BEARER_TOKEN - the same cookie
  # /v1/auth's own "issue":"cookie" would have set on success; server/
  # core/src/https/extractors/mod.rs's ClientAuthInfo accepts either it
  # or an Authorization header there), and separately into ${authToken}
  # (the raw value, for the OIDC subtest's own header, above).
  login = ''
    set -e
    ${fetchPassword}
    rm -f ${authJar}
    KANIDM_PASSWORD="$pass" ${kanidmCli} login -D alice
    ${kanidmCli} self whoami -D alice --output json | grep -q '"alice'
    token=$(${pkgs.jq}/bin/jq -r '.instances[""].tokens | to_entries[0].value' ${tokenCache})
    [ -n "$token" ] && [ "$token" != null ]
    printf '%s\tFALSE\t/\tTRUE\t4102444800\tbearer\t%s\n' "${authHost}" "$token" > "${authJar}"
    printf '%s' "$token" > ${authToken}
  '';
in
mkVmTest {
  name = "nixlab-sso-kanidm";
  inherit lab;
  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 4;
        diskSize = 8192;
        persist = 8192;
        images = builtins.attrValues images.vm-sso-kanidm;
      })
    ];
    modules.k8s.stripImageDigests = true;
    # The VM has no real DNS (curl's own calls --resolve instead): kanidm
    # has no such flag, so authHost needs a static entry to reach the
    # gateway at all.
    networking.hosts.${ip} = [ authHost ];
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
      pkgs.kanidm_1_12
    ];
  };

  subtests = [
    {
      name = "Kanidm and the gateway come up";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          waitUntil = "${k} get nodes | grep -w Ready";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n gateway-system rollout status deploy/traefik --timeout=10s";
          timeout = 600;
        }
        {
          waitUntil = "${k} -n gateway-system wait --for=condition=Ready certificate/${listener "private.${domain}"} certificate/${listener authHost} --timeout=10s";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n kanidm rollout status deploy/kanidm --timeout=10s";
          timeout = 600;
        }
        {
          succeed = "${k} -n gateway-system get secret ${listener authHost} -o jsonpath='{.data.ca\\.crt}' | base64 -d > /tmp/ca.crt";
        }
        {
          desc = "Kanidm's Service has endpoints";
          waitUntil = "[ -n \"$(${k} -n kanidm get endpoints kanidm -o jsonpath='{.subsets[*].addresses[*].ip}')\" ]";
          timeout = 120;
        }
        {
          desc = "its HTTPRoute is accepted by the gateway, with its refs resolved";
          waitUntil = ''
            a=$(${k} -n kanidm get httproute kanidm -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}')
            r=$(${k} -n kanidm get httproute kanidm -o jsonpath='{.status.parents[0].conditions[?(@.type=="ResolvedRefs")].status}')
            [ "$a" = True ] && [ "$r" = True ]
          '';
          timeout = 120;
        }
        {
          desc = "the gateway itself serves auth.<domain> (through Caddy, to Kanidm's own HTTPS)";
          waitUntil = "[ \"$(${curl authHost "-o /dev/null -w '%{http_code}'"}/status)\" = 200 ]";
          timeout = 120;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "alice signs in with her own password";
      steps = [
        {
          desc = "kanidm-set-passwords has finished giving every identity its password - its own completion marker (neither sidecar's container ever exits: restartPolicy Always, like kanidmd's own), not alice's login retrying until it happens to be done";
          waitUntil = "${k} -n kanidm exec deploy/kanidm -c kanidm-set-passwords -- test -s /tokens/.provisioned";
          # The gateway bring-up just above already took up to five
          # minutes on a contended runner (its own subtest timeout, 900)
          # before provisioning even starts: a bound well past that, not
          # the previous subtest's own retry standing in for one.
          timeout = 600;
        }
        {
          desc = "`kanidm login`, not a zero-click VPN vouching: a real password, her account already given it (kanidm-set-passwords, above)";
          waitUntil = login;
          timeout = 300;
        }
      ];
    }
    {
      name = "an OIDC client gets a token, with PKCE";
      steps = [
        {
          desc = "the public client (vm-test) gets an authorization code, with alice's session - permitting the one-time consent prompt first (Kanidm shows it for every client, including public ones)";
          waitUntil = ''
            ${pkce}
            bearer="Authorization: Bearer $(cat ${authToken})"
            url="https://${authHost}/oauth2/authorise?client_id=vm-test&redirect_uri=http%3A%2F%2Flocalhost%2Fcallback&response_type=code&scope=openid+profile+email&state=vmteststate&code_challenge=$challenge&code_challenge_method=S256"
            resp=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -H "$bearer" -o /tmp/authresp.json -w '%{redirect_url}' "$url")
            if [ -z "$resp" ]; then
              token=$(${pkgs.jq}/bin/jq -r '.ConsentRequested.consent_token // empty' /tmp/authresp.json)
              [ -n "$token" ] || { echo "no redirect and no consent token" >&2; cat /tmp/authresp.json >&2; exit 1; }
              resp=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -H "$bearer" -o /dev/null -w '%{redirect_url}' "https://${authHost}/oauth2/authorise/permit?token=$token")
            fi
            code=$(echo "$resp" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p')
            [ -n "$code" ] || { echo "no authorization code (redirect: $resp)" >&2; exit 1; }
            token=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -X POST \
              -d client_id=vm-test -d grant_type=authorization_code -d "code=$code" \
              -d "code_verifier=$verifier" \
              -d redirect_uri=http://localhost/callback https://${authHost}/oauth2/token | ${pkgs.jq}/bin/jq -r .id_token)
            [ -n "$token" ] && [ "$token" != null ]
          '';
          timeout = 300;
        }
      ];
    }
    {
      name = "the generic oauth2-proxy protects the app behind the login";
      steps = [
        {
          desc = "the open app answers";
          waitUntil = "${curl "public.${domain}" ""}/ | grep -c '^Hostname:' >/dev/null";
          timeout = 300;
        }
        {
          desc = "without a session, the protected app sends you to Kanidm, back to login.<domain>";
          # Kanidm's own OIDC discovery document gives its
          # authorization_endpoint as /ui/oauth2 (its browser-facing login
          # page, which itself drives /oauth2/authorise once signed in) -
          # oauth2-proxy reads that generically and redirects here, never
          # straight to /oauth2/authorise (what a direct, already-
          # authenticated client like the OIDC subtest above uses).
          waitUntil = "r=$(${curl "private.${domain}" "-o /dev/null -w '%{http_code} %{redirect_url}'"}/); echo \"$r\" >&2; case \"$r\" in 302\\ https://${authHost}/ui/oauth2*redirect_uri=https%3A%2F%2Flogin.${domain}%2Foauth2%2Fcallback*) ;; *) exit 1 ;; esac";
          timeout = 300;
        }
      ];
    }
    {
      name = "registering a second factor is reachable";
      steps = [
        {
          desc = "with alice's session, her own self-service credential update starts (not 404: no such route, nor 403: no session) - where passkeys and TOTP are hers to add, never required";
          succeed = "r=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -b ${authJar} -o /dev/null -w '%{http_code}' https://${authHost}/v1/person/alice/_credential/_update); [ \"$r\" = 200 ]";
        }
      ];
    }
  ];

  onFailure = [
    "${k} -n kanidm logs deploy/kanidm -c kanidm-domain-rename --tail=60 || true"
    "${k} -n kanidm logs deploy/kanidm -c kanidm-capture-idm-admin-password --tail=60 || true"
    "${k} -n kanidm logs deploy/kanidm -c kanidmd --tail=60 || true"
    "${k} -n kanidm logs deploy/kanidm -c kanidm-provision --tail=60 || true"
    "${k} -n kanidm logs deploy/kanidm -c kanidm-set-passwords --tail=60 || true"
    "${k} -n kanidm logs deploy/kanidm -c kanidm --tail=40 || true"
    "${k} -n kanidm get pods -o wide"
    "${k} -n kanidm describe pod -l app.kubernetes.io/name=kanidm | tail -60"
    "${k} -n gateway-system logs deploy/traefik --tail=20"
    "${k} -n private get middleware,httproute -o yaml | head -60"
    "${k} -n kanidm get middleware,httproute,networkpolicy,endpoints -o wide"
    "curl -sS -v --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} https://${authHost}/status 2>&1 | tail -30"
    "${k} get certificate,certificaterequest,order,challenge -A -o wide"
    "${k} -n gateway-system describe certificate ${listener authHost}"
    "${k} -n gateway-system describe certificate ${listener "private.${domain}"}"
    "${k} -n kanidm describe certificate kanidm-tls"
    "${k} -n dns-system get pods -o wide"
    "${k} -n dns-system logs deploy/cert-manager --tail=40"
    "${k} -n gateway-system get gateway nixlab -o yaml"
  ];
}
