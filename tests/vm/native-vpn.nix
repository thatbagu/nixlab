# NixOS VM test of the VPN without Kubernetes (kubernetes.enable = false,
# vpn.enable = true): wg0 on the master, from the same users and encrypted
# keys as the cluster's VPN, and two devices with test key pairs (their
# public keys are alice's and bob's in
# secrets/k8s/wireguard-system/wireguard-secrets.yaml):
# - alice (admin) may reach anything through the VPN, bob included;
# - bob (family: the LAN only) may not reach alice;
# - a VPN-only app (exposure = "vpn") answers both through the tunnel, at the
#   master's VPN address, and nobody outside it (403 at the LAN address); one
#   with vpnGroups = [ "family" ] answers bob only.
# Machines are numbered by name: alice .1, bob .2, tmaster .3.
{
  pkgs,
  mkTestLab,
  testLib,
  nativeSingle,
  soloMaster,
}:

let
  # A VPN-only app: a static page (busybox httpd, no image to pull).
  vpnApp =
    name: port: extra:
    { nixlab, ... }:
    nixlab.app (
      {
        inherit name port;
        runtime = "native";
        node = "tmaster";
        exposure = "vpn";
        nixos =
          { pkgs, ... }:
          {
            systemd.services.${name} = {
              wantedBy = [ "multi-user.target" ];
              serviceConfig = {
                DynamicUser = true;
                ExecStart = "${pkgs.busybox}/bin/httpd -f -p ${toString port} -h ${pkgs.writeTextDir "index.html" "${name} here"}";
              };
            };
          };
      }
      // extra
    );
  lab = mkTestLab {
    secretsFile = ./secrets.yaml;
    overrides = nativeSingle // {
      vpn.enable = true;
    };
    replace.nodes.tmaster = soloMaster "192.168.1.3";
    extraAppModules = [
      (vpnApp "vault" 8090 { })
      (vpnApp "fam" 8091 { vpnGroups = [ "family" ]; })
    ];
  };
  domain = "yourdomain.example.com";
  # The status code of https://<app>.<domain>/ at `ip` (Caddy's internal CA:
  # not checked here).
  status =
    app: ip:
    "curl -sk -o /dev/null -w '%{http_code}' --max-time 5 --resolve ${app}.${domain}:443:${ip} https://${app}.${domain}/";
  device = {
    environment.systemPackages = [
      pkgs.wireguard-tools
      pkgs.iputils
      pkgs.curl
    ];
    networking.firewall.enable = false;
  };
  # A device's tunnel: its key, its VPN address, the master as its peer.
  up = key: ip: ''
    printf '[Interface]\nPrivateKey = %s\nAddress = ${ip}/24\n\n[Peer]\nPublicKey = %s\nEndpoint = 192.168.1.3:51820\nAllowedIPs = 10.0.100.0/24\nPersistentKeepalive = 5\n' \
      "$(cat ${key})" "$(cat /tmp/server.pub)" > /tmp/wg0.conf
    chmod 600 /tmp/wg0.conf && wg-quick up /tmp/wg0.conf
  '';
