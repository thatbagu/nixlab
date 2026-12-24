# NixOS VM test of Authelia as the SSO provider (sso.provider = "authelia"):
# its own login (a password, generated and fetched from its Secret: no
# zero-click VPN vouching, unlike Dex), an OIDC client getting a token, its
# forward-auth protecting an app behind the login (apps.<name>.auth), and
# that a second factor can be registered (TOTP enrolment reachable).
{
  allPodsReady,
  pkgs,
  images,
  k,
  mkVmLab,
  mkVmTest,
  vmNode,
  ssoAutheliaVmOverrides,
  authApps,
}:

let
  inherit (pkgs) lib;
  # The app behind the login (private.<domain>, auth = true) and the open
  # one (public.<domain>): without it, the gateway never makes a
  # private.<domain> listener (so no certificate for it either), and
  # "with alice's session, the protected app answers" below has nothing to
  # ask (the same extraAppModules as authVm/tests/vm/auth.nix, and the
  # sso-authelia-vm snapshot variant, tests/labs/network.nix).
  lab = mkVmLab {
    overrides = ssoAutheliaVmOverrides;
    extraAppModules = [ authApps ];
  };
  ip = "192.168.1.193";
  domain = "yourdomain.example.com";
  authHost = "auth.${domain}";
  listener = host: "https-${lib.replaceStrings [ "." ] [ "-" ] host}";
  curl =
    host: extra:
    "curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${host}:443:${ip} ${extra} https://${host}";

  # vm-test (tests/labs/network.nix) is a public client: Authelia (unlike
  # Dex) refuses the authorization code flow for one without PKCE
  # (authelia.com/configuration/identity-providers/openid-connect/clients/,
  # pkce_challenge_method - enforced for every public client). $verifier:
  # a random code_verifier (RFC 7636); $challenge: its S256
  # code_challenge, in pure coreutils (no openssl in this image).
  pkce = ''
    verifier=$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=\n')
    hex=$(printf '%s' "$verifier" | sha256sum | cut -d' ' -f1)
    esc=$(printf '%s' "$hex" | sed 's/\(..\)/\\x\1/g')
    challenge=$(printf "$esc" | base64 | tr '+/' '-_' | tr -d '=\n')
  '';

  # alice (tests/labs.nix' baseVars wireguardUsers): its generated password,
  # fetched from its Secret (never a fixture: nixlab generates one
  # per-install, docs/secrets.md).
  fetchPassword = "pass=$(${k} -n authelia get secret authelia -o jsonpath='{.data.password-alice}' | base64 -d)";
  login = ''
    ${fetchPassword}
    curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -c /tmp/jar.txt \
      -H 'Content-Type: application/json' -d "{\"username\":\"alice\",\"password\":\"$pass\"}" \
      https://${authHost}/api/firstfactor \
  '';
