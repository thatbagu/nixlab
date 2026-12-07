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
  mkVmLab,
  testLib,
  vmNode,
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
  lab = mkVmLab {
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
    imports = [
      (vmNode lab "tmaster" {
        memory = 1536;
        persist = 1024;
      })
    ];
  };
  extraNodes = {
    alice = device;
    bob = device;
  };

  testScript = ''
    # A file of the master's, to a device (root-only).
    def copy(path, to):
        content = tmaster.succeed(f"cat {path}").strip()
        to.succeed(f"install -D -m 0400 /dev/stdin {path} <<'NIXLAB_EOF'\n{content}\nNIXLAB_EOF")

    start_all()
    try:
        with subtest("alice and bob connect to the master's VPN"):
            tmaster.wait_for_unit("wg-quick-wg0.service", timeout=300)
            tmaster.succeed("wg show wg0 public-key > /tmp/server.pub")
            copy("/tmp/server.pub", alice)
            copy("/tmp/server.pub", bob)
            alice.succeed(${builtins.toJSON (up ./alice-wg-private.key "10.0.100.2")})
            bob.succeed(${builtins.toJSON (up ./wg-client2-test.key "10.0.100.3")})
            # alice's tunnel answers
            alice.wait_until_succeeds("ping -c1 -W2 10.0.100.1", timeout=60)
            # bob's tunnel answers
            bob.wait_until_succeeds("ping -c1 -W2 10.0.100.1", timeout=60)

        with subtest("each group reaches only what it may"):
            # alice (admin) reaches bob, and gets his replies
            alice.wait_until_succeeds("ping -c1 -W2 10.0.100.3", timeout=60)
            # bob (family: the LAN only) can't reach alice
            bob.fail("ping -c3 -W2 10.0.100.2")

        with subtest("a VPN-only app answers through the tunnel only"):
            tmaster.wait_for_unit("caddy.service", timeout=300)
            tmaster.wait_for_unit("vault.service", timeout=300)
            # alice reaches the VPN-only app at the master's VPN address
            alice.wait_until_succeeds("[ \"$(${status "vault" "10.0.100.1"})\" = 200 ]", timeout=120)
            # so does bob (family: any VPN user), though his group can't reach the master otherwise
            bob.succeed("[ \"$(${status "vault" "10.0.100.1"})\" = 200 ]")
            # outside the tunnel (the master's LAN address), it's refused
            bob.succeed("[ \"$(${status "vault" "192.168.1.3"})\" = 403 ]")
            # vpnGroups = [ "family" ]: bob gets in
            bob.succeed("[ \"$(${status "fam" "10.0.100.1"})\" = 200 ]")
            # ... and alice (admin) doesn't
            alice.succeed("[ \"$(${status "fam" "10.0.100.1"})\" = 403 ]")

        with subtest("the peers' rules are a chain of their own, refilled when wg0 restarts"):
            # one jump from FORWARD, bob's rules in the chain
            tmaster.succeed("[ \"$(iptables -S FORWARD | grep -c -- '-j NIXLAB-WG-PEERS')\" = 1 ] && iptables -S NIXLAB-WG-PEERS | grep -q 10.0.100.3/32")
            tmaster.succeed("systemctl restart wg-quick-wg0.service")
            # still one jump, and the chain's rules once each
            tmaster.succeed("[ \"$(iptables -S FORWARD | grep -c -- '-j NIXLAB-WG-PEERS')\" = 1 ] && [ \"$(iptables -S NIXLAB-WG-PEERS | grep -c -- '-s 10.0.100.2/32 -j ACCEPT')\" = 1 ]")
    except Exception:
        # What went wrong, from the machines that are up (execute() would
        # boot one that isn't).
        for m, cmd in [
            (tmaster, "wg show; iptables -S FORWARD; iptables -S NIXLAB-WG-PEERS; nft list chain inet nixos-fw input-allow | grep wg0; journalctl -u caddy --no-pager | tail -20"),
            (alice, "wg show"),
            (bob, "wg show"),
        ]:
            if m.booted:
                print(f"--- {m.name}: {cmd}")
                print(m.execute(cmd)[1])
        raise
  '';
}