in
testLib.mkVmTest {
  name = "nixlab-native-vpn";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";
  node = {
    imports = lab.modulesFor "tmaster";
    virtualisation = {
      memorySize = 1536;
      emptyDiskImages = [ 1024 ];
      fileSystems."/persist" = {
        device = "/dev/vdb";
        fsType = "ext4";
        autoFormat = true;
        neededForBoot = true;
      };
    };
    system.activationScripts = {
      vmTestAgeKey.text = ''
        install -D -m 0400 ${./age-key.txt} /persist/etc/sops-nix/keys.txt
      '';
      setupSecrets.deps = [ "vmTestAgeKey" ];
      setupSecretsForUsers.deps = [ "vmTestAgeKey" ];
    };
  };
  extraNodes = {
    alice = device;
    bob = device;
  };

  subtests = [
    {
      name = "alice and bob connect to the master's VPN";
      steps = [
        {
          waitForUnit = "wg-quick-wg0.service";
          timeout = 300;
        }
        { succeed = "wg show wg0 public-key > /tmp/server.pub"; }
        {
          copy = {
            from = "tmaster";
            path = "/tmp/server.pub";
            to = "alice";
          };
        }
        {
          copy = {
            from = "tmaster";
            path = "/tmp/server.pub";
            to = "bob";
          };
        }
        {
          on = "alice";
          succeed = up ./alice-wg-private.key "10.0.100.2";
        }
        {
          on = "bob";
          succeed = up ./wg-client2-test.key "10.0.100.3";
        }
        {
          on = "alice";
          desc = "alice's tunnel answers";
          waitUntil = "ping -c1 -W2 10.0.100.1";
          timeout = 60;
        }
        {
          on = "bob";
          desc = "bob's tunnel answers";
          waitUntil = "ping -c1 -W2 10.0.100.1";
          timeout = 60;
        }
      ];
    }
    {
      name = "each group reaches only what it may";
      steps = [
        {
          on = "alice";
          desc = "alice (admin) reaches bob, and gets his replies";
          waitUntil = "ping -c1 -W2 10.0.100.3";
          timeout = 60;
        }
        {
          on = "bob";
          desc = "bob (family: the LAN only) can't reach alice";
          fail = "ping -c3 -W2 10.0.100.2";
        }
      ];
    }
    {
      name = "a VPN-only app answers through the tunnel only";
      steps = [
        { waitForUnit = "caddy.service"; }
        { waitForUnit = "vault.service"; }
        {
          on = "alice";
          desc = "alice reaches the VPN-only app at the master's VPN address";
          waitUntil = "[ \"$(${status "vault" "10.0.100.1"})\" = 200 ]";
          timeout = 120;
        }
        {
          on = "bob";
          desc = "so does bob (family: any VPN user), though his group can't reach the master otherwise";
          succeed = "[ \"$(${status "vault" "10.0.100.1"})\" = 200 ]";
        }
        {
          on = "bob";
          desc = "outside the tunnel (the master's LAN address), it's refused";
          succeed = "[ \"$(${status "vault" "192.168.1.3"})\" = 403 ]";
        }
        {
          on = "bob";
          desc = "vpnGroups = [ \"family\" ]: bob gets in";
          succeed = "[ \"$(${status "fam" "10.0.100.1"})\" = 200 ]";
        }
        {
          on = "alice";
          desc = "... and alice (admin) doesn't";
          succeed = "[ \"$(${status "fam" "10.0.100.1"})\" = 403 ]";
        }
      ];
    }
    {
      name = "the peers' rules are a chain of their own, refilled when wg0 restarts";
      steps = [
        {
          desc = "one jump from FORWARD, bob's rules in the chain";
          succeed = "[ \"$(iptables -S FORWARD | grep -c -- '-j NIXLAB-WG-PEERS')\" = 1 ] && iptables -S NIXLAB-WG-PEERS | grep -q 10.0.100.3/32";
        }
        { succeed = "systemctl restart wg-quick-wg0.service"; }
        {
          desc = "still one jump, and the chain's rules once each";
          succeed = "[ \"$(iptables -S FORWARD | grep -c -- '-j NIXLAB-WG-PEERS')\" = 1 ] && [ \"$(iptables -S NIXLAB-WG-PEERS | grep -c -- '-s 10.0.100.2/32 -j ACCEPT')\" = 1 ]";
        }
      ];
    }
  ];

  onFailure = [
    "wg show; iptables -S FORWARD; iptables -S NIXLAB-WG-PEERS; iptables -S nixos-fw | grep wg0; journalctl -u caddy --no-pager | tail -20"
    {
      on = "alice";
      cmd = "wg show";
    }
    {
      on = "bob";
      cmd = "wg show";
    }
  ];
}
