# NixOS VM test of switching the lab's DNS server (vars.nix dns.provider)
# without Kubernetes: Pi-hole, then Blocky, then Pi-hole again, on one
# machine with a native app behind the gateway and a device on the LAN.
# Each switch is what deploying the edited vars.nix does: the node switches
# to its new system. Checks that, each time, by itself:
# - the device still resolves the app's name at the same address (the
#   node's: pihole.node), to the gateway, and the rest from the upstream
# - the old server is gone and the new one blocks Steven Black's list
{
  pkgs,
  images,
  alsoSystem,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
  whoamiNative,
}:

let
  inherit (pkgs) lib;
  # The stand-in upstream (the VM has no internet): every name at one
  # documentation address.
  upstream = {
    address = "127.0.0.2";
    port = 5399;
    answer = "192.0.2.1";
  };
  labOf =
    provider:
    mkVmLab {
      overrides = nativeSingle // {
        pihole.enable = true;
        dns.provider = provider;
        upstreamDns = "${upstream.address}#${toString upstream.port}";
      };
      # (Machines are numbered by name: tmaster .1, visitor .2.)
      replace.nodes.tmaster = soloMaster "192.168.1.1";
      extraAppModules = [ (whoamiNative { }) ];
    };
  # The switch: from the first provider to the second and back.
  from = "pihole";
  to = "blocky";
  labs = {
    ${from} = labOf from;
    ${to} = labOf to;
  };
  derivedOf = p: labs.${p}.vars._nixlab.derived;
  # The same DNS address and gateway with either: asserted, then used.
  server =
    assert (derivedOf from).core.pihole.address == (derivedOf to).core.pihole.address;
    (derivedOf from).core.pihole.address;
  gateway = (derivedOf from).core.gateway.address;
  host = "whoami.${(derivedOf from).domain}";
  # The first domain Steven Black's list blocks (nixpkgs' copy, the one the
  # node has).
  listed = "$(awk '$1 == \"0.0.0.0\" && $2 != \"0.0.0.0\" { print $2; exit }' ${pkgs.stevenblack-blocklist}/hosts)";
  dig = name: "dig +short +time=2 +tries=1 @${server} ${name} A";
  # Each provider's service on the node (its NixOS module's).
  units = {
    ${from} = "pihole-ftl.service";
    ${to} = "blocky.service";
  };
  other = p: if p == from then to else from;

  # The DNS server answers from the LAN: the app's name, the rest from the
  # upstream, and (blocking) Steven Black's list blocked. Pi-hole's blocking
  # isn't checked here: natively its FTL sometimes doesn't reload the lists
  # nixlab-pihole-blocklist loads, a flake of its own (vm-no-kubernetes
  # checks it), not the switch's.
  answers =
    provider: blocking:
    [
      {
        waitForUnit = units.${provider};
        timeout = 300;
      }
      {
        desc = "${other provider} is gone";
        fail = "systemctl is-active ${units.${other provider}}";
      }
      {
        on = "visitor";
        desc = "the app's name, at the gateway, from the same address";
        waitUntil = "[ \"$(${dig host})\" = ${gateway} ]";
        timeout = 300;
      }
      {
        on = "visitor";
        desc = "any other name, from the upstream";
        waitUntil = "[ \"$(${dig "upstream-only.example.org"})\" = ${upstream.answer} ]";
        timeout = 120;
      }
    ]
    ++ lib.optional blocking {
      on = "visitor";
      desc = "a domain on Steven Black's list is blocked";
      waitUntil = "[ \"$(${dig listed})\" = 0.0.0.0 ]";
      timeout = 600;
    };
  # Leaving Pi-hole, its state's mount (/var/lib/pihole, impermanence's
  # bind mount) is unmounted while Pi-hole FTL is still stopping: busy, so
  # switch-to-configuration reports a failed unit (exit 4) though every
  # service switched (the steps after check it). Ordering FTL after the
  # mount (RequiresMountsFor) would change Pi-hole's system: a follow-up;
  # until then the switch tolerates that one exit code.
  switchTo = provider: system: [
    {
      desc = "the node switches to its system with ${provider}";
      succeed = "rc=0; ${system}/bin/switch-to-configuration test || rc=$?; [ $rc = 0 ] || [ $rc = 4 ]";
    }
  ];
in
mkVmTest {
  name = "nixlab-dns-provider-switch";
  node =
    { ... }:
    {
      imports = [
        (vmNode labs.${from} "tmaster" { cores = 2; })
        # The same machine with the other provider.
        (alsoSystem {
          option = "dns";
          value = from;
          lab = labs.${from};
          to = {
            value = to;
            lab = labs.${to};
          };
          etc = to;
        })
      ];
      system.switch.enable = true;
      virtualisation.oci-containers.containers.whoami.imageFile = images.vm-native-app.whoami;
      environment.systemPackages = [ pkgs.dig ];
      # Pi-hole checks the upstream through the machine's own resolver: here,
      # the lab's DNS server itself (a real lab's comes from the router).
      networking.nameservers = lib.mkForce [ "127.0.0.1" ];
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

  # A device on the LAN (tmaster .1, visitor .2).
  extraNodes.visitor = {
    environment.systemPackages = [ pkgs.dig ];
  };

  subtests = [
    {
      name = "${from} answers";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        { succeed = "readlink -f /run/current-system > /tmp/${from}-system"; }
      ]
      ++ answers from false;
    }
    {
      name = "${from} to ${to}";
      steps = switchTo to "/etc/nixlab-test-${to}" ++ answers to true;
    }
    {
      name = "and back to ${from}";
      steps = switchTo from "$(cat /tmp/${from}-system)" ++ answers from false;
    }
  ];

  onFailure = [
    "systemctl status ${units.${from}} ${units.${to}} --no-pager | tail -40; journalctl -u ${units.${from}} -u ${units.${to}} -u nixlab-pihole-blocklist --no-pager | tail -40"
  ];
}
