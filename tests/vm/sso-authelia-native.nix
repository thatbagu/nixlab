# NixOS VM test of Authelia as the SSO provider, without Kubernetes
# (sso.provider = "authelia", capabilities.native: nixpkgs' services.
# authelia, unlike Dex, which can't run outside Kubernetes). One machine:
# Caddy's forward_auth in front of an app (auth = true), Authelia itself
# instead of oauth2-proxy (apps.<name>.auth reads the contract's
# forwardAuth, modules/core/gateway/caddy), and a real catalog app
# (Nextcloud) as a native OIDC client of it (PLAN 2g.A1: catalog SSO
# natively) - its secret delivered the same way (sops, never the Nix
# store; tests/vm/secrets/k8s/nextcloud/sso-nextcloud.yaml, the same
# fixture a Kubernetes lab with Nextcloud's SSO would decrypt).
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
  rootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  curl =
    extra:
    "curl -sS --max-time 10 --cacert ${rootCa} --resolve ${authHost}:443:127.0.0.1 --resolve ${app}:443:127.0.0.1 ${extra}";

  # vm-test is a public client: Authelia (unlike Dex) refuses the
  # authorization code flow for one without PKCE (authelia.com/
  # configuration/identity-providers/openid-connect/clients/,
  # pkce_challenge_method - enforced for every public client). $verifier:
  # a random code_verifier (RFC 7636); $challenge: its S256
  # code_challenge, in pure coreutils (no openssl in this image).
  pkce = ''
    verifier=$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=\n')
    hex=$(printf '%s' "$verifier" | sha256sum | cut -d' ' -f1)
    esc=$(printf '%s' "$hex" | sed 's/\(..\)/\\x\1/g')
    challenge=$(printf "$esc" | base64 | tr '+/' '-_' | tr -d '=\n')
  '';
  # Nextcloud: a real catalog app, both runtimes (tier = "popular"), its
  # own OIDC client (user_oidc) set up against the same issuer/clientId/
  # secretFile shape as Kubernetes (catalog/nextcloud.nix's nextcloud-sso
  # oneshot, unchanged).
  nextcloudHost = "nextcloud.yourdomain.example.com";
  nextcloudSecret = "/run/secrets/nixlab-nextcloud-sso-client-secret";
  lab = mkVmLab {
    overrides = nativeSingle // {
      sso = {
        enable = true;
        provider = "authelia";
        clients = [
          {
            id = "vm-test";
            public = true;
            redirectURIs = [ "http://localhost/callback" ];
          }
        ];
      };
      apps.nextcloud = {
        enable = true;
        sso = true;
      };
    };
    replace.nodes.tmaster = soloMaster "192.168.1.1";
    extraAppModules = [ (whoamiNative { auth = true; }) ];
  };
