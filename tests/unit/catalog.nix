# The app catalog (catalog/) and its translation into containers (lib/oci.nix).
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  pkgs,
  variants,
}:

{
  # The app catalog (catalog/): an app on with one line in vars.nix.
  catalog =
    let
      lab = labs.catalog;
      m = master lab;
      native = lab.nixidyEnv.config.nixlab.nativeApps;
      entries = import ../../catalog { inherit lib; };
      # Forgejo with its mirrors as given.
      forgejo =
        apps:
        master (
          mkTestLab (
            lib.recursiveUpdate variants.catalog {
              overrides.apps.forgejo = {
                enable = true;
              }
              // apps;
            }
          )
        );
      forgejoDefault = forgejo { };
      forgejoTwo = forgejo {
        mirrors = [
          "https://github.com/thatbagu/nixlab"
          "https://codeberg.org/forgejo/forgejo.git"
        ];
      };
      forgejoNone = forgejo { mirrors = [ ]; };
      refused =
        changes:
        !(builtins.tryEval
          (mkTestLab (lib.recursiveUpdate variants.catalog { overrides = changes; }))
          .nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "catalog" [
      (is (
        lib.attrNames native == [
          "jellyfin"
          "uptime-kuma"
          "vaultwarden"
        ]
        && lib.all (a: a.node == "tmaster") (lib.attrValues native)
      ) "the apps turned on run natively, on the first master by default")
      (is (
        m.services.jellyfin.enable && m.services.vaultwarden.enable && m.services.uptime-kuma.enable
      ) "each through its NixOS module")
      (is
        (
          m.services.uptime-kuma.settings.HOST == "0.0.0.0"
          && m.services.vaultwarden.config.ROCKET_ADDRESS == "0.0.0.0"
        )
        "the catalog's values win over the NixOS modules' own defaults (here: listening beyond localhost)"
      )
      (is (
        m.services.caddy.virtualHosts ? "jellyfin.home.arpa"
        && m.services.caddy.virtualHosts ? "kuma.home.arpa"
      ) "at <name>.<domain> through the gateway, or the host you give")
      (is (
        !m.services.vaultwarden.config.SIGNUPS_ALLOWED
        && m.services.vaultwarden.config.DOMAIN == "https://vaultwarden.home.arpa"
      ) "an app's own settings reach it")
      (is (lib.elem "/var/lib/jellyfin" (
        map (d: d.directory or d) m.environment.persistence."/persist".directories
      )) "its data is kept across reboots")
      (is (
        lab.nixidyEnv.config.nixlab.healthchecks.vaultwarden == "/alive"
      ) "its health path goes to the status page")
      (is (refused { apps.nope.enable = true; }) "an app the catalog doesn't have is refused")
      (is (
        !(entries.vaultwarden.native.nixos { host = "v.example.com"; })
        .services.vaultwarden.config.SIGNUPS_ALLOWED
        && (master (
          mkTestLab (lib.recursiveUpdate variants.catalog { overrides.apps.vaultwarden.signups = true; })
        )).services.vaultwarden.config.SIGNUPS_ALLOWED
      ) "Vaultwarden: no sign-ups unless asked (signups = true)")
      (is (refused {
        apps.vaultwarden.singups = true;
      }) "a misspelled app setting is refused, not ignored")
      (is (
        (import ../../modules/k8s/catalog.nix {
          inherit lib;
          userVars.apps.vaultwarden = {
            enable = true;
            singups = true;
          };
        }).unknownSettings == [
          "apps.vaultwarden.singups: unknown setting (known: auth, enable, exposure, host, nixos, node, runtime, sso, vpnGroups, signups)"
        ]
      ) "an unknown app setting is named, with the known ones")
      (is (
        (import ../../modules/k8s/catalog.nix {
          inherit lib;
          userVars.apps = lib.mapAttrs (
            _: e:
            {
              enable = true;
              host = null;
              node = null;
              runtime = null;
              nixos = { };
              auth = false;
            }
            // lib.mapAttrs (_: _: null) (e.meta.settings or { })
          ) entries;
        }).unknownSettings == [ ]
      ) "every catalog app's typed and documented settings are accepted")
      (is (
        let
          lanOnly = "@outside not remote_ip 192.168.1.0/24 10.0.100.0/24 127.0.0.1/8 ::1";
          c = master (
            mkTestLab (lib.recursiveUpdate variants.catalog { overrides.apps.jellyfin.exposure = "public"; })
          );
        in
        lib.hasInfix lanOnly m.services.caddy.virtualHosts."kuma.home.arpa".extraConfig
        && lib.hasInfix lanOnly m.services.caddy.virtualHosts."jellyfin.home.arpa".extraConfig
        && !(lib.hasInfix "remote_ip" c.services.caddy.virtualHosts."jellyfin.home.arpa".extraConfig)
      ) "natively: the entry's exposure (lan) and apps.<name>.exposure reach Caddy")
      (is (
        refused {
          vpn.enable = false;
          apps.vaultwarden.exposure = "lan";
          apps.jellyfin.exposure = "vpn";
        }
        && !(refused { apps.jellyfin.exposure = "vpn"; })
      ) "exposure = \"vpn\" needs the VPN (here, natively)")
      (is (
        entries.vaultwarden.meta.exposure == "vpn"
        && native.vaultwarden.exposure == "vpn"
        &&
          lib.hasInfix "@outside not remote_ip 10.0.100.0/24"
            m.services.caddy.virtualHosts."vaultwarden.home.arpa".extraConfig
        && refused { vpn.enable = false; }
        && !(refused {
          vpn.enable = false;
          apps.vaultwarden.exposure = "lan";
        })
      ) "Vaultwarden is VPN-only by default (so it needs the VPN, or another exposure)")
      (is (
        let
          c = master (
            mkTestLab (
              lib.recursiveUpdate variants.catalog {
                overrides.apps.vaultwarden.nixos.services.vaultwarden.config = {
                  SMTP_HOST = "smtp.example.com";
                  SIGNUPS_ALLOWED = true;
                };
              }
            )
          );
        in
        c.services.vaultwarden.config.SMTP_HOST == "smtp.example.com"
        && c.services.vaultwarden.config.SIGNUPS_ALLOWED
        && c.services.vaultwarden.config.ROCKET_PORT == 8222
      ) "apps.<name>.nixos reaches the app's service, and wins over the catalog's values (the rest stay)")
      # Forgejo: no mirrors by default, as many as listed, none
      # with [ ]; its own module (native.extra) comes in with the settings.
      (is (!(forgejoDefault.systemd.services ? forgejo-mirrors)) "Forgejo: no mirrors by default")
      (is (
        forgejoTwo.systemd.timers.forgejo-mirrors.timerConfig.OnUnitActiveSec == "1h"
      ) "Forgejo: the mirrors are checked hourly")
      (is (lib.hasInfix "codeberg.org/forgejo/forgejo.git" forgejoTwo.systemd.services.forgejo-mirrors.script) "Forgejo: the mirrors you list")
      (is (!(forgejoNone.systemd.services ? forgejo-mirrors)) "Forgejo: no mirrors with [ ]")
      (is forgejoDefault.services.forgejo.settings.service.DISABLE_REGISTRATION "Forgejo: no sign-ups unless asked")
      (is (lib.hasPrefix "https://forgejo." forgejoDefault.services.forgejo.settings.server.ROOT_URL) "Forgejo: its URL is https://forgejo.<domain>/")
      (is
        (lib.all (
          e:
          lib.all (k: e.meta ? ${k}) [
            "category"
            "description"
            "homepage"
            "health"
          ]
          && (
            e ? native
            && lib.all (k: e.native ? ${k}) [
              "port"
              "state"
              "nixos"
            ]
            || e ? module && e.meta.runtimes == [ "kubernetes" ]
          )
        ) (lib.attrValues entries))
        "every catalog entry says what it is and how to check it: a complete NixOS form, or a module that says it's Kubernetes only"
      )
      (is (lib.all (
        e: !(e ? native) || lib.elem "kubernetes" ((import ../../lib { inherit lib; }).catalog.runtimesOf e)
      ) (lib.attrValues entries)) "every app with a NixOS form runs both ways, from that one form")
      (is (refused {
        apps.jellyfin.runtime = "kubernetes";
      }) "Kubernetes asked for in a lab without k3s is refused")
      # Where an app runs (lib/catalog.nix runtimeFor), for every kind of app.
      (is
        (
          let
            r = (import ../../lib { inherit lib; }).catalog.runtimeFor;
          in
          r {
            can = [
              "native"
              "kubernetes"
            ];
            kube = true;
          } == "kubernetes"
          &&
            r {
              can = [
                "native"
                "kubernetes"
              ];
              kube = false;
            } == "native"
          &&
            r {
              can = [ "native" ];
              kube = true;
            } == "native"
          &&
            r {
              can = [ "kubernetes" ];
              kube = false;
            } == "kubernetes"
          &&
            r {
              can = [
                "native"
                "kubernetes"
              ];
              kube = true;
              asked = "native";
            } == "native"
        )
        "with k3s an app runs on Kubernetes when it can, else natively (no setting needed); without k3s natively; asked, as asked"
      )
      (is
        (
          (import ../../modules/k8s/catalog.nix {
            inherit lib;
            userVars.apps = {
              signal-proxy = {
                enable = true;
                host = "proxy.example.org";
              };
              telegram-proxy = {
                enable = true;
                node = "tmaster";
                auth = true;
              };
            };
          }).formErrors == [
            "apps.signal-proxy.host: signal-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
            "apps.telegram-proxy.node: telegram-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
            "apps.telegram-proxy.auth: telegram-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
          ]
          &&
            (import ../../modules/k8s/catalog.nix {
              inherit lib;
              userVars.apps.signal-proxy.enable = true;
            }).formErrors == [ ]
        )
        "the proxies' host, node and auth are refused, not silently ignored (the platform places and routes them)"
      )
    ];

  # Every catalog app that claims Kubernetes translates into a container
  # (lib/oci.nix): checked here, so the render never has to evaluate it.
  catalog-translates =
    let
      nixlabLib = import ../../lib { inherit lib; };
      c = nixlabLib.catalog;
      claims = lib.filterAttrs (_: e: lib.elem "kubernetes" (c.runtimesOf e) && e ? native) c.entries;
      translated = lib.mapAttrs (
        name: _:
        c.translate {
          inherit pkgs name;
          stateVersion = "26.05";
          nixos = c.nixosOf name {
            host = "${name}.example.org";
            node = null;
            runtime = "kubernetes";
          };
        }
      ) claims;
      bad = lib.filterAttrs (_: p: p != [ ]) (lib.mapAttrs (_: t: t.problems) translated);
      # Settings of the apps' units that the container doesn't apply and the
      # catalog page doesn't list (what changes on Kubernetes).
      documented = lib.concatMap (g: g.keys) nixlabLib.oci.notEnforced;
      undocumented = lib.filterAttrs (_: v: v != { }) (
        lib.mapAttrs (
          _: t:
          lib.filterAttrs (_: ks: ks != [ ]) (
            lib.mapAttrs (_: lib.subtractLists documented) t.graph.unenforced
          )
        ) translated
      );
    in
    expect "catalog-translates" [
      (is (
        bad == { }
      ) "every app that claims Kubernetes translates (or it says native only): ${builtins.toJSON bad}")
      (is (undocumented == { })
        "every unit setting the container doesn't apply is on the catalog page: ${builtins.toJSON undocumented}"
      )
    ];

  # A catalog image's unit takes its state directory over, contents
  # included, when another owner left it (data move-app copied from a
  # node), and leaves it alone when it's already its own.
  oci-state-owner =
    let
      t = (import ../../lib { inherit lib; }).oci.translate {
        inherit pkgs;
        name = "hello";
        stateVersion = "26.05";
        nixos = {
          systemd.services.hello = {
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              DynamicUser = true;
              StateDirectory = "hello";
              ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
            };
          };
        };
      };
    in
    pkgs.runCommand "oci-state-owner" { } ''
      scripts=$(grep -oE '/nix/store/[a-z0-9]{32}-hello-[^ "'"'"']*' ${t.entrypoint} | sort -u)
      grep -lE 'stat -c %U:%G .?/var/lib/hello' $scripts | xargs grep -c 'chown -R' >/dev/null \
        || { echo "no recursive chown of /var/lib/hello when its owner differs in: $scripts"; exit 1; }
      touch $out
    '';

  # The translator: Environment= values with quoted spaces, systemctl show
  # answering the properties asked, and each unit's settings the container
  # doesn't apply.
  oci-translator =
    let
      inherit (import ../../lib { inherit lib; }) oci;
      t = oci.translate {
        inherit pkgs;
        name = "envy";
        stateVersion = "26.05";
        nixos = {
          systemd.services.envy = {
            wantedBy = [ "multi-user.target" ];
            unitConfig.ConditionPathExists = "/etc/envy";
            serviceConfig = {
              ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
              Environment = [
                "\"A=b c\" D=e"
                "F='g h' I=j\\ k"
              ];
              ProtectSystem = "strict";
              NoNewPrivileges = true;
            };
          };
        };
      };
    in
    assert lib.assertMsg (
      oci.envWords "\"A=b c\" D=e 'F=g \"h\"'" == [
        "A=b c"
        "D=e"
        "F=g \"h\""
      ]
    ) "envWords splits as systemd does";
    assert lib.assertMsg (
      lib.sort (a: b: a < b) t.graph.unenforced.envy == [
        "Condition*"
        "NoNewPrivileges"
        "ProtectSystem"
      ]
    ) "the unit's unapplied settings are listed: ${builtins.toJSON t.graph.unenforced}";
    pkgs.runCommand "oci-translator" { } ''
      script=$(grep -oE '/nix/store/[a-z0-9]{32}-envy-envy' ${t.entrypoint} | head -1)
      for e in "export 'A=b c'" "export 'D=e'" "export 'F=g h'" "export 'I=j k'"; do
        grep -qF "$e" $script || { echo "missing: $e in $script"; cat $script; exit 1; }
      done
      export NIXLAB_RUN=$PWD/run; mkdir run
      sc=${t.systemctl}/bin/systemctl
      sleep 100 & pid=$!
      echo $pid > run/app.active; echo done > run/setup.active; touch run/broken.failed
      check() { [ "$1" = "$2" ] || { echo "expected '$2', got '$1'"; exit 1; }; }
      check "$($sc show -p MainPID --value app.service)" "$pid"
      check "$($sc show app --property=ActiveState)" "ActiveState=active"
      check "$($sc show -p SubState,MainPID setup)" "$(printf 'SubState=exited\nMainPID=0')"
      check "$($sc show -P Result broken)" "exit-code"
      check "$($sc show -p ActiveState --value broken)" "failed"
      check "$($sc show -p ActiveState --value gone)" "inactive"
      $sc is-active -q app || { echo "app should be active"; exit 1; }
      kill $pid
      touch $out
    '';

  # The catalog in a lab with k3s: on Kubernetes by default.
  catalog-k8s =
    let
      lab = labs.catalog-k8s;
      obj =
        app: kind:
        lib.findFirst (o: o.kind == kind) null (lab.nixidyEnv.config.applications.${app}.objects or [ ]);
      container = app: lib.head (obj app "Deployment").spec.template.spec.containers;
      native = lab.nixidyEnv.config.nixlab.nativeApps;
    in
    expect "catalog-k8s" [
      (is
        (
          lib.hasPrefix "docker.io/nixlab-catalog/jellyfin:" (container "jellyfin").image
          && !(native ? jellyfin)
          && lib.any (m: m.mountPath == "/var/lib/jellyfin") (container "jellyfin").volumeMounts
        )
        "with k3s, an app runs on Kubernetes by default: its NixOS service as an image, its data at the same path as natively"
      )
      (is (lib.any (i: (i.name or "") == "jellyfin.tar.gz")
        (master lab).services.k3s.images
      ) "the nodes carry its image, for k3s to import")
      (is (
        let
          tag =
            l:
            lib.last (
              lib.splitString ":"
                (lib.head
                  (lib.findFirst (o: o.kind == "Deployment") null l.nixidyEnv.config.applications.vaultwarden.objects)
                  .spec.template.spec.containers
                ).image
            );
          other = mkTestLab (
            lib.recursiveUpdate variants.catalog-k8s {
              overrides.apps.vaultwarden.nixos.services.vaultwarden.config.SMTP_HOST = "other.example.com";
            }
          );
        in
        tag lab != tag other
      ) "apps.<name>.nixos changes the image (its tag), as it changes the native service")
      (is (
        native ? uptime-kuma
        && native.uptime-kuma.node == "tmaster"
        && obj "uptime-kuma" "Deployment" == null
      ) "runtime = \"native\" runs one natively, in a lab with k3s")
      (is (
        (obj "jellyfin" "HTTPRoute").metadata.annotations."nixlab.dev/exposure" == "lan"
        && obj "jellyfin" "Middleware" != null
        && native.uptime-kuma.exposure == "lan"
      ) "exposure: the entry's default applies (jellyfin, uptime-kuma: lan)")
      (is
        (
          obj "vaultwarden" "HTTPRoute" == null
          && obj "vaultwarden" "Service" != null
          &&
            lib.findFirst (
              o: o.kind == "Certificate" && o.metadata.name == "vpn-vaultwarden-yourdomain-example-com"
            ) null lab.nixidyEnv.config.applications.wireguard.objects != null
        )
        "exposure: Vaultwarden is VPN-only by default (no route; the VPN serves it, with its certificate)"
      )
      (is (
        let
          other = mkTestLab (
            lib.recursiveUpdate variants.catalog-k8s { overrides.apps.vaultwarden.exposure = "public"; }
          );
          of =
            l: kind: lib.findFirst (o: o.kind == kind) null l.nixidyEnv.config.applications.vaultwarden.objects;
        in
        (of other "HTTPRoute").metadata.annotations."nixlab.dev/exposure" == "public"
        && of other "Middleware" == null
        &&
          (lib.head (of other "Deployment").spec.template.spec.containers).image == (container "vaultwarden")
          .image
      ) "exposure: apps.<name>.exposure reaches the route (and doesn't change the image)")
      (is
        (lib.all
          (
            changes:
            !(builtins.tryEval
              (mkTestLab (lib.recursiveUpdate variants.catalog-k8s { overrides.apps = changes; }))
              .nixidyEnv.environmentPackage.drvPath
            ).success
          )
          [
            { jellyfin.vpnGroups = [ "family" ]; }
            {
              vaultwarden = {
                enable = true;
                vpnGroups = [ "nobody" ];
              };
            }
            {
              signal-proxy = {
                enable = true;
                exposure = "lan";
              };
            }
          ]
        )
        "exposure: vpnGroups without \"vpn\", or naming an unknown group, is refused, and so is an exposure for the proxies (public by nature)"
      )
    ];

}
