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
  mkTestLab,
  mkTools,
  typeVars,
}:

let
  typedVars = changes: typeVars { vars = lib.recursiveUpdate baseVars changes; };
  refused = changes: !(builtins.tryEval ((typedVars changes).check true)).success;
  errorsOf = changes: (k8sVars changes).errors;
  typos = changes: lib.filter (lib.hasInfix "did you mean") (typedVars changes).warnings;

  # autoUpgrade's nightly timing reaching the nodes: a k3s lab (the gate)
  # and a native one (nixpkgs' script), with a window across midnight.
  nightly = {
    time = "23:50";
    spacingMinutes = 20;
    rebootWindow = {
      lower = "23:00";
      upper = "02:00";
    };
  };
  k3sNightly = mkTestLab { overrides.autoUpgrade = nightly; };
  nativeNightly = mkTestLab {
    overrides = {
      kubernetes.enable = false;
      nodes.tmaster.address = "192.168.1.10";
      nodes.tworker.address = "192.168.1.11";
      autoUpgrade = nightly;
    };
  };
  cfgOf = lab: name: lab.nixosConfigurations.${name}.config;
  onCalendar = cfg: cfg.systemd.timers.nixos-upgrade.timerConfig.OnCalendar;

  errorsOfTyped = changes: (typedVars changes).vars._nixlab.derived.errors;
  # The nightly upgrade starting outside the reboot window (derived.nix).
  windowWarnings =
    changes:
    lib.filter (lib.hasInfix "starts outside rebootWindow")
      (typedVars { autoUpgrade = changes; }).warnings;
  # Every section, with a setting it doesn't have: refused (none of them
  # passes settings it doesn't declare on).
  sections = [
    "auth"
    "autoUpgrade"
    "backups"
    "backups.apps"
    "backups.apps.retain"
    "backups.etcd"
    "backups.immutable"
    "backups.maintenance"
    "backups.offsite"
    "binaryCache"
    "certManager"
    "cloudflare"
    "cloudflare.ddns"
    "diskEncryption"
    "dns"
    "edge"
    "gateway"
    "gitops"
    "ingress"
    "k3s"
    "kubernetes"
    "lan"
    "metallb"
    "monitoring"
    "monitoring.alerts"
    "monitoring.alerts.email"
    "monitoring.alerts.telegram"
    "nas"
    "nas.pool"
    "nas.snapshots"
    "network"
    "networkPolicies"
    "nodes.tmaster"
    "sso"
    "statusPage"
    "storage"
    "storage.longhorn"
    "tailscale"
    "tunnel"
    "ups"
    "vpn"
  ];
  withStray = path: lib.setAttrByPath (lib.splitString "." path ++ [ "notASetting" ]) true;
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
      let
        changes = {
          cloudflare.ddns.records = [
            {
              name = "home.example.org";
              zonee = "example.org";
            }
          ];
        };
      in
      refused changes
      &&
        (typedVars changes).vars._nixlab.derived.errors == [
          "cloudflare.ddns.records[0].zonee isn't a setting: did you mean cloudflare.ddns.records[0].zone? (cloudflare.ddns.records[0] has ip, name, proxied, zone)"
        ]
    ) "a typo in a list's entry is a mistake, with a suggestion")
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

    # Explicit nulls: the default.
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
          "nas.node must be the node with the NAS disks: one of \"tmaster\", \"tworker\""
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
      "gateway.address: give the gateway its address (from metallbPool): the tunnel forwards to it. Or turn the tunnel off (tunnel.enable = false)"
      (errorsOf {
        gateway.address = null;
        ingress.enable = false;
        tunnel = {
          enable = true;
          server = "203.0.113.7:2333";
        };
      })
    ) "the tunnel without the gateway: turn the tunnel off, not the gateway (it's off already)")
    (is (
      refused { gateway.address = "gateway"; }
      && refused { dns.address = "192.168.1.300"; }
      && refused { vpn.address = ""; }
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

    # autoUpgrade: time, spacingMinutes, allowReboot and rebootWindow typed,
    # and nothing else taken.
    (is
      (
        let
          errors = changes: (typedVars { autoUpgrade = changes; }).vars._nixlab.derived.errors;
        in
        refused { autoUpgrade.rebootwindow.lower = "01:00"; }
        &&
          errors { rebootwindow.lower = "01:00"; } == [
            "autoUpgrade.rebootwindow isn't a setting: did you mean autoUpgrade.rebootWindow? (autoUpgrade has allowReboot, drainMinutes, enable, imageSwitch, mode, pollSeconds, rebootWindow, spacingMinutes, staggerSeconds, time, waitMinutes)"
          ]
        &&
          lib.hasPrefix "autoUpgrade.reboot_window isn't a setting: did you mean autoUpgrade.rebootWindow?"
            (
              lib.head (errors {
                reboot_window = {
                  lower = "01:00";
                  upper = "04:00";
                };
              })
            )
        && lib.hasPrefix "autoUpgrade.spacing isn't a setting (autoUpgrade has " (
          lib.head (errors {
            spacing = 10;
          })
        )
        &&
          errors { rebootWindow.lowr = "01:00"; } == [
            "autoUpgrade.rebootWindow.lowr isn't a setting: did you mean autoUpgrade.rebootWindow.lower? (autoUpgrade.rebootWindow has lower, upper)"
          ]
        # A doubled letter dropped or added (levenshteinAtMost misses these).
        &&
          lib.hasPrefix "autoUpgrade.stagerSeconds isn't a setting: did you mean autoUpgrade.staggerSeconds?"
            (
              lib.head (errors {
                stagerSeconds = 30;
              })
            )
        && lib.hasPrefix "autoUpgrade.allowRebboot isn't a setting: did you mean autoUpgrade.allowReboot?" (
          lib.head (errors {
            allowRebboot = true;
          })
        )
      )
      "autoUpgrade takes only its settings: a misspelled one (rebootwindow, reboot_window, spacing, rebootWindow.lowr, stagerSeconds, allowRebboot) is a mistake, with a suggestion"
    )
    (is (
      let
        errors = changes: (typedVars { autoUpgrade = changes; }).vars._nixlab.derived.errors;
      in
      errors { time = "3:30"; } == [
        "autoUpgrade.time = \"3:30\": expected time of day, HH:MM (00:00 to 23:59)"
      ]
      &&
        errors { rebootWindow.lower = "3am"; } == [
          "autoUpgrade.rebootWindow.lower = \"3am\": expected time of day, HH:MM (00:00 to 23:59)"
        ]
      && lib.all (t: refused { autoUpgrade.time = t; }) [
        "25:00"
        "24:00"
        "12:60"
        "03:30:00"
        " 03:30"
        ""
      ]
      && refused { autoUpgrade.rebootWindow.upper = "6"; }
      && refused { autoUpgrade.spacingMinutes = -5; }
      && refused { autoUpgrade.spacingMinutes = "15"; }
      && refused { autoUpgrade.allowReboot = "yes"; }
      && refused { autoUpgrade.rebootWindow = "03:00-06:00"; }
      && !refused {
        autoUpgrade = {
          time = "00:00";
          spacingMinutes = 0;
          rebootWindow.upper = "23:59";
        };
      }
    ) "autoUpgrade's times are HH:MM (00:00 to 23:59), spacingMinutes a number, allowReboot a boolean")
    (is (
      errorsOf {
        autoUpgrade.rebootWindow = {
          lower = "04:00";
          upper = "04:00";
        };
      } == [
        "autoUpgrade.rebootWindow: lower and upper are both \"04:00\": give the window a length (it may cross midnight: lower = \"23:00\", upper = \"02:00\")"
      ]
      && errorsOf { autoUpgrade.rebootWindow.upper = "03:00"; } != [ ]
      && errorsOf { autoUpgrade.rebootWindow = nightly.rebootWindow; } == [ ]
    ) "a reboot window without a length (lower = upper) is refused; one across midnight is taken")
    (is (
      let
        au = changes: (typedVars { autoUpgrade = changes; }).vars.autoUpgrade;
      in
      (au { rebootWindow.lower = "01:00"; }).rebootWindow == {
        lower = "01:00";
        upper = "06:00";
      }
      &&
        (au { rebootWindow.upper = "05:00"; }).rebootWindow == {
          lower = "03:00";
          upper = "05:00";
        }
      &&
        (au { rebootWindow = null; }).rebootWindow == {
          lower = "03:00";
          upper = "06:00";
        }
      &&
        lib.getAttrs [ "time" "spacingMinutes" "allowReboot" ] (au { }) == {
          time = "03:30";
          spacingMinutes = 15;
          allowReboot = true;
        }
    ) "a partial rebootWindow keeps the other end's default (it used to replace the whole window)")
    (is
      (
        let
          master = cfgOf k3sNightly "tmaster";
          worker = cfgOf k3sNightly "tworker";
        in
        onCalendar master == [ "23:50" ]
        && onCalendar worker == [ "00:10" ]
        && master.modules.autoUpgrade.gate.args.rebootWindow == nightly.rebootWindow
        && master.modules.autoUpgrade.gate.args.allowReboot
        && lib.hasInfix "lower=23:00 upper=02:00" worker.modules.autoUpgrade.gate.inWindow
        && master.systemd.services.nixos-upgrade.script != ""
        && lib.hasInfix "nixlab-upgrade" master.systemd.services.nixos-upgrade.script
      )
      "with Kubernetes: the nightly timer starts at time + position × spacingMinutes (past midnight too), and the gate gets the window"
    )
    (is (
      let
        master = cfgOf nativeNightly "tmaster";
        worker = cfgOf nativeNightly "tworker";
      in
      onCalendar master == [ "23:50" ]
      && onCalendar worker == [ "00:10" ]
      && master.system.autoUpgrade.rebootWindow == nightly.rebootWindow
      && master.system.autoUpgrade.allowReboot
      && lib.hasInfix ''lower="23:00"'' worker.systemd.services.nixos-upgrade.script
      && lib.hasInfix ''upper="02:00"'' worker.systemd.services.nixos-upgrade.script
    ) "without Kubernetes: the same timer, and nixpkgs' upgrade gets the window")
    (is (
      let
        noReboot = mkTestLab { overrides.autoUpgrade.allowReboot = false; };
        noRebootNative = mkTestLab {
          overrides = {
            kubernetes.enable = false;
            nodes.tmaster.address = "192.168.1.10";
            nodes.tworker.address = "192.168.1.11";
            autoUpgrade.allowReboot = false;
          };
        };
      in
      !(cfgOf noReboot "tworker").modules.autoUpgrade.gate.args.allowReboot
      && !(cfgOf noRebootNative "tworker").system.autoUpgrade.allowReboot
    ) "allowReboot = false reaches the gate and nixpkgs' upgrade")

    # Every section takes only its own settings.
    (is (lib.all (path: refused (withStray path))
      sections
    ) "every section (and a node, a NAS share, a DDNS record) refuses a setting it doesn't have")
    (is (
      errorsOfTyped (withStray "ups") == [
        "ups.notASetting isn't a setting (ups has driver, enable, node, port, shutdownAtCharge)"
      ]
      &&
        errorsOfTyped { ups.drivr = "x"; } == [
          "ups.drivr isn't a setting: did you mean ups.driver? (ups has driver, enable, node, port, shutdownAtCharge)"
        ]
      && lib.hasPrefix "nas.shares.media.nsf isn't a setting: did you mean nas.shares.media.nfs?" (
        lib.head (errorsOfTyped {
          nas.shares.media.nsf = true;
        })
      )
      &&
        lib.hasPrefix
          "nodes.tworker.wakeOnLan.macc isn't a setting: did you mean nodes.tworker.wakeOnLan.mac?"
          (
            lib.head (errorsOfTyped {
              nodes.tworker.wakeOnLan = {
                interface = "enp1s0";
                mac = "aa:bb:cc:dd:ee:ff";
                macc = "x";
              };
            })
          )
      && lib.hasPrefix "lan.restrictClusterPort isn't a setting: did you mean lan.restrictClusterPorts?" (
        lib.head (errorsOfTyped {
          lan.restrictClusterPort = true;
        })
      )
    ) "a setting a section doesn't have is a mistake, with a suggestion when one is close")
    (is
      (
        let
          v = (typedVars { }).vars;
        in
        v.ups.driver == "usbhid-ups"
        && v.ups.port == "auto"
        && !(v.ups ? shutdownAtCharge)
        && v.tailscale.advertiseRoutes == [ v.lan.subnet ]
        && !(v.tailscale ? loginServer)
        &&
          v.diskEncryption == {
            tpm = true;
            remoteUnlock = true;
          }
        && !v.lan.restrictClusterPorts
        && v.nas.pool.name == "tank"
        &&
          v.nas.snapshots == {
            hourly = 24;
            daily = 30;
            monthly = 6;
          }
        &&
          v.auth == {
            provider = "github";
            oidcIssuer = "";
            allowedEmails = [ ];
          }
        && (typedVars { lan.subnet = "10.1.0.0/16"; }).vars.tailscale.advertiseRoutes == [ "10.1.0.0/16" ]
        && !(typedVars { nas.shares.media.users = [ ]; }).vars.nas.shares.media.nfs
      )
      "the settings the code read with defaults of its own are declared, with those defaults (advertiseRoutes follows lan.subnet)"
    )
    (is (
      refused { ups.shutdownAtCharge = 0; }
      && refused { ups.shutdownAtCharge = 101; }
      && refused { ups.shutdownAtCharge = "50"; }
      && !refused { ups.shutdownAtCharge = 50; }
      && refused { ups.driver = 1; }
      && refused { tailscale.advertiseRoutes = "192.168.1.0/24"; }
      && refused { tailscale.loginServer = true; }
      && refused { diskEncryption.tpm = "no"; }
      && refused { diskEncryption.remoteUnlock = 0; }
      && refused { lan.restrictClusterPorts = "yes"; }
      && refused { nas.pool.name = 1; }
      && refused { nas.snapshots.hourly = -1; }
      && refused { nas.shares.media.nfs = "yes"; }
    ) "they're typed: a battery charge from 1 to 100, routes a list, the switches booleans")
    (is
      (
        let
          power = cfgOf (mkTestLab {
            overrides = {
              ups = {
                enable = true;
                node = "tmaster";
                driver = "snmp-ups";
                port = "192.168.1.50";
                shutdownAtCharge = 40;
              };
              nodes.tmaster.address = "192.168.1.10";
            };
          }) "tmaster";
          defaults = cfgOf (mkTestLab {
            overrides = {
              ups = {
                enable = true;
                node = "tmaster";
              };
              nodes.tmaster.address = "192.168.1.10";
            };
          }) "tmaster";
          ts = cfgOf (mkTestLab {
            overrides.tailscale = {
              enable = true;
              loginServer = "https://hs.example.org";
              advertiseRoutes = [ "10.9.0.0/16" ];
            };
          }) "tmaster";
          tsDefault = cfgOf (mkTestLab { overrides.tailscale.enable = true; }) "tmaster";
        in
        power.power.ups.ups.ups.driver == "snmp-ups"
        && power.power.ups.ups.ups.port == "192.168.1.50"
        && lib.elem "override.battery.charge.low = 40" power.power.ups.ups.ups.directives
        && defaults.power.ups.ups.ups.driver == "usbhid-ups"
        && defaults.power.ups.ups.ups.port == "auto"
        && !lib.elem "ignorelb" defaults.power.ups.ups.ups.directives
        && lib.elem "--login-server=https://hs.example.org" ts.services.tailscale.extraUpFlags
        && lib.elem "--advertise-routes=10.9.0.0/16" ts.services.tailscale.extraUpFlags
        && lib.elem "--advertise-routes=192.168.1.0/24" tsDefault.services.tailscale.extraUpFlags
        && !lib.any (lib.hasPrefix "--login-server") tsDefault.services.tailscale.extraUpFlags
      )
      "ups' driver, port and shutdownAtCharge and tailscale's loginServer and advertiseRoutes reach the nodes"
    )
    (is
      (
        let
          enc =
            changes:
            cfgOf (mkTestLab {
              overrides = {
                nodes.tmaster.encrypt = true;
              }
              // changes;
            }) "tmaster";
          on = enc { };
          off = enc {
            diskEncryption = {
              tpm = false;
              remoteUnlock = false;
            };
          };
          # The tools read the typed value too (one default).
          tool =
            name: diskEncryption:
            (mkTools {
              vars = baseVars // {
                inherit diskEncryption;
              };
            }).${name}.drvPath;
          same =
            name:
            tool name { } == tool name {
              tpm = true;
              remoteUnlock = true;
            };
          differs = name: changes: tool name { } != tool name changes;
        in
        on.boot.initrd.network.enable
        && lib.elem "tpm2-device=auto" on.boot.initrd.luks.devices.crypted.crypttabExtraOpts
        && !off.boot.initrd.network.enable
        && off.boot.initrd.luks.devices.crypted.crypttabExtraOpts == [ ]
        && same "install"
        && same "unlock"
        && differs "install" { tpm = false; }
        && differs "install" { remoteUnlock = false; }
        && differs "unlock" { tpm = false; }
      )
      "diskEncryption's tpm and remoteUnlock reach the encrypted node, nixlab install and unlock (both on by default)"
    )
    (is
      (
        let
          fw = changes: (cfgOf (mkTestLab { overrides = changes; }) "tmaster").networking.firewall;
        in
        lib.elem 6443 (fw { }).allowedTCPPorts
        && !lib.elem 6443 (fw { lan.restrictClusterPorts = true; }).allowedTCPPorts
      )
      "lan.restrictClusterPorts closes the cluster's ports to everything but lan.subnet (off by default)"
    )

    # The nightly upgrade's start outside the reboot window: a warning.
    (is (windowWarnings { } == [ ]) "the defaults start every node inside the reboot window")
    (is
      (
        windowWarnings { spacingMinutes = 180; } == [
          "vars.nix: autoUpgrade: the nightly upgrade of tworker (at 06:30) starts outside rebootWindow (03:00 to 06:00): a node reboots for a new kernel only inside it, so it doesn't reboot by itself. A smaller spacingMinutes (now 180) or a wider rebootWindow fixes it."
        ]
        && !refused { autoUpgrade.spacingMinutes = 180; }
      )
      "a node whose turn starts after the window is named, with what to change (a warning, not an error)"
    )
    (is (
      lib.hasInfix "tmaster (at 02:00), tworker (at 02:15)" (
        lib.head (windowWarnings {
          time = "02:00";
        })
      )
      && lib.hasInfix "they don't reboot by themselves" (
        lib.head (windowWarnings {
          time = "02:00";
        })
      )
      # Past midnight, wrapped: 23:50 + 20 minutes is 00:10, inside 23:00 to 02:00.
      && windowWarnings nightly == [ ]
      && lib.hasInfix "tworker (at 02:10)" (
        lib.head (windowWarnings (nightly // { spacingMinutes = 140; }))
      )
      # Exactly at an end is outside (the window is strictly between).
      && lib.hasInfix "tmaster (at 03:00)" (
        lib.head (windowWarnings {
          time = "03:00";
        })
      )
    ) "the start wraps past midnight, the window may cross it, and its ends are outside")
    (is (
      windowWarnings {
        spacingMinutes = 180;
        allowReboot = false;
      } == [ ]
      &&
        windowWarnings {
          spacingMinutes = 180;
          mode = "continuous";
        } == [ ]
      &&
        windowWarnings {
          spacingMinutes = 180;
          enable = false;
        } == [ ]
    ) "no warning without reboots, nightly upgrades or upgrades at all")
  ];
}
