# NixOS VM test of Authelia as the SSO provider, without Kubernetes
# (sso.provider = "authelia", capabilities.native: nixpkgs' services.
# authelia, unlike Dex, which can't run outside Kubernetes). One machine:
# Caddy's forward_auth in front of an app (auth = true), Authelia itself
# instead of oauth2-proxy (apps.<name>.auth reads the contract's
# forwardAuth, modules/nixos/native/gateway).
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
    };
    replace.nodes.tmaster = soloMaster "192.168.1.1";
    extraAppModules = [ (whoamiNative { auth = true; }) ];
  };
in
mkVmTest {
  name = "nixlab-sso-authelia-native";
  inherit lab;
  node = {
    imports = [ (vmNode lab "tmaster" { cores = 2; }) ];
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
            code=""
            url="https://${authHost}/api/oidc/authorization?client_id=vm-test&redirect_uri=http%3A%2F%2Flocalhost%2Fcallback&response_type=code&scope=openid+profile+email&state=vmteststate"
            for _ in 1 2 3 4 5; do
              next=$(${curl "-b /tmp/jar -o /dev/null -w '%{redirect_url}'"} "$url")
              case "$next" in
                http://localhost/callback*) code=$(echo "$next" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p'); break ;;
                "") echo "no redirect from $url" >&2; exit 1 ;;
                *) url=$next ;;
              esac
            done
            [ -n "$code" ] || { echo "no authorization code" >&2; exit 1; }
            token=$(${curl "-X POST -d client_id=vm-test -d grant_type=authorization_code -d code=$code -d redirect_uri=http://localhost/callback"} https://${authHost}/api/oidc/token | jq -r .id_token)
            [ -n "$token" ] && [ "$token" != null ]
          '';
          timeout = 120;
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u authelia-main -u authelia-config -u caddy --no-pager | tail -80"
  ];
}
