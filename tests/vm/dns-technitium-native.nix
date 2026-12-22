# NixOS VM test of Technitium DNS Server as the lab's DNS without
# Kubernetes (dns.provider = "technitium", kubernetes.enable = false): one
# machine with a native app behind the gateway, and a device on the LAN.
# Checks that Technitium (services.technitium-dns-server), from the LAN at
# the node's address:
# - resolves the app's name to the gateway (its own Primary zone, from the
#   render)
# - blocks a domain on Steven Black's list (nixpkgs' copy: no download)
# - forwards every other name to upstreamDns (a stand-in upstream in the
#   VM: it has no internet)
# and that Pi-hole, Blocky and AdGuard don't run.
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
  # The stand-in upstream (the VM has no internet): every name at one
  # documentation address.
  upstream = {
    address = "127.0.0.2";
    port = 5399;
    answer = "192.0.2.1";
  };
  lab = mkVmLab {
    overrides = nativeSingle // {
      pihole.enable = true;
      dns.provider = "technitium";
      upstreamDns = "${upstream.address}#${toString upstream.port}";
    };
    # (Machines are numbered by name: tmaster .1, visitor .2.)
    replace.nodes.tmaster = soloMaster "192.168.1.1";
    extraAppModules = [ (whoamiNative { }) ];
  };
  inherit (lab.vars._nixlab) derived;
  # The DNS server's address and the gateway's (the node's, both).
  server = derived.core.pihole.address;
  gateway = derived.core.gateway.address;
  host = "whoami.${derived.domain}";
  dig = name: "dig +short +time=2 +tries=1 @${server} ${name} A";
  # The first domain Steven Black's list blocks (nixpkgs' copy, the one the
  # node has).
  listed = "$(awk '$1 == \"0.0.0.0\" && $2 != \"0.0.0.0\" { print $2; exit }' ${pkgs.stevenblack-blocklist}/hosts)";
in
mkVmTest {
  name = "nixlab-dns-technitium-native";
  inherit lab;
  node = {
    imports = [ (vmNode lab "tmaster" { cores = 2; }) ];
    virtualisation.oci-containers.containers.whoami.imageFile = images.vm-native-app.whoami;
    # dig for the test itself; curl, jq and iproute2 (ss) for onFailure's
    # own diagnostics below (what Technitium actually bound and its own
    # settings, from its admin API, read the same way
    # nixlab-technitium-apply does).
    environment.systemPackages = [
      pkgs.dig
      pkgs.curl
      pkgs.jq
      pkgs.iproute2
    ];
    # The upstream (the VM has no internet): answers every name with a
    # documentation address.
    networking.interfaces.lo.ipv4.addresses = [
      {
        address = "127.0.0.1";
        prefixLength = 8;
      }
      {
        inherit (upstream) address;
        prefixLength = 8;
      }
    ];
    services.coredns = {
      enable = true;
      config = ''
        .:${toString upstream.port} {
          bind ${upstream.address}
          template ANY A {
            answer "{{ .Name }} 60 IN A ${upstream.answer}"
          }
          template ANY AAAA {
            rcode NOERROR
          }
        }
      '';
    };
  };

  # A device on the LAN (machines are numbered by name: tmaster .1,
  # visitor .2).
  extraNodes.visitor = {
    environment.systemPackages = [ pkgs.dig ];
  };

  subtests = [
    {
      name = "Technitium runs, Pi-hole, Blocky and AdGuard don't";
      steps = [
        {
          waitForUnit = "technitium-dns-server.service";
          timeout = 300;
        }
        {
          desc = "no Pi-hole, no Blocky, no AdGuard";
          fail = "systemctl is-active pihole-ftl || systemctl is-active blocky || systemctl is-active adguardhome";
        }
      ];
    }
    {
      name = "from the LAN, at the node's address";
      steps = [
        {
          on = "visitor";
          waitForUnit = "multi-user.target";
          timeout = 300;
        }
        {
          on = "visitor";
          desc = "the app's name, at the gateway";
          waitUntil = "[ \"$(${dig host})\" = ${gateway} ]";
          timeout = 180;
        }
        {
          on = "visitor";
          desc = "a domain on Steven Black's list is blocked";
          waitUntil = "[ \"$(${dig listed})\" = 0.0.0.0 ]";
          timeout = 300;
        }
        {
          on = "visitor";
          desc = "any other name, from the upstream";
          waitUntil = "[ \"$(${dig "upstream-only.example.org"})\" = ${upstream.answer} ]";
          timeout = 120;
        }
      ];
    }
  ];

  onFailure = [
    ''
      systemctl status technitium-dns-server technitium-apply --no-pager | tail -40
      systemctl list-dependencies technitium-dns-server --no-pager
      journalctl -u technitium-dns-server -u technitium-apply --no-pager | tail -100
      ${dig host}
      ss -lunpt | grep ':53 ' || echo "nothing listening on :53/udp"
      ss -ltnp | grep ':53 ' || echo "nothing listening on :53/tcp"
      pass="$(cat /run/credentials/technitium-dns-server.service/admin-password 2>/dev/null)" || exit 0
      token="$(curl -fsS --data-urlencode "user=admin" --data-urlencode "pass=$pass" --data-urlencode includeInfo=false http://127.0.0.1:5380/api/user/login | jq -r .token)"
      curl -fsS -H "Authorization: Bearer $token" --data-urlencode "token=$token" http://127.0.0.1:5380/api/settings/get | jq '.response | {dnsServerLocalEndPoints, webServiceLocalAddresses, forwarders, dnssecValidation, blockListUrls, enableBlocking}'
      curl -fsS -H "Authorization: Bearer $token" --data-urlencode "token=$token" --data-urlencode type=LastHour http://127.0.0.1:5380/api/dashboard/stats/get | jq '.response.stats | {blockListZones, blockedZones, totalBlocked}'
    ''
  ];
}
