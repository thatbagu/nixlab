# NixOS VM test of Kanidm as the SSO provider (sso.provider = "kanidm"):
# its own login (a generated password, fetched from its Secret, like
# Authelia's: no zero-click VPN vouching), an OIDC client getting a token
# with PKCE, the generic oauth2-proxy in front of an app (apps.<name>.auth,
# Kanidm's own forward-auth is null, like Dex's), and that registering a
# second factor is reachable.
#
# Kanidm's own REST protocol (never documented as raw JSON, only through
# its CLI and WebUI): the stepped login (/v1/auth, kanidmd_core's
# proto/src/v1/auth.rs: Init2/Begin/Cred, each tagged lowercase) and the
# OAuth2 authorisation code flow's consent step (kanidmd_core's own
# server/core/src/https/oauth2.rs: a first authorisation returns
# ConsentRequested, not a redirect, until /oauth2/authorise/permit is
# asked with its token).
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
  # given it to Kanidm by the time the pod is Running (kanidm-provision
  # and kanidm-set-passwords are native sidecars: a readiness wait on the
  # Deployment doesn't tell them apart from "still provisioning", unlike
  # the regular init containers before them, so the login below has its
  # own retries).
  fetchPassword = "pass=$(${k} -n kanidm get secret kanidm -o jsonpath='{.data.password-alice}' | base64 -d)";
  authJar = "/tmp/jar.txt";
  authCurl =
    body:
    "curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -b ${authJar} -c ${authJar} -H 'Content-Type: application/json' -d ${lib.escapeShellArg body} https://${authHost}/v1/auth";
  login = ''
    ${fetchPassword}
    ${authCurl ''{"step":{"init2":{"username":"alice","issue":"cookie","privileged":false}}}''} >/dev/null
    ${authCurl ''{"step":{"begin":"password"}}''} >/dev/null
    ${authCurl "{\"step\":{\"cred\":{\"password\":\"$pass\"}}}"}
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
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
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
          desc = "the stepped login (not Dex's zero-click: a real password), her account already given it (kanidm-set-passwords, before the pod answered)";
          waitUntil = ''${login} | grep -o '"success"' >/dev/null'';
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
            url="https://${authHost}/oauth2/authorise?client_id=vm-test&redirect_uri=http%3A%2F%2Flocalhost%2Fcallback&response_type=code&scope=openid+profile+email&state=vmteststate&code_challenge=$challenge&code_challenge_method=S256"
            resp=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -b ${authJar} -c ${authJar} -o /tmp/authresp.json -w '%{redirect_url}' "$url")
            if [ -z "$resp" ]; then
              token=$(${pkgs.jq}/bin/jq -r '.ConsentRequested.consent_token // empty' /tmp/authresp.json)
              [ -n "$token" ] || { echo "no redirect and no consent token" >&2; cat /tmp/authresp.json >&2; exit 1; }
              resp=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -b ${authJar} -c ${authJar} -o /dev/null -w '%{redirect_url}' "https://${authHost}/oauth2/authorise/permit?token=$token")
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
          waitUntil = "r=$(${curl "private.${domain}" "-o /dev/null -w '%{http_code} %{redirect_url}'"}/); echo \"$r\" >&2; case \"$r\" in 302\\ https://${authHost}/oauth2/authorise*redirect_uri=https%3A%2F%2Flogin.${domain}%2Foauth2%2Fcallback*) ;; *) exit 1 ;; esac";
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
    "${k} -n kanidm logs deploy/kanidm -c kanidm-recover-idm-admin --tail=60 || true"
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
