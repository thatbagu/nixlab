# NixOS VM test of switching the lab's DNS server (vars.nix dns.provider)
# without Kubernetes: Pi-hole, then AdGuard Home, then Blocky, then
# Technitium DNS Server, then Pi-hole again, on one machine with a native
# app behind the gateway and a device on the LAN. Each switch is what
# deploying the edited vars.nix does: the node switches to its new system.
# Checks that, each time, by itself:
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
  # Blocky, to Technitium, and back to Pi-hole.
  providers = [
    "pihole"
    "adguard"
    "blocky"
    "technitium"
  ];
  from = lib.head providers;
  # Each provider's own next hop (pihole -> adguard, adguard -> blocky,
  # blocky -> technitium): the provider a system must carry, as
  # /etc/nixlab-test-<next>, to switch to it (the chain's last switch,
  # technitium back to pihole, reuses the first system's own saved closure
  # instead, below: technitium has no entry here, and nothing carries a
  # nixlab-test-pihole one).
  nextOf = lib.listToAttrs (
    lib.zipListsWith (p: q: lib.nameValuePair p q) (lib.init providers) (lib.tail providers)
  );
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
    technitium = "technitium-dns-server.service";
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
  # mount) must stay until its service has stopped: modules/core/dns/
  # providers/pihole/native.nix's and providers/adguard/native.nix's
  # RequiresMountsFor order that (stop before the unmount), so every
  # switch here exits clean.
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
        # sets the base's args once, and makes an /etc/nixlab-test-<next>
        # for the provider this system switches to next (nextOf).
        (
          { config, extendModules, ... }:
          let
            # Every provider with a next hop's own toplevel (nextOf),
            # built back to front (blocky's, with none, first; adguard's,
            # embedding blocky's own already-built one, next): each one's
            # own extendModules call is always on this module's own base
            # list (captured once, above, never on another provider's own
            # extension of it - two mkForce definitions of the same
            # _module.args, one from each, would conflict, "defined
            # multiple times... expected to be unique", CI round 2's bug).
            # A provider further down the chain is a plain value here
            # (acc.${...}), not a further extendModules call from inside
            # its own config: that's what would have nested one extension
            # on top of another in the first place.
            toplevelOf = lib.foldl' (
              acc: q:
              acc
              // {
                ${q} =
                  (extendModules {
                    modules = [
                      {
                        nixlabTest.dns = q;
                        _module.args = lib.mapAttrs (_: lib.mkForce) (labs.${q}.specialArgsFor "tmaster");
                      }
                    ]
                    ++ lib.optional (nextOf ? ${q}) {
                      environment.etc."nixlab-test-${nextOf.${q}}".source = acc.${nextOf.${q}};
                    };
                  }).config.system.build.toplevel;
              }
            ) { } (lib.reverseList (lib.tail providers));
          in
          {
            options.nixlabTest.dns = lib.mkOption {
              type = lib.types.str;
              default = from;
            };
            config = {
              _module.args = lib.mapAttrs (_: lib.mkDefault) (labs.${from}.specialArgsFor "tmaster");
              # mkIf on the value, not a whole-attrset // on a condition
              # read from `config` (CI round 4): this module is part of
              # every provider's own module list too (extendModules keeps
              # the base list, above), so without this, building any one
              # of them would re-assert this same unconditional entry,
              # recursing through toplevelOf all over again from inside
              # its own build.
              environment.etc."nixlab-test-${nextOf.${from}}" = lib.mkIf (config.nixlabTest.dns == from) {
                source = toplevelOf.${nextOf.${from}};
              };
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
  ]
  # Every switch down the chain (pihole -> adguard -> blocky ->
  # technitium): each hop's own name, built from its own position and the
  # one before it (lib.tail providers, so this extends to however many
  # providers the chain has without naming them here).
  ++ lib.imap0 (i: p: {
    name = "${lib.elemAt providers i} to ${p}";
    steps = switchTo p "/etc/nixlab-test-${p}" ++ answers p true;
  }) (lib.tail providers)
  ++ [
    {
      name = "and back to ${from}";
      steps = switchTo from "$(cat /tmp/${from}-system)" ++ answers from false;
    }
  ];

  onFailure = [
    ''
      systemctl status ${lib.concatStringsSep " " (lib.attrValues units)} --no-pager | tail -40
      systemctl list-dependencies adguardhome --no-pager
      journalctl -u ${
        lib.concatMapStringsSep " -u " (u: u) (lib.attrValues units)
      } -u nixlab-pihole-blocklist --no-pager | tail -40
      cat /var/lib/private/AdGuardHome/AdGuardHome.yaml 2>/dev/null
      ${dig host}
      # Whichever unit actually failed (a `switch-to-configuration test`
      # failure can be any unit systemd tried to start, not only this
      # test's own DNS providers) and its own tail, the two things a
      # generic "systemctl status" of the known units above can still miss
      # (a unit this test doesn't otherwise name, or one whose own status
      # output got cut by tail -40 above).
      echo "--- systemctl --failed ---"
      systemctl --failed --no-pager
      for u in $(systemctl --failed --legend=no --plain --no-pager | awk '{print $1}'); do
        echo "--- journalctl -u $u -n 80 ---"
        journalctl -u "$u" -n 80 --no-pager
      done
      # Technitium specifically (its own settings, and what it makes of
      # resolving the exact domain this test itself waits on, through its
      # own API - the same two things dns-technitium-native's own
      # onFailure already reads, read the same way nixlab-technitium-apply
      # does): a generic journalctl/systemctl dump above can't show
      # either, and round 6 found "blocky to technitium" hanging on
      # forwarded names specifically, past authoritative ones that work.
      if systemctl is-active -q technitium-dns-server; then
        echo "--- technitium-dns-server: forwarded name, now ---"
        dig +short +time=2 +tries=1 @${server} upstream-only.example.org A
        pass="$(cat /run/credentials/technitium-dns-server.service/admin-password 2>/dev/null)" || exit 0
        token="$(curl -fsS --data-urlencode "user=admin" --data-urlencode "pass=$pass" --data-urlencode includeInfo=false http://127.0.0.1:5380/api/user/login | jq -r .token)"
        curl -fsS -H "Authorization: Bearer $token" --data-urlencode "token=$token" http://127.0.0.1:5380/api/settings/get | jq '.response | {forwarders, forwarderProtocol, dnssecValidation, recursion, dnsServerLocalEndPoints}'
        curl -fsS -H "Authorization: Bearer $token" --data-urlencode "token=$token" --data-urlencode "server=this-server" --data-urlencode "domain=upstream-only.example.org" --data-urlencode "type=A" "http://127.0.0.1:5380/api/dnsClient/resolve" | jq .
      fi
    ''
  ];
}
