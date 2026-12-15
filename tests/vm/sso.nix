# NixOS VM test of single sign-on and the VPN pod, end to end, with three
# machines: the real master configuration (VPN, cert-manager, Dex), a
# WireGuard client, "alice" (admin), and another, "visitor", bob's device
# (a group of his own allowed one LAN address, "the printer"). Machines are
# numbered by name: client .1 (also the LAN's DNS server, upstreamDns, and
# the printer, .250, and a LAN host outside bob's group, .251), tmaster .2,
# visitor .3. Checks that:
# - alice gets signed in over the VPN with no password or prompt: a real OIDC
#   authorization-code login against https://auth.<domain> returns an ID
#   token for "alice"
# - alice can't impersonate anyone: sending X-Remote-User: bob still gets her
#   a token for alice
# - nobody outside the VPN gets an identity: a request from the cluster (not
#   a VPN address) with a forged X-Remote-User: alice gets no login
# - pods reach the provider at auth.<domain> (the cluster DNS rewrite)
# - a confidential client (sso.clients without public) signs in with its
#   generated secret, delivered to Dex and to its namespace, and not without
# - the pod's per-peer firewall, peer to peer: alice (admin) reaches bob's
#   device (ping, and a TCP connection to a port it listens on: his replies
#   pass); bob can't start anything to alice; bob gets DNS from the DNS
#   server and reaches his group's network, the printer, and nothing else on
#   the LAN (another host, the DNS server beyond port 53)
{
  allPodsReady,
  pkgs,
  images,
  k,
  mkVmLab,
  mkVmTest,
  vmNode,
  ssoVmOverrides,
}:

