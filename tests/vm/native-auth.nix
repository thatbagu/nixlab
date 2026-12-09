# NixOS VM test of logging in to a native app (auth = true) without
# Kubernetes: Caddy asks oauth2-proxy (forward_auth) before the app, the
# login at login.<domain>. The VM has no internet, so an OIDC provider runs
# on it in GitHub's place: Dex, with two accounts, only alice's email in
# auth.allowedEmails. Checks that a visitor without a session is sent to the
# provider (back to login.<domain>), that alice gets through to the app once
# logged in, and that mallory, whom the provider vouches for too, is refused.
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
  issuer = "http://127.0.0.1:5556/dex";
  lab = mkVmLab {
    overrides = nativeSingle // {
      auth = {
        provider = "oidc";
        oidcIssuer = issuer;
        allowedEmails = [ "alice@example.com" ];
      };
    };
    replace.nodes.tmaster = soloMaster "192.168.1.1";
    extraAppModules = [ (whoamiNative { auth = true; }) ];
  };
  app = "whoami.${domain}";
  login = "login.${domain}";
  rootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  curl = "curl -sS --max-time 10 --cacert ${rootCa} --resolve ${app}:443:127.0.0.1 --resolve ${login}:443:127.0.0.1";
  # Logs in as `who` (password "password") with a fresh cookie jar, from the
  # app: its redirects to Dex's login form, the form posted, then back
  # through the callback at login.<domain> to the app. Prints the last
  # answer's status, then its body.
  logIn = who: ''
    rm -f /tmp/jar
    form=$(${curl} -c /tmp/jar -b /tmp/jar -L -o /dev/null -w '%{url_effective}' https://${app}/)
    echo "form: $form" >&2
    case "$form" in ${issuer}/auth/local*) ;; *) exit 1 ;; esac
    ${curl} -c /tmp/jar -b /tmp/jar -L -w '\n%{http_code}\n' --data-urlencode login=${who}@example.com --data-urlencode password=password "$form" > /tmp/out
    tail -1 /tmp/out
    cat /tmp/out
  '';
in
mkVmTest {
  name = "nixlab-native-auth";
  inherit lab;
  node = {
    imports = [ (vmNode lab "tmaster" { cores = 2; }) ];
    virtualisation.oci-containers.containers.whoami.imageFile = images.vm-native-app.whoami;
    environment.systemPackages = [ pkgs.curl ];
    # The stand-in for the login provider (test only: nixlab doesn't run it).
    services.dex = {
      enable = true;
      settings = {
        inherit issuer;
        storage.type = "memory";
        web.http = "127.0.0.1:5556";
        enablePasswordDB = true;
        oauth2.skipApprovalScreen = true;
        # The client in the VM tests' Secret (vm/secrets/k8s/auth).
        staticClients = [
          {
            id = "test-client-id";
            secret = "test-client-secret";
            name = "nixlab";
            redirectURIs = [ "https://${login}/oauth2/callback" ];
          }
        ];
        # Both with the password "password" (Dex's example hash).
        staticPasswords =
          map
            (who: {
              email = "${who}@example.com";
              hash = "$2a$10$2b2cU8CPhOTaGrs1HRQuAueS7JTT5ZHsHSzYiFPm1leZck7Mc8T4W";
              username = who;
              userID = "${who}-id";
            })
            [
              "alice"
              "mallory"
            ];
      };
    };
    # oauth2-proxy reads the provider's discovery document when it starts.
    systemd.services.oauth2-proxy = {
      after = [ "dex.service" ];
      wants = [ "dex.service" ];
    };
  };

  subtests = [
    {
      name = "Caddy, the login and the app come up";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        {
          waitForUnit = "podman-whoami.service";
          timeout = 300;
        }
        { waitForUnit = "dex.service"; }
        {
          waitForUnit = "oauth2-proxy.service";
          timeout = 300;
        }
        {
          desc = "Caddy made its internal CA";
          waitUntil = "test -s ${rootCa}";
          timeout = 120;
        }
        {
          desc = "the login answers at login.<domain>";
          waitUntil = "${curl} https://${login}/ping | grep -c OK >/dev/null";
          timeout = 120;
        }
      ];
    }
    {
      name = "without a session, the app sends you to log in";
      steps = [
        {
          desc = "to the provider, coming back to login.<domain>";
          succeed = "r=$(${curl} -o /dev/null -w '%{http_code} %{redirect_url}' https://${app}/); echo \"$r\" >&2; case \"$r\" in 302\\ ${issuer}/auth*redirect_uri=https%3A%2F%2F${login}%2Foauth2%2Fcallback*) ;; *) exit 1 ;; esac";
        }
        {
          desc = "the app isn't served";
          fail = "${curl} https://${app}/ | grep -c '^Hostname:'";
        }
      ];
    }
    {
      name = "alice, allowed, gets the app; mallory doesn't";
      steps = [
        {
          desc = "alice logs in and sees the app, as herself";
          succeed = "out=$(${logIn "alice"}); echo \"$out\" >&2; [ \"$(echo \"$out\" | head -1)\" = 200 ] && echo \"$out\" | grep -c '^Hostname:' >/dev/null && echo \"$out\" | grep -ic '^X-Auth-Request-Email: alice@example.com' >/dev/null";
        }
        {
          desc = "with her session, the app answers directly";
          succeed = "${curl} -b /tmp/jar https://${app}/ | grep -c '^Hostname:' >/dev/null";
        }
        {
          desc = "mallory logs in, is refused, and never sees the app";
          succeed = "out=$(${logIn "mallory"}); echo \"$out\" >&2; [ \"$(echo \"$out\" | head -1)\" = 403 ] && ! echo \"$out\" | grep -c '^Hostname:'";
        }
        {
          desc = "nor with what the login gave her";
          fail = "${curl} -b /tmp/jar https://${app}/ | grep -c '^Hostname:'";
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u caddy -u oauth2-proxy -u dex --no-pager | tail -60"
  ];
}