in
mkVmTest {
  name = "nixlab-sso-authelia-native";
  inherit lab;
  node = {
    imports = [
      (vmNode lab "tmaster" {
        cores = 2;
        memory = 4096;
        diskSize = 8192;
        persist = 4096;
      })
    ];
    virtualisation.oci-containers.containers.whoami.imageFile = images.vm-native-app.whoami;
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
    ];
  };

  subtests = [
    {
      name = "Caddy and Authelia come up";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        { waitForUnit = "podman-whoami.service"; }
        {
          waitForUnit = "authelia-main.service";
          timeout = 300;
        }
        {
          desc = "Caddy made its internal CA";
          waitUntil = "test -s ${rootCa}";
          timeout = 120;
        }
        {
          desc = "Authelia answers at auth.<domain>";
          waitUntil = "${curl ""} https://${authHost}/api/health | grep -ic OK >/dev/null";
          timeout = 300;
        }
      ];
    }
    {
      name = "alice signs in with her own password";
      steps = [
        {
          desc = "a first-factor login, her generated password (never a fixture: fetched from where it's decrypted)";
          succeed = ''
            pass=$(cat /run/secrets/nixlab-authelia-password-alice)
            ${curl "-c /tmp/jar -H 'Content-Type: application/json' -d \"{\\\"username\\\":\\\"alice\\\",\\\"password\\\":\\\"$pass\\\"}\""} -X POST https://${authHost}/api/firstfactor | grep -c '"status":"OK"' >/dev/null
          '';
          timeout = 120;
        }
      ];
    }
    {
      name = "forward-auth protects the app, instead of oauth2-proxy";
      steps = [
        {
          desc = "without a session, the app is refused";
          succeed = "r=$(${curl "-o /dev/null -w '%{http_code}'"} https://${app}/); [ \"$r\" != 200 ]";
        }
        {
          desc = "with alice's session, the app answers";
          succeed = "${curl "-b /tmp/jar"} https://${app}/ | grep -c '^Hostname:' >/dev/null";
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
              next=$(${curl "-b /tmp/jar -o /dev/null -w '%{redirect_url}'"} "$url")
              case "$next" in
                http://localhost/callback*) code=$(echo "$next" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p'); break ;;
                "") echo "no redirect from $url" >&2; exit 1 ;;
                *) url=$next ;;
              esac
            done
            [ -n "$code" ] || { echo "no authorization code" >&2; exit 1; }
            token=$(${curl "-X POST -d client_id=vm-test -d grant_type=authorization_code -d code=$code -d code_verifier=$verifier -d redirect_uri=http://localhost/callback"} https://${authHost}/api/oidc/token | jq -r .id_token)
            [ -n "$token" ] && [ "$token" != null ]
          '';
          timeout = 120;
        }
      ];
    }
    {
      name = "a native catalog app (Nextcloud) is a real OIDC client of native Authelia";
      steps = [
        {
          desc = "nextcloud-sso: a oneshot, no RemainAfterExit (it's \"inactive\" again once done, as forgejo-admin's is: waitForUnit would fail on that), so wait for its Result instead";
          waitUntil = "[ \"$(systemctl show -P Result nextcloud-sso.service)\" = success ]";
          timeout = 600;
        }
        {
          desc = "Nextcloud's own \"VPN\" login provider was set up with its real issuer, client id and secret (the same occ call as on Kubernetes; a quiet failure would still leave the unit \"successful\", so the journal is checked instead)";
          succeed = "! journalctl -u nextcloud-sso --no-pager | grep -q \"Couldn't set up the VPN login provider\"";
        }
        {
          desc = "the real catalog client (nextcloud) gets a token too: its generated secret, delivered the same way (sops, never the Nix store) a Kubernetes lab's Secret would be, is accepted by Authelia, with alice's session";
          succeed = ''
            secret=$(cat ${nextcloudSecret})
            redirect="https://${nextcloudHost}/index.php/apps/user_oidc/code"
            enc=$(jq -rn --arg v "$redirect" '$v|@uri')
            code=""
            url="https://${authHost}/api/oidc/authorization?client_id=nextcloud&redirect_uri=$enc&response_type=code&scope=openid+profile+email&state=ncteststate"
            for _ in 1 2 3 4 5; do
              next=$(${curl "-b /tmp/jar -o /dev/null -w '%{redirect_url}'"} "$url")
              case "$next" in
                "$redirect"*) code=$(echo "$next" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p'); break ;;
                "") echo "no redirect from $url" >&2; exit 1 ;;
                *) url=$next ;;
              esac
            done
            [ -n "$code" ] || { echo "no authorization code" >&2; exit 1; }
            # A confidential client (unlike vm-test, public): Authelia's
            # default token_endpoint_auth_method is client_secret_basic
            # (HTTP Basic, "nextcloud:$secret"), not client_secret_post.
            token=$(${curl "-u nextcloud:$secret -X POST -d grant_type=authorization_code -d code=$code -d redirect_uri=$redirect"} https://${authHost}/api/oidc/token | jq -r .id_token)
            [ -n "$token" ] && [ "$token" != null ]
          '';
          timeout = 180;
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u authelia-main -u authelia-config -u caddy --no-pager | tail -80"
    "journalctl -u nextcloud-setup -u nextcloud-sso -u phpfpm-nextcloud -u postgresql --no-pager | tail -80"
  ];
}