let
  inherit (pkgs) lib;
  lab = mkVmLab {
    # bob (tests/labs.nix) in a group allowed only the printer.
    overrides = lib.recursiveUpdate ssoVmOverrides {
      vpn.groups.visitors.allowedNetworks = [ "${printer}/32" ];
      wireguardUsers.bob.group = "visitors";
    };
  };
  # On the client's LAN interface (added by the test): bob's group's one
  # network, and a LAN host outside it.
  printer = "192.168.1.250";
  nas = "192.168.1.251";
  domain = "yourdomain.example.com";
  authHost = "auth.${domain}";

  # The server's WireGuard public key (tests/vm/secrets.yaml).
  serverPublicKey = "xHj/P5VNjPgwh/3dk0M+PV8O8TFV+5JSQIxKIpw2m3g=";

  # A minimal OIDC client: the authorization-code flow against Dex through
  # the given address, printing the ID token's "name" claim (fails without a
  # login). Extra arguments go to every curl call (e.g. a forged header).
  # CLIENT (default vm-test, public) and SECRET: the client and its secret.
  oidcLogin = pkgs.writeShellApplication {
    name = "oidc-login";
    runtimeInputs = with pkgs; [
      curl
      jq
      coreutils
      gnused
    ];
    text = ''
      ip=$1; shift
      c=(curl -sk --max-time 20 --resolve "${authHost}:443:$ip" "$@")
      client=''${CLIENT:-vm-test}
      url="https://${authHost}/auth?client_id=$client&redirect_uri=http%3A%2F%2Flocalhost%2Fcallback&response_type=code&scope=openid+profile+email+groups&state=vmtest"
      code=""
      for _ in 1 2 3 4 5 6 7 8; do
        next=$("''${c[@]}" -o /dev/null -w '%{redirect_url}' "$url")
        case "$next" in
          http://localhost/callback*) code=$(sed -n 's/.*[?&]code=\([^&]*\).*/\1/p' <<<"$next"); break ;;
          "") echo "no redirect from $url" >&2; exit 1 ;;
          *) url=$next ;;
        esac
      done
      [[ -n "$code" ]] || { echo "no authorization code" >&2; exit 1; }
      auth=(-d "client_id=$client")
      [[ -n "''${SECRET:-}" ]] && auth=(-u "$client:$SECRET")
      token=$("''${c[@]}" -X POST "https://${authHost}/token" \
        -d grant_type=authorization_code -d "code=$code" \
        -d redirect_uri=http://localhost/callback "''${auth[@]}" | jq -r .id_token)
      [[ -n "$token" && "$token" != null ]] || { echo "no ID token" >&2; exit 1; }
      payload=$(cut -d. -f2 <<<"$token" | tr '_-' '/+')
      while (( ''${#payload} % 4 )); do payload="$payload="; done
      # The claim to print: CLAIM (default name); not a string: as JSON.
      base64 -d <<<"$payload" | jq -r --arg c "''${CLAIM:-name}" '.[$c] | if type == "string" then . else tojson end'
    '';
  };
in
mkVmTest {
  name = "nixlab-sso";
  inherit lab;

  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 4;
        diskSize = 8192;
        persist = 12288;
        images = builtins.attrValues images.vm-sso;
      })
    ];
    # The VPN's port (MetalLB is off: k3s' own load balancer uses the node).
    networking.firewall.allowedUDPPorts = [ 51820 ];
    # Preloaded images keep only their tag (no internet to resolve digests).
    modules.k8s.stripImageDigests = true;
    environment.systemPackages = [ oidcLogin ];
  };

  extraNodes.client =
    { nodes, ... }:
    {
      networking.wg-quick.interfaces.wg0 = {
        address = [ "10.0.100.2/32" ]; # alice (tests/labs.nix)
        privateKeyFile = "${./alice-wg-private.key}";
        peers = [
          {
            publicKey = serverPublicKey;
            # By IPv4: the test network also gives tmaster an IPv6 address, which
            # the (IPv4-only) cluster doesn't listen on.
            endpoint = "${nodes.tmaster.networking.primaryIPAddress}:51820";
            allowedIPs = [ "10.0.100.0/24" ];
            persistentKeepalive = 5;
          }
        ];
      };
      environment.systemPackages = [
        oidcLogin
        pkgs.iputils
        pkgs.curl
      ];
      # The LAN's DNS server (upstreamDns, 192.168.1.1: the VPN's DNS without
      # Pi-hole), answering one name.
      services.dnsmasq = {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          no-resolv = true;
          address = "/printer.lan/${printer}";
        };
      };
      networking.firewall.allowedUDPPorts = [ 53 ];
      networking.firewall.allowedTCPPorts = [ 53 ];
    };

  # bob's device (tests/labs.nix: 10.0.100.3; its key's public half is bob's
  # in wireguard-secrets), listening on port 8080. Its tunnel routes the VPN
  # and the three LAN addresses it tries (not the server's: that's its
  # endpoint).
  extraNodes.visitor =
    { nodes, ... }:
    {
      networking.wg-quick.interfaces.wg0 = {
        address = [ "10.0.100.3/32" ];
        privateKeyFile = "${./wg-client2-test.key}";
        peers = [
          {
            publicKey = serverPublicKey;
            endpoint = "${nodes.tmaster.networking.primaryIPAddress}:51820";
            allowedIPs = [
              "10.0.100.0/24"
              "192.168.1.1/32"
              "${printer}/32"
              "${nas}/32"
            ];
            persistentKeepalive = 5;
          }
        ];
      };
      systemd.services.hello = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          DynamicUser = true;
          ExecStart = "${pkgs.busybox}/bin/httpd -f -p 8080 -h ${pkgs.writeTextDir "index.html" "bob here"}";
        };
      };
      networking.firewall.allowedTCPPorts = [ 8080 ];
      environment.systemPackages = [
        pkgs.iputils
        pkgs.dig
      ];
    };

  subtests = [
    {
      name = "the VPN pod runs with Dex, behind a certificate";
      steps = [
        { waitForUnit = "k3s.service"; }
        { waitUntil = "${k} get nodes | grep -w Ready"; }
        # Without GitOps the master decrypts and applies the Secrets.
        {
          waitForUnit = "nixlab-k8s-secrets.service";
          timeout = 600;
        }
        {
          desc = "the Secrets are delivered";
          waitUntil = "${k} -n wireguard-system get secret wireguard-secrets";
          timeout = 600;
        }
        {
          waitUntil = "${k} -n wireguard-system wait --for=condition=Ready certificate/sso-tls --timeout=10s";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n wireguard-system rollout status deploy/wireguard --timeout=10s";
          timeout = 600;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "pods reach the provider at auth.<domain>";
      steps = [
        # A separate pod, like an app exchanging a code.
        {
          succeed = "${k} -n default run probe --image=${images.vm-sso.alpine.ref} --image-pull-policy=IfNotPresent --restart=Never --command -- sleep 3600";
        }
        { waitUntil = "${k} -n default wait --for=condition=Ready pod/probe --timeout=10s"; }
        {
          desc = "auth.<domain> resolves to the VPN pod's proxy Service (cluster DNS rewrite)";
          waitUntil = "${k} -n default exec probe -- nslookup ${authHost} | grep -c \"$(${k} -n wireguard-system get svc wireguard-proxy -o jsonpath='{.spec.clusterIP}')\" >/dev/null";
        }
        {
          desc = "and serves the provider's discovery document";
          waitUntil = "${k} -n default exec probe -- wget -qO- --no-check-certificate https://${authHost}/.well-known/openid-configuration | grep -c '\"issuer\": *\"https://${authHost}\"' >/dev/null";
        }
      ];
    }
    {
      name = "alice connects to the VPN";
      steps = [
        {
          on = "client";
          waitForUnit = "wg-quick-wg0.service";
        }
        {
          on = "client";
          waitUntil = "ping -c1 -W2 10.0.100.1";
          timeout = 300;
        }
      ];
    }
    {
      name = "alice is signed in without a password";
      steps = [
        {
          on = "client";
          desc = "a real OIDC login returns an ID token for alice";
          waitUntil = "[ \"$(oidc-login 10.0.100.1)\" = alice ]";
          timeout = 120;
        }
      ];
    }
    {
      name = "nobody can impersonate anyone";
      steps = [
        {
          on = "client";
          desc = "alice claiming to be bob still gets alice";
          succeed = "[ \"$(oidc-login 10.0.100.1 -H 'X-Remote-User: bob')\" = alice ]";
        }
        {
          on = "client";
          desc = "...nor through Dex's other identity headers (ID, name, email, groups)";
          succeed = lib.concatStringsSep " && " (
            map
              (
                claim:
                "[ \"$(CLAIM=${claim} oidc-login 10.0.100.1 -H 'X-Remote-User-Id: bob' -H 'X-Remote-User-Name: bob' -H 'X-Remote-User-Email: bob@example.com' -H 'X-Remote-Group: admins' -H 'X-Remote-Groups: admins')\" = \"$(CLAIM=${claim} oidc-login 10.0.100.1)\" ]"
              )
              [
                "sub"
                "name"
                "email"
                "groups"
              ]
          );
        }
        {
          desc = "a non-VPN address with a forged header gets no login";
          fail = "oidc-login \"$(${k} -n wireguard-system get svc wireguard-proxy -o jsonpath='{.spec.clusterIP}')\" -H 'X-Remote-User: alice'";
        }
      ];
    }
    {
      name = "a confidential client signs in with its generated secret";
      steps = [
        {
          desc = "its secret is delivered to its namespace";
          waitUntil = "[ \"$(${k} -n vm-secret get secret sso-vm-secret -o jsonpath='{.data.client-secret}' | base64 -d)\" = vm-sso-client-secret-5f1e2d ]";
          timeout = 300;
        }
        {
          on = "client";
          desc = "with the secret: an ID token for alice";
          succeed = "[ \"$(CLIENT=vm-secret SECRET=vm-sso-client-secret-5f1e2d oidc-login 10.0.100.1)\" = alice ]";
        }
        {
          on = "client";
          desc = "with a wrong secret, or none: no token";
          succeed = "! CLIENT=vm-secret SECRET=wrong oidc-login 10.0.100.1 && ! CLIENT=vm-secret oidc-login 10.0.100.1";
        }
      ];
    }
    {
      name = "bob connects to the VPN";
      steps = [
        {
          on = "client";
          desc = "the printer and a LAN host outside bob's group, on the client's LAN interface";
          succeed = "ip addr add ${printer}/32 dev eth1 && ip addr add ${nas}/32 dev eth1";
        }
        {
          on = "visitor";
          waitForUnit = "wg-quick-wg0.service";
        }
        {
          on = "visitor";
          desc = "bob reaches the VPN server (the pod's Caddy: INPUT, not the per-peer chain)";
          waitUntil = "ping -c1 -W2 10.0.100.1";
          timeout = 300;
        }
      ];
    }
    {
      name = "the VPN pod's firewall, peer to peer";
      steps = [
        {
          on = "client";
          desc = "alice (admin) reaches bob's device, and gets its replies";
          waitUntil = "ping -c1 -W2 10.0.100.3";
          timeout = 60;
        }
        {
          on = "client";
          desc = "...over TCP too: a port bob listens on answers";
          waitUntil = "[ \"$(curl -s --max-time 5 http://10.0.100.3:8080/)\" = 'bob here' ]";
          timeout = 60;
        }
        {
          on = "visitor";
          desc = "bob can't start anything to alice";
          fail = "ping -c3 -W2 10.0.100.2";
        }
        {
          on = "visitor";
          desc = "bob gets DNS from the VPN's DNS server, over UDP and TCP";
          waitUntil = "[ \"$(dig +short +time=3 +tries=2 @192.168.1.1 printer.lan)\" = ${printer} ] && [ \"$(dig +short +tcp +time=3 +tries=2 @192.168.1.1 printer.lan)\" = ${printer} ]";
          timeout = 60;
        }
        {
          on = "visitor";
          desc = "...and nothing else from that host";
          fail = "ping -c3 -W2 192.168.1.1";
        }
        {
          on = "visitor";
          desc = "bob reaches his group's network, the printer";
          waitUntil = "ping -c1 -W2 ${printer}";
          timeout = 60;
        }
        {
          on = "visitor";
          desc = "...and no other LAN host";
          fail = "ping -c3 -W2 ${nas}";
        }
      ];
    }
  ];

  onFailure = [
    {
      on = "client";
      cmd = "wg show; getent hosts tmaster; ip route";
    }
    {
      on = "visitor";
      cmd = "wg show; ip route; systemctl status hello --no-pager | tail -5";
    }
    "${k} -n wireguard-system exec deploy/wireguard -c wireguard -- iptables -S FORWARD"
    "${k} -n wireguard-system exec deploy/wireguard -c wireguard -- iptables -L NIXLAB-WG-PEERS -v -n"
    "${k} -n wireguard-system exec deploy/wireguard -c wireguard -- wg show"
    "${k} -n wireguard-system logs deploy/wireguard -c wireguard --tail=80"
    "${k} -n wireguard-system logs deploy/wireguard -c setup-config --tail=20"
    "${k} -n wireguard-system exec deploy/wireguard -c wireguard -- ip -br link"
    "lsmod | grep -i wireguard; dmesg | grep -i wireguard | tail -5"
    "${k} -n kube-system get pods -o wide -l svccontroller.k3s.cattle.io/svcname=wireguard"
    "${k} -n wireguard-system get svc -o wide"
    "ip -br addr; iptables -t nat -S | grep -c 51820"
    "${k} get pods -A -o wide"
    "${k} -n kube-system exec deploy/coredns -- cat /etc/coredns/custom/nixlab-sso.override"
    "${k} -n kube-system logs deploy/coredns --tail=30"
    "${k} -n default exec probe -- nslookup ${authHost}"
    "${k} -n default exec probe -- wget -O- --no-check-certificate https://${authHost}/.well-known/openid-configuration"
    "${k} -n wireguard-system describe pod | tail -30"
    "${k} -n wireguard-system describe certificate sso-tls | tail -20"
    "${k} -n wireguard-system logs deploy/wireguard -c dex --tail=40"
    "${k} -n wireguard-system logs deploy/wireguard -c caddy --tail=40"
  ];
}
