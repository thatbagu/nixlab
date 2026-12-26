# NixOS VM test of Kanidm as the SSO provider, without Kubernetes
# (sso.provider = "kanidm", capabilities.native: nixpkgs' services.kanidm,
# unlike Dex). One machine: Kanidm's own HTTPS behind Caddy (it refuses
# plain HTTP, unlike Authelia's backend), the generic oauth2-proxy in
# front of an app (apps.<name>.auth: Kanidm's forwardAuth is null, like
# Dex's).
{
  pkgs,
  images,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
  whoamiNative,
}:

let
  domain = "yourdomain.example.com";
  authHost = "auth.${domain}";
  app = "whoami.${domain}";
  login = "login.${domain}";
  rootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  curl =
    extra:
    "curl -sS --max-time 10 --cacert ${rootCa} --resolve ${authHost}:443:127.0.0.1 --resolve ${app}:443:127.0.0.1 --resolve ${login}:443:127.0.0.1 ${extra}";

  # vm-test is a public client: Kanidm requires PKCE for every one.
  # $verifier: a random code_verifier (RFC 7636); $challenge: its S256
  # code_challenge, in pure coreutils (no openssl in this image).
  pkce = ''
    verifier=$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=\n')
    hex=$(printf '%s' "$verifier" | sha256sum | cut -d' ' -f1)
    esc=$(printf '%s' "$hex" | sed 's/\(..\)/\\x\1/g')
    challenge=$(printf "$esc" | base64 | tr '+/' '-_' | tr -d '=\n')
  '';
  authJar = "/tmp/jar";
  # alice's own raw token (login' writes it below): server/core/src/
  # https/oauth2.rs's own routes (authorise, its permit, /oauth2/token)
  # extract identity through AuthorisationHeaders, never
  # VerifiedClientInformation - the Authorization header only, no cookie
  # fallback (unlike /v1/person/*/_credential/_update, the last subtest
  # below) - so the OIDC subtest sends this as one instead of the cookie
  # jar it can't use there.
  authToken = "/tmp/alice-token";
  # /v1/auth's stepped login (Init2/Begin/Cred) is browser-internal and
  # unsupported for a direct client (kanidm/kanidm#3672, #4195 - its
  # maintainers point at the CLI or OAuth2 instead): alice's own login
  # below drives `kanidm login` instead, the same package (pkgs.kanidm_1_12)
  # and route (through Caddy, its real certificate) as everything else
  # here.
  kanidmCli = "kanidm --url https://${authHost} --ca ${rootCa}";
  tokenCache = "$HOME/.cache/kanidm_tokens";
  # `kanidm login` never touches ${authJar} (its own session is a bearer
  # token, cached at ${tokenCache} - tools/cli/src/cli/session.rs, keyed
  # by alice's spn): the second-factor subtest below still wants her
  # session in that cookie jar, unchanged, so this bridges the one token
  # `login` just cached into it as Kanidm's own "bearer" cookie (proto/
  # src/internal/mod.rs' COOKIE_BEARER_TOKEN - the same cookie /v1/auth's
  # own "issue":"cookie" would have set on success; server/core/src/
  # https/extractors/mod.rs's ClientAuthInfo accepts either it or an
  # Authorization header there), and separately into ${authToken} (the
  # raw value, for the OIDC subtest's own header, above).
  login' = ''
    set -e
    pass=$(cat /run/secrets/nixlab-kanidm-password-alice)
    rm -f ${authJar}
    KANIDM_PASSWORD="$pass" ${kanidmCli} login -D alice
    ${kanidmCli} self whoami -D alice --output json | grep -q '"alice'
    token=$(jq -r '.instances[""].tokens | to_entries[0].value' ${tokenCache})
    [ -n "$token" ] && [ "$token" != null ]
    printf '%s\tFALSE\t/\tTRUE\t4102444800\tbearer\t%s\n' "${authHost}" "$token" > "${authJar}"
    printf '%s' "$token" > ${authToken}
  '';

  lab = mkVmLab {
    overrides = nativeSingle // {
      sso = {
        enable = true;
        provider = "kanidm";
        # The same relaxation as the Kubernetes lab's (tests/labs/
        # network.nix): this lab's identities only ever get a generated
        # password, never a passkey/TOTP, so Kanidm's default (MFA
        # required) would reject committing it.
        requireMfa = false;
        clients = [
          {
            id = "vm-test";
            public = true;
            redirectURIs = [ "http://localhost/callback" ];
          }
          # The generic oauth2-proxy (apps/auth.nix, the login below) is
          # its own client too: the oauth2-proxy Secret's existing
          # client-id (tests/vm/secrets/k8s/auth/oauth2-proxy.yaml,
          # "test-client-id") and auth.oidcIssuer's path, below.
          {
            id = "test-client-id";
            public = true;
            redirectURIs = [ "https://${login}/oauth2/callback" ];
          }
        ];
      };
      auth = {
        provider = "oidc";
        oidcIssuer = "https://${authHost}/oauth2/openid/test-client-id";
        allowedEmails = [ "alice@example.com" ];
      };
    };
    replace.nodes.tmaster = soloMaster "192.168.1.1";
    extraAppModules = [ (whoamiNative { auth = true; }) ];
  };