in
mkVmTest {
  name = "nixlab-sso-authelia";
  inherit lab;
  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 4;
        diskSize = 8192;
        persist = 8192;
        images = builtins.attrValues images.vm-sso-authelia;
      })
    ];
    modules.k8s.stripImageDigests = true;
    environment.systemPackages = [ pkgs.curl ];
  };

  subtests = [
    {
      name = "Authelia and the gateway come up";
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
          waitUntil = "${k} -n authelia rollout status deploy/authelia --timeout=10s";
          timeout = 600;
        }
        {
          succeed = "${k} -n gateway-system get secret ${listener authHost} -o jsonpath='{.data.ca\\.crt}' | base64 -d > /tmp/ca.crt";
        }
        # Authelia's Deployment rolling out Ready (above) doesn't mean the
        # request alice's login needs can reach it yet: its Service's own
        # endpoints (kube-proxy's rules), its HTTPRoute (its own, named
        # like the Deployment: lib/apps/common.nix routeFor) accepted by
        # the gateway with its refs resolved, and the gateway itself
        # actually serving auth.<domain> with it, each take a moment of
        # their own to catch up - a login that outruns them would time out
        # even though the very same request succeeds moments later. Waited
        # for here, explicitly, instead of a longer timeout on the login
        # itself (that would hide which of these it was).
        {
          desc = "Authelia's Service has endpoints";
          waitUntil = "[ -n \"$(${k} -n authelia get endpoints authelia -o jsonpath='{.subsets[*].addresses[*].ip}')\" ]";
          timeout = 120;
        }
        {
          desc = "its HTTPRoute is accepted by the gateway, with its refs resolved";
          waitUntil = ''
            a=$(${k} -n authelia get httproute authelia -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}')
            r=$(${k} -n authelia get httproute authelia -o jsonpath='{.status.parents[0].conditions[?(@.type=="ResolvedRefs")].status}')
            [ "$a" = True ] && [ "$r" = True ]
          '';
          timeout = 120;
        }
        {
          desc = "the gateway itself serves auth.<domain> (its own health endpoint)";
          waitUntil = "[ \"$(${curl authHost "-o /dev/null -w '%{http_code}'"}/api/health)\" = 200 ]";
          timeout = 120;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "alice signs in with her own password";
      steps = [
        {
          desc = "a first-factor login (not Dex's zero-click: a real password)";
          waitUntil = ''${login} | grep -c '"status":"OK"' >/dev/null'';
          timeout = 300;
        }
      ];
    }
    {
      name = "forward-auth protects the app behind the login";
      steps = [
        {
          desc = "without a session, the protected app is refused";
          waitUntil = "r=$(${curl "private.${domain}" "-o /dev/null -w '%{http_code}'"}/); [ \"$r\" != 200 ]";
          timeout = 300;
        }
        {
          desc = "with alice's session, the protected app answers";
          succeed = "curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve private.${domain}:443:${ip} -b /tmp/jar.txt https://private.${domain}/ | grep -c '^Hostname:' >/dev/null";
        }
      ];
    }
    {
      name = "an OIDC client gets a token";
      steps = [
        {
          desc = "the public client (vm-test) gets an authorization code, with alice's session";
          succeed = ''
            ${pkce}
            code=""
            url="https://${authHost}/api/oidc/authorization?client_id=vm-test&redirect_uri=http%3A%2F%2Flocalhost%2Fcallback&response_type=code&scope=openid+profile+email&state=vmteststate&code_challenge=$challenge&code_challenge_method=S256"
            for _ in 1 2 3 4 5; do
              next=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -b /tmp/jar.txt -o /dev/null -w '%{redirect_url}' "$url")
              case "$next" in
                http://localhost/callback*) code=$(echo "$next" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p'); break ;;
                "") echo "no redirect from $url" >&2; exit 1 ;;
                *) url=$next ;;
              esac
            done
            [ -n "$code" ] || { echo "no authorization code" >&2; exit 1; }
            token=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -X POST \
              -d client_id=vm-test -d grant_type=authorization_code -d "code=$code" \
              -d "code_verifier=$verifier" \
              -d redirect_uri=http://localhost/callback https://${authHost}/api/oidc/token | ${pkgs.jq}/bin/jq -r .id_token)
            [ -n "$token" ] && [ "$token" != null ]
          '';
          timeout = 300;
        }
      ];
    }
    {
      name = "a second factor can be registered";
      steps = [
        {
          # Registering a second factor (TOTP, WebAuthn) needs an elevated
          # session first (authelia.com/overview/security/measures/,
          # "One-Time Password"): starting it (her one-factor session is
          # enough, Authelia's own internal/handlers/handler_session_
          # elevation.go) emails her a one-time code - nowhere a browser
          # can reach (no SMTP wired in yet, docs/sso.md), but Authelia's
          # own file notifier still "sends" it without one, so this
          # succeeds (not 404: no route for it, nor 403: no session).
          desc = "starting session elevation (its own one-time code, needed before registering TOTP/WebAuthn), with alice's session";
          succeed = "r=$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} -b /tmp/jar.txt -o /dev/null -w '%{http_code}' -X POST https://${authHost}/api/user/session/elevation); [ \"$r\" = 200 ]";
        }
      ];
    }
  ];

  onFailure = [
    "${k} -n authelia logs deploy/authelia --tail=60"
    "${k} -n authelia get pods -o wide"
    "${k} -n authelia describe pod -l app.kubernetes.io/name=authelia | tail -40"
    "${k} -n gateway-system logs deploy/traefik --tail=20"
    "${k} -n private get middleware,httproute -o yaml | head -60"
    # Its own route, middleware and isolation (auth.<domain> isn't behind
    # the login, so it's never shown by the "private" dump above): is it
    # actually reaching Authelia at all.
    "${k} -n authelia get middleware,httproute,networkpolicy,endpoints -o wide"
    "curl -sS -v --max-time 10 --cacert /tmp/ca.crt --resolve ${authHost}:443:${ip} https://${authHost}/api/health 2>&1 | tail -30"
    # Why the gateway's certificates (auth.<domain>, private.<domain>)
    # never become Ready: cert-manager's own objects and events.
    "${k} get certificate,certificaterequest,order,challenge -A -o wide"
    "${k} -n gateway-system describe certificate ${listener authHost}"
    "${k} -n gateway-system describe certificate ${listener "private.${domain}"}"
    "${k} -n dns-system get pods -o wide"
    "${k} -n dns-system logs deploy/cert-manager --tail=40"
    "${k} -n gateway-system get gateway nixlab -o yaml"
  ];
}
