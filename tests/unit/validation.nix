# Bad settings are refused with a clear message, one check per area.
{
  allLayersOff,
  baseVars,
  derivedOf,
  expect,
  hostRefused,
  is,
  k8sVars,
  lib,
  mkTestLab,
  renders,
  singleNode,
  typeVars,
  variants,
}:

let
  # vars.nix against its typed options, with some settings changed.
  typedVars = changes: typeVars { vars = lib.recursiveUpdate baseVars changes; };
  # A setting its type refuses (the module system's message names it).
  refused = changes: !(builtins.tryEval ((typedVars changes).check true)).success;
in
{
  # The checking itself: settings against their types, typos, the template's
  # placeholders, settings of your own (extraVarsModules), removed settings,
  # and refusing what doesn't work in the render and the nodes.
  validation = expect "validation" [
    (is (
      !(builtins.tryEval ((typedVars { profile = "duo"; }).check true)).success
    ) "a setting of the wrong value is refused by its type")
    (is (
      !(builtins.tryEval ((typedVars { nodes.tmaster.master = "yes"; }).check true)).success
    ) "a node setting of the wrong type is refused")
    (is (
      let
        r = builtins.tryEval (builtins.deepSeq ((typedVars { dns.enable = "yes"; }).check true) true);
      in
      !r.success
    ) "a wrong type is refused")
    (is (refused { nodes.tmaster.disk = "sda"; }) "a disk without /dev/ is refused")
    (is (refused { timezone = "Moscow"; }) "a city alone isn't a time zone")
    (is (lib.all (timezone: !refused { inherit timezone; }) [
      "America/Argentina/Buenos_Aires"
      "UTC"
      "Etc/GMT+5"
    ]) "real time zones are accepted")
    (is (
      !lib.any (lib.hasInfix "isn't a nixlab setting") (typedVars { }).warnings
    ) "the template's settings are all known")
    (is (lib.any (lib.hasInfix "\"montoring\" isn't a nixlab setting (did you mean \"monitoring\"?")
      (typedVars { montoring.enable = true; }).warnings
    ) "a misspelled setting is pointed out")
    (is (
      refused { monitoring.enabel = true; }
      &&
        lib.hasPrefix "monitoring.enabel isn't a setting: did you mean monitoring.enable? (monitoring has "
          (lib.head (typedVars { monitoring.enabel = true; }).vars._nixlab.derived.errors)
    ) "a misspelled setting inside a section is a mistake, with a suggestion")
    (is (
      refused { nodes.tmaster.hostnmae = "x"; }
      && lib.hasPrefix "nodes.tmaster.hostnmae isn't a setting: did you mean nodes.tmaster.hostname?" (
        lib.head (typedVars { nodes.tmaster.hostnmae = "x"; }).vars._nixlab.derived.errors
      )
    ) "a misspelled node setting is a mistake, with a suggestion")
    (is (
      refused { autoUpgrade.alowReboot = true; }
      && lib.hasPrefix "autoUpgrade.alowReboot isn't a setting: did you mean autoUpgrade.allowReboot?" (
        lib.head (typedVars { autoUpgrade.alowReboot = true; }).vars._nixlab.derived.errors
      )
    ) "a doubled letter dropped inside a section still gets its suggestion")
    (is (
      !lib.any (lib.hasInfix "did you mean") (typedVars { }).warnings
    ) "the template's section settings aren't taken for typos")
    (is (lib.any (lib.hasInfix "clusterSshKey is still the template's placeholder")
      (typedVars { clusterSshKey = "ssh-ed25519 REPLACE_WITH_YOUR_PUBLIC_KEY you@example.com"; }).warnings
    ) "the placeholder SSH key is pointed out")
    (is (lib.any (lib.hasInfix "domain is still the template's example")
      (typedVars { }).warnings
    ) "the example domain with Cloudflare is pointed out")
    (is (
      !lib.any (lib.hasInfix "domain is still") (typedVars { cloudflare.enable = false; }).warnings
    ) "the example domain without Cloudflare is fine")
    (is (
      let
        t = typeVars {
          vars = baseVars // {
            myapp.replicas = 3;
          };
          extraVarsModules = [
            {
              options.myapp.replicas = lib.mkOption {
                type = lib.types.int;
                default = 2;
              };
            }
          ];
        };
      in
      t.vars.myapp.replicas == 3
      && !lib.any (lib.hasInfix "isn't a nixlab setting") t.warnings
      && (t.check true)
    ) "extraVarsModules: settings of your own are typed and passed on")
    (is (
      let
        t = typeVars {
          vars = baseVars // {
            myapp.replicas = 0;
          };
          extraVarsModules = [
            (
              { config, ... }:
              {
                options.myapp.replicas = lib.mkOption { type = lib.types.int; };
                config.assertions = [
                  {
                    assertion = config.myapp.replicas > 0;
                    message = "myapp.replicas must be at least 1";
                  }
                ];
              }
            )
          ];
        };
      in
      t.vars._nixlab.derived.errors == [ "myapp.replicas must be at least 1" ]
    ) "extraVarsModules: checks of your own are reported with nixlab's")
    (is (
      let
        once = (typedVars { }).vars;
        twice = (typeVars { vars = once; }).vars;
      in
      removeAttrs twice [ "_nixlab" ] == removeAttrs once [ "_nixlab" ]
      && twice._nixlab.derived.errors == once._nixlab.derived.errors
      && twice._nixlab.derived.layers == once._nixlab.derived.layers
    ) "typed settings given again (mkTools with a lab's userVars) evaluate to themselves")
    (is (
      let
        t = typedVars { derived.layers.metallb = false; };
        t' = typedVars { _nixlab.derived.domain = "elsewhere.example.org"; };
      in
      lib.any (lib.hasInfix "\"derived\" isn't a nixlab setting") t.warnings
      && t.vars._nixlab.derived.layers.metallb == (typedVars { }).vars._nixlab.derived.layers.metallb
      && lib.any (lib.hasInfix "\"_nixlab\" isn't a nixlab setting") t'.warnings
      && t'.vars._nixlab.derived.domain == baseVars.domain
    ) "what's derived can't be set in vars.nix: derived and _nixlab are pointed out and ignored")
    (is (
      let
        t = typeVars {
          vars = baseVars // {
            derived = 2;
          };
          extraVarsModules = [
            {
              options.derived = lib.mkOption {
                type = lib.types.int;
                default = 1;
              };
            }
          ];
        };
      in
      t.check true && t.vars.derived == 2 && t.vars._nixlab.derived.errors == [ ]
    ) "extraVarsModules: a setting of your own may be called derived (nixlab's are under _nixlab)")
    (is (
      let
        d = k8sVars { };
      in
      !(d ? nodeErrors) && !(d.ddns ? errors) && !(d.sso ? errors)
    ) "no unread error lists: every check is in errors")
    (is (
      (k8sVars {
        vpn.enable = false;
        dns.enable = false;
      }).errors == [ ]
    ) "nothing needs the VPN or Pi-hole")
    (is (refused { gitops.engine = "fluxcd"; }) "an unknown GitOps engine is refused")
    (is ((k8sVars allLayersOff).errors == [ ]) "everything off is a valid setup")
    (is (
      !(renders (mkTestLab {
        overrides = {
          vpn.enable = false;
          # Dex needs the VPN (its own requires, core/sso/providers/dex/
          # contract.nix); Authelia (the default) doesn't, so this is
          # pinned to the provider this combination is broken for.
          sso = {
            enable = true;
            provider = "dex";
          };
        };
      }))
    ) "the render refuses a broken combination")
    (is (hostRefused
      (mkTestLab {
        overrides = {
          vpn.enable = false;
          sso = {
            enable = true;
            provider = "dex";
          };
        };
      }).nixosConfigurations.tmaster.config
    ) "the nodes refuse a broken combination")
  ];

  # Who can reach an app (exposure).
  validation-exposure = expect "validation-exposure" [
    (is (
      (k8sVars {
        statusPage.exposure = "vpn";
        vpn.enable = false;
      }).errors == [
        "statusPage: exposure = \"vpn\" serves it only through the VPN, which is off: turn the VPN on (vpn.enable = true), or use \"lan\""
      ]
      && (k8sVars { statusPage.exposure = "vpn"; }).errors == [ ]
      && refused { statusPage.exposure = "everyone"; }
      && (k8sVars { statusPage.exposure = "public"; }).errors == [ ]
    ) "exposure: \"vpn\" without the VPN and unknown levels are refused, with what to use")
    (is (lib.all (
      exposure:
      !(renders (mkTestLab {
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.webApp {
              name = "x";
              image = "x";
              port = 80;
              inherit exposure;
            }
          )
        ];
      }))
    ) [ "everyone" ]) "exposure: a webApp with an unknown level is refused")
    (is (
      !(builtins.tryEval ((typedVars { apps.jellyfin.exposure = "everyone"; }).check true)).success
    ) "exposure: apps.<name>.exposure is typed")
  ];

  # The network: Cilium, the service addresses, the API server, the edge and
  # public DNS (DDNS).
  validation-network = expect "validation-network" [
    (is (lib.elem
      "network.stack = \"cilium\" needs the first master's fixed address (nodes.<name>.address): Cilium replaces kube-proxy and reaches the API server there"
      (k8sVars { network.stack = "cilium"; }).errors
    ) "Cilium needs the first master's address")
    (is (lib.elem
      "network.stack = \"cilium\": leave metallb off (Cilium gives services their addresses)"
      (k8sVars {
        network.stack = "cilium";
        metallb.enable = true;
        nodes.tmaster.address = "192.168.1.10";
      }).errors
    ) "Cilium refuses MetalLB alongside")
    (is (lib.elem
      "network.stack = \"cilium\" needs metallbPool: Cilium gives services (gateway.address, dns.address, vpn.address) their addresses from it"
      (k8sVars {
        network.stack = "cilium";
        metallbPool = "";
        nodes.tmaster.address = "192.168.1.10";
      }).errors
    ) "Cilium without metallbPool is refused (its address pool would be empty)")
    (is (lib.any (lib.hasPrefix "network.stack = \"cilium\" doesn't work with profile = \"single\"")
      (derivedOf (
        lib.recursiveUpdate baseVars singleNode.overrides
        // {
          inherit (singleNode.replace) nodes;
        }
        // {
          network.stack = "cilium";
        }
      )).errors
    ) "Cilium on one machine is refused (services are on the node's address)")
    (is (
      !lib.any (lib.hasPrefix "network.stack = \"cilium\" needs metallbPool")
        (k8sVars {
          network.stack = "cilium";
          nodes.tmaster.address = "192.168.1.10";
        }).errors
    ) "Cilium with metallbPool is fine")
    (is (lib.elem "gateway.implementation = \"cilium\" needs network.stack = \"cilium\""
      (k8sVars { gateway.implementation = "cilium"; }).errors
    ) "Cilium's gateway needs Cilium")
    (is (lib.any (lib.hasPrefix "edge.enable doesn't work with gateway.implementation = \"cilium\"")
      (k8sVars {
        network.stack = "cilium";
        gateway.implementation = "cilium";
        edge.enable = true;
        nodes.tmaster.address = "192.168.1.10";
      }).errors
    ) "Cilium's gateway refuses the edge proxy")
    # Typed settings (modules/vars/options.nix).
    (is (
      let
        about = setting: lib.any (lib.hasPrefix "${setting}: give ");
        # `setting` may be a dotted path (dns.address): set it to null at
        # that path, merged over `overrides` (which may set another leaf
        # of the same path, e.g. dns.enable).
        missing =
          setting: overrides:
          about setting (k8sVars (
            lib.recursiveUpdate overrides (lib.setAttrByPath (lib.splitString "." setting) null)
          )).errors;
      in
      # Several machines: MetalLB's, Cilium's or k3s' own load balancer.
      lib.all
        (
          overrides:
          missing "gateway.address" overrides
          && missing "dns.address" overrides
          && missing "vpn.address" overrides
        )
        [
          { metallb.enable = true; }
          { metallb.enable = false; }
          {
            network.stack = "cilium";
            nodes.tmaster.address = "192.168.1.10";
          }
        ]
      # Only what's on needs its address.
      && !missing "gateway.address" { ingress.enable = false; }
      && !missing "dns.address" { dns.enable = false; }
      && !missing "vpn.address" { vpn.enable = false; }
      && !lib.any (s: missing s { kubernetes.enable = false; }) [
        "gateway.address"
        "dns.address"
        "vpn.address"
      ]
      && missing "gateway.address" {
        ingress.enable = false;
        tunnel = {
          enable = true;
          server = "203.0.113.7:2333";
        };
      }
      && (k8sVars { }).errors == [ ]
    ) "gateway.address, dns.address and vpn.address are needed on several machines, by what's on")
    (is
      (
        let
          single = lib.recursiveUpdate baseVars singleNode.overrides // {
            inherit (singleNode.replace) nodes;
            gateway.address = null;
            dns.address = null;
            vpn.address = null;
          };
          d = derivedOf single;
        in
        d.errors == [ ]
        && d.ipPools.gateway == d.singleNode.address
        && d.ipPools.dns == d.singleNode.address
        && d.ipPools.wireguard == d.singleNode.address
      )
      "one machine: the services are on the node's address, no gateway.address, dns.address or vpn.address needed"
    )
    (is (
      let
        d = k8sVars {
          nodes = {
            # Keys sorted the other way round: the first master is by hostname.
            a = {
              hostname = "zmaster";
              master = true;
              disk = "/dev/vda";
              address = "192.168.1.12";
            };
            b = {
              hostname = "mmaster";
              master = true;
              disk = "/dev/vda";
              address = "192.168.1.11";
            };
            c = {
              hostname = "amaster";
              master = true;
              disk = "/dev/vda";
              address = "192.168.1.10";
            };
          };
        };
      in
      d.apiServer == "192.168.1.10"
      && d.isNode "a"
      && d.isNode "amaster"
      && !d.isNode "zz"
      && !d.isNode null
      && (k8sVars { nodes.tmaster.master = false; }).apiServer == null
    ) "the API server is the first master by hostname, and a node is named by its key or hostname")
    (is (refused { nodes.tmaster.address = "tmaster"; }) "a malformed address is refused")
    (is (lib.elem "edge.enable needs ingress.enable = true"
      (k8sVars {
        edge.enable = true;
        ingress.enable = false;
      }).errors
    ) "the edge proxy needs ingress")
    (is (
      (lib.head
        (k8sVars {
          cloudflare.ddns.records = [
            {
              name = "app.yourdomain.example.com";
              ip = "203.0.113.5";
            }
          ];
        }).ddns.records
      ).ip == "203.0.113.5"
    ) "a DDNS record pinned to an address keeps it (the tunnel's VPS)")
    (is (lib.elem
      "cloudflare.ddns.records: www.other.org isn't in its zone example.org: set the record's zone to the domain it's in, or fix its name"
      (k8sVars {
        cloudflare.ddns.records = [
          {
            name = "www.other.org";
            zone = "example.org";
          }
        ];
      }).errors
    ) "a DDNS record outside its zone")
    (is (refused { cloudflare.publicIp = "home"; }) "a public IP that isn't one is refused")
    (is (refused { lanGatewayIp = "192.168.1.300"; }) "a lan gateway address that isn't one is refused")
    (is (
      lib.elem
        "tunnel.enable needs tunnel.server: the VPS's address and the tunnel's control port, like vps.example.com:2333"
        (k8sVars { tunnel.enable = true; }).errors
      && !lib.any (lib.hasPrefix "tunnel.enable needs tunnel.server")
        (k8sVars {
          tunnel = {
            enable = true;
            server = "vps.example.com:2333";
          };
        }).errors
    ) "the tunnel needs its server")
    (is (
      lib.elem
        "dns.enable without Kubernetes: give the first master its fixed address (nodes.tmaster.address): the DNS server points every app's name there"
        (k8sVars {
          kubernetes.enable = false;
          dns.enable = true;
        }).errors
      && !lib.any (lib.hasPrefix "dns.enable without Kubernetes")
        (k8sVars {
          kubernetes.enable = false;
          dns.enable = true;
          nodes.tmaster.address = "192.168.1.10";
        }).errors
      && !lib.any (lib.hasPrefix "dns.enable without Kubernetes") (k8sVars { }).errors
    ) "Pi-hole without Kubernetes needs the first master's address")
  ];

  # The VPN and single sign-on: groups, the subnet, its users, ssoUser.
  validation-vpn = expect "validation-vpn" [
    (is (lib.elem
      "wireguardUsers.bob.group = \"nope\" isn't a VPN group: admin, family, friends, guests (vpn.groups adds more)"
      (k8sVars { wireguardUsers.bob.group = "nope"; }).vpn.errors
    ) "an unknown VPN group is refused (natively it would mean no access, silently)")
    (is (
      (k8sVars {
        wireguardUsers.bob.group = "work";
        vpn.groups.work.allowedNetworks = [ "192.168.1.0/24" ];
      }).vpn.errors == [ ]
    ) "a group from vpn.groups is known")
    (is (lib.all refused [
      { vpn.subnet = "10.8.0.0/16"; }
      { vpn.subnet = "10.8.0.1/24"; }
      { vpn.subnet = "10.8.300.0/24"; }
    ]) "a VPN subnet that isn't a /24 is refused")
    (is (
      (k8sVars { vpn.subnet = "10.8.0.0/24"; }).vpn.errors == [
        "wireguardUsers.alice.ip (10.0.100.2) isn't in vpn.subnet 10.8.0.0/24: use .2 to .254 of it (or leave ip out: nixlab add-wg-user picks a free one)"
        "wireguardUsers.bob.ip (10.0.100.3) isn't in vpn.subnet 10.8.0.0/24: use .2 to .254 of it (or leave ip out: nixlab add-wg-user picks a free one)"
      ]
    ) "VPN users outside the subnet are reported")
    (is (
      !(renders (mkTestLab {
        overrides.vpn.subnet = "10.8.0.0/24";
      }))
    ) "the render refuses VPN users outside the subnet")
    (is
      (
        (k8sVars {
          wireguardUsers = {
            alice.ssoUser = "ally";
            bob.ssoUser = "ally";
          };
        }).errors == [ ]
        && refused { wireguardUsers.alice.ssoUser = "Ally Smith"; }
        &&
          (k8sVars { wireguardUsers.alice.ssoUser = "admin"; }).errors == [
            "wireguardUsers.alice.ssoUser = \"admin\": that's the name apps give their local admin (admin, nixlab): pick another"
          ]
        && (k8sVars { wireguardUsers.alice.ssoUser = "nixlab"; }).errors != [ ]
      )
      "ssoUser: several devices may share one; a malformed one, or an apps' local admin name, is refused"
    )
    (is (
      (k8sVars {
        # Dex needs the VPN; Authelia (the default) doesn't.
        sso = {
          enable = true;
          provider = "dex";
        };
        vpn.enable = false;
      }).errors == [ "sso.enable needs vpn.enable = true" ]
    ) "single sign-on without the VPN is reported")
  ];

  # The machines: masters, the single profile, the NAS, the UPS, Wake-on-LAN,
  # Tailscale.
  validation-machines = expect "validation-machines" [
    (is (lib.any (e: lib.hasPrefix "nodes: use an odd number of masters" e)
      (k8sVars { nodes.tworker.master = true; }).errors
    ) "two masters are refused")
    (is (lib.elem "nodes: at least one node needs master = true"
      (k8sVars { nodes.tmaster.master = false; }).errors
    ) "no master is refused")
    (is (lib.elem
      "profile = \"single\" is for one node: nodes has 2. Use profile = \"cluster\", or keep one node"
      (k8sVars { profile = "single"; }).errors
    ) "the single profile refuses two nodes")
    (is (lib.elem
      "profile = \"single\": give the node its fixed address (nodes.tmaster.address): every service is reached there"
      (derivedOf (
        baseVars
        // {
          profile = "single";
          nodes.tmaster = {
            hostname = "tmaster";
            master = true;
            disk = "/dev/vda";
          };
        }
      )).errors
    ) "the single profile needs the node's address")
    (is (lib.elem
      "edge.enable needs its own address: not with profile = \"single\". Turn it off (edge.enable = false), or use profile = \"cluster\""
      (derivedOf (
        baseVars
        // {
          profile = "single";
          edge.enable = true;
          nodes.tmaster = {
            hostname = "tmaster";
            master = true;
            disk = "/dev/vda";
            address = "192.168.1.50";
          };
        }
      )).errors
    ) "the single profile refuses the edge proxy")
    (is (lib.elem "nas.pool.layout = \"mirror\" needs at least 2 disks in nas.pool.disks"
      (k8sVars {
        nas = {
          enable = true;
          node = "tmaster";
          pool.disks = [ "/dev/sdb" ];
        };
      }).errors
    ) "a mirror of one disk is refused")
    (is (lib.elem
      "nas.shares.media: \"carol\" isn't in nas.users: add it there, or remove it from the share"
      (k8sVars {
        nas = {
          enable = true;
          node = "tmaster";
          pool = {
            layout = "single";
            disks = [ "/dev/sdb" ];
          };
          users = [ "alice" ];
          shares.media.users = [ "carol" ];
        };
      }).errors
    ) "a share user without an account is refused")
    (is (lib.elem "nas.node must be the node with the NAS disks: one of \"tmaster\", \"tworker\""
      (k8sVars {
        nas = {
          enable = true;
          node = "nope";
          pool = {
            layout = "single";
            disks = [ "/dev/sdb" ];
          };
        };
      }).errors
    ) "a NAS on an unknown node is refused")
    (is (lib.elem "ups.node must be the node the UPS is plugged into: one of \"tmaster\", \"tworker\""
      (k8sVars {
        ups = {
          enable = true;
          node = "nope";
        };
      }).errors
    ) "a UPS on an unknown node is refused")
    (is (refused {
      nodes.tworker.wakeOnLan = {
        interface = "eth0";
        mac = "nope";
      };
    }) "a malformed Wake-on-LAN MAC is refused")
    (is (
      !refused {
        nodes.tworker.wakeOnLan = {
          interface = "eth0";
          mac = "aa:BB:cc:dd:ee:ff";
        };
      }
    ) "a Wake-on-LAN MAC is fine in either case")
    (is (lib.elem
      "tailscale.routers: \"nope\" isn't one of your nodes: use one of \"tmaster\", \"tworker\""
      (k8sVars {
        tailscale = {
          enable = true;
          routers = [ "nope" ];
        };
      }).errors
    ) "an unknown Tailscale router is refused")
    (is (
      (k8sVars { k3s.leaderElection = { }; }).k3s.leaderElection == {
        leaseDuration = "60s";
        renewDeadline = "40s";
      }
      &&
        (k8sVars { k3s.leaderElection.leaseDuration = "90s"; }).k3s.leaderElection == {
          leaseDuration = "90s";
          renewDeadline = "40s";
        }
      && (k8sVars { }).k3s.leaderElection == null
      && refused { k3s.leaderElection.leaseDuraton = "90s"; }
    ) "k3s.leaderElection: both durations have defaults, an unknown one is refused")
  ];

  # Apps that need something else on: the proxies, native forms.
  validation-apps = expect "validation-apps" [
    (is (
      (k8sVars {
        ingress.enable = false;
        apps.signal-proxy.enable = true;
      }).errors == [ "apps.signal-proxy needs ingress.enable = true" ]
    ) "the Signal proxy without ingress is reported")
    (is (lib.elem
      "apps.signal-proxy needs Cloudflare (cloudflare.enable): a public certificate and DNS name"
      (k8sVars {
        cloudflare.enable = false;
        apps.signal-proxy.enable = true;
      }).errors
    ) "the Signal proxy without Cloudflare is reported, not skipped")
    (is (
      (import ../../modules/apps/catalog.nix {
        inherit lib;
        userVars =
          (typedVars {
            kubernetes.enable = false;
            apps.telegram-proxy.enable = true;
          }).vars;
      }).formErrors == [ "apps.telegram-proxy (Kubernetes only): needs kubernetes.enable = true" ]
    ) "a proxy without k3s is reported: it runs only on Kubernetes")
    (is (
      (import ../../modules/apps/catalog.nix {
        inherit lib;
        userVars =
          (typedVars {
            apps.signal-proxy = {
              enable = true;
              native.foo = 1;
            };
          }).vars;
      }).formErrors == [
        "apps.signal-proxy.native: signal-proxy has no NixOS form to apply it to (it runs only on Kubernetes): remove the setting"
      ]
    ) "apps.<name>.native on an app without a NixOS form is reported, not ignored")
  ];

  # Backups: targets, per-app backups, off-site copies.
  validation-backups = expect "validation-backups" [
    (is (lib.elem
      "backups.apps needs an S3 target: backups.target (or backups.offsite.target) = s3://<bucket>@<region>/<path>"
      (k8sVars {
        backups = {
          target = "nfs://192.168.1.10:/backups";
          apps.enable = true;
        };
      }).backups.errors
    ) "per-app backups need an S3 target")
    (is (refused {
      backups = {
        target = "s3://b@r/p";
        apps = {
          enable = true;
          volumes = [ "nope" ];
        };
      };
    }) "a malformed per-app backup volume is refused")
    (is (
      (k8sVars {
        storage.enable = false;
        backups.enable = true;
      }).errors == [ "backups.enable needs storage.enable = true" ]
    ) "backups without Longhorn are reported")
    (is (
      (k8sVars {
        backups = {
          enable = true;
          target = "ftp://nope";
        };
      }).backups.errors == [
        "backups.target must look like s3://<bucket>@<region>/<path> or nfs://<host>:/<path>, got \"ftp://nope\""
      ]
    ) "an unknown backup target is reported")
    (is (
      (k8sVars {
        backups = {
          enable = true;
          offsite.enable = true;
        };
      }).backups.errors == [
        "backups.offsite needs an nfs:// backups.target and an s3://<bucket>@<region>/<path> offsite.target"
      ]
    ) "an off-site copy without an NFS target is reported")
    (is (
      (k8sVars variants.backups-nfs-offsite.overrides).backups.errors == [ ]
    ) "a valid NFS + off-site setup has no errors")
    (is (
      !(renders (mkTestLab {
        overrides.backups = {
          enable = true;
          target = "ftp://nope";
        };
      }))
    ) "the render refuses an invalid backup target")
  ];
}