in
mkVmTest {
  name = "nixlab-sso-kanidm-native";
  inherit lab;
  node = {
    imports = [ (vmNode lab "tmaster" { cores = 2; }) ];
    virtualisation.oci-containers.containers.whoami.imageFile = images.vm-native-app.whoami;
    # oauth2-proxy itself (not this test's own curl calls, which --resolve
    # instead) needs to resolve authHost to reach Kanidm's own OIDC
    # discovery (auth.oidcIssuer, above): a real lab's own DNS server
    # (Pi-hole/AdGuard/...) does this for every app; this VM runs none.
    networking.hosts."127.0.0.1" = [ authHost ];
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
      pkgs.kanidm_1_12
    ];
  };

  subtests = [
    {
      name = "Caddy and Kanidm come up";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        { waitForUnit = "podman-whoami.service"; }
        {
          waitForUnit = "kanidm.service";
          timeout = 300;
        }
        {
          desc = "Caddy made its internal CA";
          waitUntil = "test -s ${rootCa}";
          timeout = 120;
        }
        {
          desc = "Kanidm answers at auth.<domain> (through Caddy, to its own HTTPS)";
          waitUntil = "[ \"$(${curl "-o /dev/null -w '%{http_code}'"} https://${authHost}/status)\" = 200 ]";
          timeout = 300;
        }
      ];
    }
    {
      name = "alice signs in with her own password";
      steps = [
        {
          desc = "kanidm-provision (persons, their passwords, OAuth2 clients) has finished successfully, before anyone logs in - its own readiness signal, not alice's login retrying until it happens to be done";
          waitForUnit = "kanidm-provision.service";
          timeout = 120;
        }
        {
          desc = "`kanidm login`, her generated password (never a fixture: fetched from where it's decrypted); her account already given it (kanidm-provision, above)";
          waitUntil = login';
          timeout = 300;
        }
      ];
    }
    {
      name = "an OIDC client gets a token, with PKCE";
      steps = [
        {
          desc = "the public client (vm-test) gets an authorization code, with alice's session - permitting the one-time consent prompt first";
          succeed = ''
            ${pkce}
            bearer="Authorization: Bearer $(cat ${authToken})"
            url="https://${authHost}/oauth2/authorise?client_id=vm-test&redirect_uri=http%3A%2F%2Flocalhost%2Fcallback&response_type=code&scope=openid+profile+email&state=vmteststate&code_challenge=$challenge&code_challenge_method=S256"
            resp=$(${curl "-H \"$bearer\" -o /tmp/authresp.json -w '%{redirect_url}'"} "$url")
            if [ -z "$resp" ]; then
              token=$(jq -r '.ConsentRequested.consent_token // empty' /tmp/authresp.json)
              [ -n "$token" ] || { echo "no redirect and no consent token" >&2; cat /tmp/authresp.json >&2; exit 1; }
              resp=$(${curl "-H \"$bearer\" -o /dev/null -w '%{redirect_url}'"} "https://${authHost}/oauth2/authorise/permit?token=$token")
            fi
            code=$(echo "$resp" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p')
            [ -n "$code" ] || { echo "no authorization code (redirect: $resp)" >&2; exit 1; }
            token=$(${curl "-X POST -d client_id=vm-test -d grant_type=authorization_code -d code=$code -d code_verifier=$verifier -d redirect_uri=http://localhost/callback"} https://${authHost}/oauth2/token | jq -r .id_token)
            [ -n "$token" ] && [ "$token" != null ]
          '';
          timeout = 120;
        }
      ];
    }
    {
      name = "the generic oauth2-proxy protects the app, instead of a forward-auth endpoint of Kanidm's own";
      steps = [
        {
          # Kanidm's own OIDC discovery document gives its
          # authorization_endpoint as /ui/oauth2 (its browser-facing login
          # page, which itself drives /oauth2/authorise once signed in) -
          # oauth2-proxy reads that generically and redirects here, never
          # straight to /oauth2/authorise (what a direct, already-
          # authenticated client like the OIDC subtest above uses).
          desc = "without a session, the app sends you to Kanidm's own login page, back to login.<domain>";
          succeed = "r=$(${curl "-o /dev/null -w '%{http_code} %{redirect_url}'"} https://${app}/); echo \"$r\" >&2; case \"$r\" in 302\\ https://${authHost}/ui/oauth2*redirect_uri=https%3A%2F%2F${login}%2Foauth2%2Fcallback*) ;; *) exit 1 ;; esac";
        }
      ];
    }
    {
      name = "registering a second factor is reachable";
      steps = [
        {
          desc = "with alice's session, her own self-service credential update starts";
          succeed = "r=$(${curl "-b ${authJar} -o /dev/null -w '%{http_code}'"} https://${authHost}/v1/person/alice/_credential/_update); [ \"$r\" = 200 ]";
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u kanidm -u kanidm-tls-cert -u kanidm-domain-rename -u kanidm-recover -u kanidm-provision -u oauth2-proxy -u caddy --no-pager | tail -120"
  ];
}
