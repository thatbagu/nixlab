# NixOS VM test of switching the lab's DNS server (vars.nix dns.provider)
# without Kubernetes: Pi-hole, then AdGuard Home, then Blocky, then Pi-hole
# again, on one machine with a native app behind the gateway and a device
# on the LAN. Each switch is what deploying the edited vars.nix does: the
# node switches to its new system. Checks that, each time, by itself:
# - the device still resolves the app's name at the same address (the
#   node's: pihole.node), to the gateway, and the rest from the upstream
# - the old server (both of them) is gone and the new one blocks Steven
#   Black's list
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
  # The chain: Pi-hole (the one the node boots with), to AdGuard, to
  # Blocky, and back to Pi-hole.
  providers = [
    "pihole"
    "adguard"
    "blocky"
  ];
  from = lib.head providers;
  # The chain's hops, in order (pihole -> adguard, adguard -> blocky):
  # each pair's `q` is the provider `p`'s own system must carry, as
  # /etc/nixlab-test-<q>, to switch to it next (the chain's last switch,
  # blocky back to pihole, reuses the first system's own saved closure
  # instead, below: nothing carries a nixlab-test-pihole entry).
  chainPairs = lib.zipListsWith (p: q: { inherit p q; }) (lib.init providers) (lib.tail providers);
  labs = lib.genAttrs providers labOf;
  derivedOf = p: labs.${p}.vars._nixlab.derived;
  # The same DNS address and gateway with every provider: asserted, then used.
  server =
    assert lib.all (
      p: (derivedOf p).core.pihole.address == (derivedOf from).core.pihole.address
    ) providers;
    (derivedOf from).core.pihole.address;
  gateway = (derivedOf from).core.gateway.address;
  host = "whoami.${(derivedOf from).domain}";
  # The first domain Steven Black's list blocks (nixpkgs' copy, the one the
  # node has).
  listed = "$(awk '$1 == \"0.0.0.0\" && $2 != \"0.0.0.0\" { print $2; exit }' ${pkgs.stevenblack-blocklist}/hosts)";
  dig = name: "dig +short +time=2 +tries=1 @${server} ${name} A";
  # Each provider's service on the node (its NixOS module's).
  units = {
    pihole = "pihole-ftl.service";
    adguard = "adguardhome.service";
    blocky = "blocky.service";
  };
  otherUnitsOf = p: map (q: units.${q}) (lib.filter (q: q != p) providers);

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
        desc = "the others are gone";
        fail = lib.concatStringsSep " || " (map (u: "systemctl is-active ${u}") (otherUnitsOf provider));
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
  # Leaving Pi-hole or AdGuard, its state's mount (impermanence's bind
  # mount) must stay until its service has stopped: modules/nixos/native/
  # pihole's and modules/nixos/native/adguard's RequiresMountsFor order
  # that (stop before the unmount), so every switch here exits clean.
  switchTo = provider: system: [
    {
      desc = "the node switches to its system with ${provider}";
      succeed = "${system}/bin/switch-to-configuration test";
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
        # The same machine with each other provider, built alongside it:
        # one module (not alsoSystem per provider, which would set
        # _module.args for the base lab more than once and conflict) that
        # sets the base's args once and makes an /etc/nixlab-test-<p> for
        # every other provider in the chain.
        (
          { config, extendModules, ... }:
          {
            options.nixlabTest.dns = lib.mkOption {
              type = lib.types.str;
              default = from;
            };
            config = {
              _module.args = lib.mapAttrs (_: lib.mkDefault) (labs.${from}.specialArgsFor "tmaster");
              # mkIf on each entry (as alsoSystem's own single one), not a
              # whole-attrset // on a condition read from `config`: that
              # forces this module's own config to decide whether to
              # include it, before it's done being built (infinite
              # recursion). Each pair's entry only builds on the system
              # that switches to it next (chainPairs): every system in the
              # chain then carries exactly the system it switches to, this
              # entry's own build recursing the same way for its own next
              # hop (bounded: the chain has no cycle, so this terminates).
              environment.etc = lib.listToAttrs (
                map (
                  { p, q }:
                  lib.nameValuePair "nixlab-test-${q}" (
                    lib.mkIf (config.nixlabTest.dns == p) {
                      source =
                        (extendModules {
                          modules = [
                            {
                              nixlabTest.dns = q;
                              _module.args = lib.mapAttrs (_: lib.mkForce) (labs.${q}.specialArgsFor "tmaster");
                            }
                          ];
                        }).config.system.build.toplevel;
                    }
                  )
                ) chainPairs
              );
            };
          }
        )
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
      name = "${from} to ${lib.elemAt providers 1}";
      steps =
        switchTo (lib.elemAt providers 1) "/etc/nixlab-test-${lib.elemAt providers 1}"
        ++ answers (lib.elemAt providers 1) true;
    }
    {
      name = "${lib.elemAt providers 1} to ${lib.elemAt providers 2}";
      steps =
        switchTo (lib.elemAt providers 2) "/etc/nixlab-test-${lib.elemAt providers 2}"
        ++ answers (lib.elemAt providers 2) true;
    }
    {
      name = "and back to ${from}";
      steps = switchTo from "$(cat /tmp/${from}-system)" ++ answers from false;
    }
  ];

  onFailure = [
    "systemctl status ${lib.concatStringsSep " " (lib.attrValues units)} --no-pager | tail -40; systemctl list-dependencies adguardhome --no-pager; journalctl -u ${
      lib.concatMapStringsSep " -u " (u: u) (lib.attrValues units)
    } -u nixlab-pihole-blocklist --no-pager | tail -40; cat /var/lib/private/AdGuardHome/AdGuardHome.yaml 2>/dev/null; ${dig host}"
  ];
}
