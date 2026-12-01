# The app catalog (catalog/): an app on with one line in vars.nix, what it
# refuses, and the defaults an entry's two sides share. Its apps:
# catalog-apps.nix; its runtimes on Kubernetes: catalog-runtimes.nix.
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  pkgs,
  typedVars,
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
      (is
        (
          let
            c = master (
              mkTestLab (
                lib.recursiveUpdate variants.catalog {
                  overrides.apps.vaultwarden.native.services.vaultwarden.config = {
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
        )
        "apps.<name>.native reaches the app's service, and wins over the catalog's values (the rest stay)"
      )
      # Forgejo: no mirrors by default, as many as listed, none
      # with [ ]; its own module (native.extra) comes in with the settings.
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
    ];

  # What the catalog refuses, rather than ignore: an app it doesn't have, a
  # misspelled or mistyped setting, an exposure or runtime the lab can't give.
  catalog-refused =
    let
      entries = import ../../catalog { inherit lib; };
      refused =
        changes:
        !(builtins.tryEval
          (mkTestLab (lib.recursiveUpdate variants.catalog { overrides = changes; }))
          .nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "catalog-refused" [
      (is (refused { apps.nope.enable = true; }) "an app the catalog doesn't have is refused")
      (is (refused {
        apps.vaultwarden.singups = true;
      }) "a misspelled app setting is refused, not ignored")
      (is
        (
          refused {
            apps.forgejo = {
              enable = true;
              mirrors = "https://github.com/thatbagu/nixlab";
            };
          }
          && refused { apps.vaultwarden.nixos.services.vaultwarden.config.SMTP_HOST = "x"; }
        )
        "an entry's settings are typed (a wrong type is refused), and apps.<name>.nixos is gone (apps.<name>.native)"
      )
      (is (
        let
          apps =
            (import ../../modules/vars { inherit lib; } { vars = baseVars; }).options.apps.type.getSubOptions
              [ ];
          forgejo = apps.forgejo.type.getSubOptions [ ];
        in
        lib.all (n: apps ? ${n}) (lib.attrNames entries)
        && forgejo.mirrors.default == [ ]
        && forgejo.mirrors.type.description == "list of string"
        && (apps.nextcloud.type.getSubOptions [ ]).dataSize.default == "50Gi"
      ) "every catalog app is typed in vars.nix, with its entry's settings and their defaults")
      (is (
        refused {
          vpn.enable = false;
          apps.vaultwarden.exposure = "lan";
          apps.jellyfin.exposure = "vpn";
        }
        && !(refused { apps.jellyfin.exposure = "vpn"; })
      ) "exposure = \"vpn\" needs the VPN (here, natively)")
      (is (refused {
        apps.jellyfin.runtime = "kubernetes";
      }) "Kubernetes asked for in a lab without k3s is refused")
      # Where an app runs (lib/catalog.nix runtimeFor), for every kind of app.
      (is
        (
          (import ../../modules/k8s/catalog.nix {
            inherit lib;
            userVars = typedVars (
              lib.recursiveUpdate baseVars {
                apps = {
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
              }
            );
          }).formErrors == [
            "apps.signal-proxy.host: signal-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
            "apps.telegram-proxy.node: telegram-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
            "apps.telegram-proxy.auth: telegram-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
          ]
          &&
            (import ../../modules/k8s/catalog.nix {
              inherit lib;
              userVars = typedVars (lib.recursiveUpdate baseVars { apps.signal-proxy.enable = true; });
            }).formErrors == [ ]
        )
        "the proxies' host, node and auth are refused, not silently ignored (the platform places and routes them)"
      )
    ];

  # The defaults an entry's two sides agree on (its `parity`: what each side
  # sets, by the same names), for every entry with both a NixOS form and a
  # Kubernetes side of its own, each required to say them. Here nixlab's
  # (none yet) and the tests' (tests/catalog/).
  catalog-parity =
    let
      extraCatalog = ../catalog;
      c = (import ../../lib { inherit lib extraCatalog; }).catalog;
      # vars.nix as typed settings, with these entries (mkNixlab's view).
      typedWith = vars: (import ../../modules/vars { inherit lib; } { inherit vars extraCatalog; }).vars;
      both = lib.filterAttrs (_: e: e ? native && e ? kubernetes) c.entries;
      sides =
        name: e:
        let
          k8s = import ../../modules/k8s/catalog.nix {
            inherit lib extraCatalog;
            userVars = typedWith (lib.recursiveUpdate baseVars { apps.${name}.enable = true; });
          };
          app = k8s.settingsOf name { enable = true; };
          k = k8s.kubernetesArgs name app;
          inherit
            (pkgs.nixos {
              imports = [ (c.nixosOf name (app // { runtime = "native"; })) ];
              boot.isContainer = true;
              system.stateVersion = "26.05";
            })
            config
            ;
        in
        {
          native = e.parity.native config;
          kubernetes = e.parity.kubernetes k;
        };
      checked = lib.mapAttrs sides (lib.filterAttrs (_: e: e ? parity) both);
    in
    expect "catalog-parity" (
      [
        (is (lib.all (e: e ? parity) (lib.attrValues both))
          "every entry with both sides says the defaults they share (parity): ${
            toString (lib.attrNames (lib.filterAttrs (_: e: !(e ? parity)) both))
          }"
        )
        (is (checked ? whoami) "the tests' image entry is checked")
      ]
      ++ lib.mapAttrsToList (
        name: s:
        is (s.native == s.kubernetes)
          "${name}: both sides' defaults match (native ${builtins.toJSON s.native}, kubernetes ${builtins.toJSON s.kubernetes})"
      ) checked
    );
}
