# The typed settings (modules/vars) the way vars.nix used to be read:
# explicit nulls mean the default, every mistake is listed at once, typos
# are pointed out where they are (not in names), and a VPN user's settings
# are checked.
{
  baseVars,
  expect,
  is,
  k8sVars,
  lib,
  pkgs,
}:

let
  typedVars =
    changes:
    import ../../modules/vars { inherit lib; } { vars = lib.recursiveUpdate baseVars changes; };
  refused = changes: !(builtins.tryEval ((typedVars changes).check true)).success;
  errorsOf = changes: (k8sVars changes).errors;
  typos = changes: lib.filter (lib.hasInfix "did you mean") (typedVars changes).warnings;
  # (vars.yaml: a list with every item commented out is null.)
  yamlVars = (import ../../lib/build/vars-file.nix { inherit pkgs; }).read (
    pkgs.writeText "vars.yaml" ''
      tailscale:
        enable: true
        routers:
          # - tmaster
      edge:
        domains:
          # - example.net
      backups:
        s3Endpoint:
    ''
  );
in
{
  settings-followup = expect "settings-followup" [
    # Typos: inside an entry, not its name.
    (is (
      typos {
        wireguardUsers = {
          pi = baseVars.wireguardUsers.alice // {
            ip = "10.0.100.10";
          };
          tv = baseVars.wireguardUsers.alice // {
            ip = "10.0.100.11";
          };
        };
        nas.shares.users.users = [ ];
      } == [ ]
    ) "VPN users and shares named like a setting (pi, tv, users) aren't taken for typos")
    (is (
      typos {
        cloudflare.ddns.records = [
          {
            name = "home.example.org";
            zonee = "example.org";
          }
        ];
      } == [
        "vars.nix: \"cloudflare.ddns.records[0].zonee\" isn't a nixlab setting: did you mean \"cloudflare.ddns.records[0].zone\"? (It's ignored as it is.)"
      ]
    ) "a typo in a list's entry gets a suggestion")
    (is (
      let
        t = typedVars {
          wireguardUsers.bob = {
            enable = true;
            enabled = null;
          };
        };
      in
      refused { wireguardUsers.bob.enable = true; }
      && lib.any (lib.hasPrefix "wireguardUsers.bob.enable isn't a setting: did you mean wireguardUsers.bob.enabled?") t.vars._nixlab.derived.errors
    ) "a VPN user's misspelled setting (enable) is a mistake, saying it's enabled")

    # Explicit nulls: the default, in vars.nix and vars.yaml.
    (is (
      let
        t = typedVars {
          tailscale = {
            enable = true;
            routers = null;
          };
          edge.domains = null;
          backups.s3Endpoint = null;
          monitoring.alerts.email.username = null;
          k3s.deadNodeTolerationSeconds = null;
          cloudflare.ddns.records = null;
          sso.clients = null;
        };
        d = t.vars._nixlab.derived;
      in
      t.check true
      && d.errors == [ ]
      && t.vars.tailscale.routers == [ "tmaster" ]
      && d.edge.domains == [ baseVars.domain ]
      && d.backups.s3Endpoint == ""
      && d.k3s.deadNodeTolerationSeconds == 60
    ) "an explicit null in vars.nix is the default")
    (is (
      let
        t = import ../../modules/vars { inherit lib; } {
          vars = lib.recursiveUpdate baseVars yamlVars;
        };
      in
      t.check true
      && t.vars._nixlab.derived.errors == [ ]
      && t.vars.tailscale.routers == [ "tmaster" ]
      && t.vars.edge.domains == [ ]
      && t.vars.backups.s3Endpoint == ""
    ) "vars.yaml's empty settings (a list with its items commented out) are the default")
    (is (
      (typedVars {
        apps.jellyfin = {
          enable = true;
          kubernetes.securityContext = null;
          host = null;
        };
      }).vars.apps.jellyfin.kubernetes == {
        securityContext = null;
      }
    ) "a null in apps.<name>.kubernetes is kept (a Helm value set to null)")
    (is (
      (typedVars { k3s.deadNodeTolerationSeconds = "300"; }).vars.k3s.deadNodeTolerationSeconds == 300
      && refused { k3s.deadNodeTolerationSeconds = "5m"; }
    ) "k3s.deadNodeTolerationSeconds takes a number in quotes, as it used to")

    # Every mistake at once.
    (is
      (
        let
          t = typedVars {
            timezone = "Moscow";
            profile = "duo";
            wireguardUsers.alice.ssoUser = "Alice Smith";
            nas = {
              enable = true;
              node = "nope";
              pool = {
                layout = "single";
                disks = [ "/dev/sdb" ];
              };
            };
          };
        in
        t.vars._nixlab.derived.errors == [
          "profile = \"duo\": expected one of \"cluster\", \"single\""
          "timezone = \"Moscow\": expected time zone (Region/City like \"Europe/Berlin\", or UTC: timedatectl list-timezones lists them)"
          "wireguardUsers.alice.ssoUser = \"Alice Smith\": expected login name (lowercase letters, digits, '.', '_' and '-', starting with a letter or digit)"
          "nas.node must be the node with the NAS disks (one of your nodes)"
        ]
        && !(builtins.tryEval (t.check true)).success
        # The tools (doctor, status, install) still read the rest.
        && t.vars.clusterSshKey == baseVars.clusterSshKey
        && t.vars.nodes.tmaster.hostname == "tmaster"
      )
      "three wrong values and a check across settings are all reported in one evaluation; the rest still evaluates"
    )
    (is
      (
        let
          t = typedVars {
            nodes.tworker.disk = "sda";
            vpn.subnet = "10.8.0.0/16";
            wireguardUsers.alice.ip = "10.8.0.2";
          };
        in
        t.vars._nixlab.derived.errors == [
          "nodes.tworker.disk = \"sda\": expected device path (like /dev/sda or /dev/nvme0n1: lsblk lists them)"
          "vpn.subnet = \"10.8.0.0/16\": expected /24 subnet (like \"10.0.100.0/24\")"
        ]
        && !(t.vars.nodes.tworker ? disk)
        && t.vars.nodes.tworker.hostname == "tworker"
      )
      "a refused value is left out: no check reports what it saw instead (the default subnet), and a setting without a default is left out of vars"
    )

    # VPN users.
    (is (
      errorsOf {
        wireguardUsers.bob = {
          group = null;
          enabled = false;
        };
      } == [ ]
      &&
        errorsOf { wireguardUsers.bob.group = null; } == [
          "wireguardUsers.bob.group: give the user a VPN group to connect: admin, family, friends, guests (vpn.groups adds more)"
        ]
    ) "a disabled VPN user needs no group; an enabled one is told to give one")
    (is (
      errorsOf { wireguardUsers.bob.ip = "10.0.100.1"; } == [
        "wireguardUsers.bob.ip (10.0.100.1): use .2 to .254 of vpn.subnet 10.0.100.0/24 (.1 is the VPN server)"
      ]
      && errorsOf { wireguardUsers.bob.ip = "10.0.100.255"; } != [ ]
      && errorsOf { wireguardUsers.bob.ip = "10.0.100.0"; } != [ ]
      && errorsOf { wireguardUsers.bob.ip = "10.0.100.254"; } == [ ]
    ) "a VPN address is .2 to .254 of the subnet")
    (is (
      errorsOf { wireguardUsers.bob.ip = "10.0.100.2"; } == [
        "wireguardUsers: alice, bob have the same ip (10.0.100.2): give each user an address of their own (single sign-on tells users apart by it)"
      ]
      &&
        errorsOf {
          wireguardUsers.bob = {
            ip = "10.0.100.2";
            enabled = false;
          };
        } == [ ]
    ) "two enabled VPN users on one address are refused (single sign-on would take one for the other)")

    # Other settings.
    (is (
      refused { monitoring.alerts.telegram.chatId = "123"; }
      &&
        lib.elem
          "monitoring.alerts.telegram: give it the chat's ID (chatId): message your bot, then open https://api.telegram.org/bot<token>/getUpdates"
          (errorsOf {
            monitoring = {
              enable = true;
              alerts.telegram.enable = true;
            };
          })
    ) "Telegram's chat ID is a number, and needed")
    (is (
      let
        t = typedVars {
          assertions = [
            {
              assertion = false;
              message = "mine";
            }
          ];
        };
      in
      lib.any (lib.hasInfix "\"assertions\" isn't a nixlab setting") t.warnings
      && t.vars._nixlab.derived.errors == [ ]
    ) "assertions in vars.nix is pointed out, not taken as nixlab's checks")
    (is (lib.elem
      "nginxIp: give the gateway its address (from metallbPool): the tunnel forwards to it. Or turn the tunnel off (tunnel.enable = false)"
      (errorsOf {
        nginxIp = null;
        ingress.enable = false;
        tunnel = {
          enable = true;
          server = "203.0.113.7:2333";
        };
      })
    ) "the tunnel without the gateway: turn the tunnel off, not the gateway (it's off already)")
    (is (
      refused { nginxIp = "gateway"; }
      && refused { piholeIp = "192.168.1.300"; }
      && refused { wireguardIp = ""; }
      && refused { upstreamDns = ""; }
    ) "the services' addresses are IPv4 addresses, and upstreamDns isn't empty")
    (is (
      refused { nodes.tworker.wakeOnLan.mac = "aa:bb:cc:dd:ee:ff"; }
      &&
        lib.elem
          "nodes.tworker.wakeOnLan.interface is missing. The network card's interface on the node (ip link lists them), set up to wake on a packet."
          (typedVars { nodes.tworker.wakeOnLan.mac = "aa:bb:cc:dd:ee:ff"; }).vars._nixlab.derived.errors
    ) "Wake-on-LAN needs the interface")
    (is (
      let
        sub = o: o.type.getSubOptions [ ];
        o = sub (typedVars { }).options.backups;
      in
      lib.all (lib.hasInfix "nodes' time zone") [
        o.schedule.description
        o.dumpSchedule.description
        (sub o.offsite).schedule.description
      ]
      && lib.hasInfix "UTC" (sub o.apps).schedule.description
    ) "the backup schedules say their time zone: the nodes', per-app backups' UTC")
  ];
}
