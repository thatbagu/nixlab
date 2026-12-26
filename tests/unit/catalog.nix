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
  refused,
  typedVars,
  typedVarsWith,
  typeVars,
  variants,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
in
{
  # The app catalog (catalog/): an app on with one line in vars.nix.
  catalog =
    let
      lab = labs.catalog;
      m = master lab;
      native = lab.nixidyEnv.config.nixlab.nativeApps;
      entries = import ../../catalog {
        inherit lib;
        inherit (nixlabDeps) handover interfaces;
      };
      c =
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        }).catalog;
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
              "nixos"
            ]
            && e ? volumes
            || e ? module && e.meta.runtimes == [ "kubernetes" ]
          )
        ) (lib.attrValues entries))
        "every catalog entry says what it is and how to check it: a complete NixOS form, or a module that says it's Kubernetes only"
      )
      # Catalog tiers (docs/catalog-entries.md, "Catalog tiers"): every
      # nixlab entry says its tier, and a "popular" one really has what
      # that needs (c.tierErrors, derived from the entry's own data, not a
      # list of app names); today's popular apps (full runtime switching
      # already) and the two platform-routed proxies (one form, standard).
      (is (lib.all (n: c.tierErrors n == [ ]) (lib.attrNames c.nixlabEntries))
        "every nixlab catalog entry's tier is valid, and meets what it needs: ${builtins.toJSON (lib.concatMap c.tierErrors (lib.attrNames c.nixlabEntries))}"
      )
      # The import contract (lib/catalog/import.nix): every nixlab entry's
      # own `import` is well-formed, whichever tier.
      (is (lib.all (n: c.importErrors n == [ ]) (lib.attrNames c.nixlabEntries))
        "every nixlab catalog entry's import section is well-formed: ${builtins.toJSON (lib.concatMap c.importErrors (lib.attrNames c.nixlabEntries))}"
      )
      (is
        (
          lib.all (n: c.nixlabEntries.${n}.meta.tier == "popular") [
            "forgejo"
            "jellyfin"
            "nextcloud"
            "uptime-kuma"
            "vaultwarden"
            "immich"
            "home-assistant"
            "navidrome"
            "audiobookshelf"
          ]
          && lib.all (n: c.nixlabEntries.${n}.meta.tier == "standard") [
            "signal-proxy"
            "telegram-proxy"
          ]
        )
        "today's apps with full runtime switching already are popular, the platform-routed proxies (one form only) are standard"
      )
      (is (
        let
          withTier =
            (import ../../lib {
              inherit lib;
              extraCatalog = ../catalog;
              inherit (nixlabDeps) handover interfaces;
            }).catalog;
        in
        withTier.entries.whoami.meta.tier == "standard"
      ) "an extraCatalog entry without meta.tier defaults to \"standard\"")
      (is (lib.all (
        e:
        !(e ? native)
        || lib.elem "kubernetes" (
          (import ../../lib {
            inherit lib;
            inherit (nixlabDeps) handover interfaces;
          }).catalog.runtimesOf
            e
        )
      ) (lib.attrValues entries)) "every app with a NixOS form runs both ways, from that one form")
      (is
        (
          let
            r =
              (import ../../lib {
                inherit lib;
                inherit (nixlabDeps) handover interfaces;
              }).catalog.runtimeFor;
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
      entries = import ../../catalog {
        inherit lib;
        inherit (nixlabDeps) handover interfaces;
      };
      refusedWith = changes: refused (lib.recursiveUpdate variants.catalog { overrides = changes; });
    in
    expect "catalog-refused" [
      (is (refusedWith { apps.nope.enable = true; }) "an app the catalog doesn't have is refused")
      (is (refusedWith {
        apps.vaultwarden.singups = true;
      }) "a misspelled app setting is refused, not ignored")
      (is
        (
          refusedWith {
            apps.forgejo = {
              enable = true;
              mirrors = "https://github.com/thatbagu/nixlab";
            };
          }
          && refusedWith { apps.vaultwarden.nixos.services.vaultwarden.config.SMTP_HOST = "x"; }
        )
        "an entry's settings are typed (a wrong type is refused), and apps.<name>.nixos is gone (apps.<name>.native)"
      )
      (is (
        let
          apps = (typeVars { vars = baseVars; }).options.apps.type.getSubOptions [ ];
          forgejo = apps.forgejo.type.getSubOptions [ ];
        in
        lib.all (n: apps ? ${n}) (lib.attrNames entries)
        && forgejo.mirrors.default == [ ]
        && forgejo.mirrors.type.description == "list of string"
        && (apps.nextcloud.type.getSubOptions [ ]).dataSize.default == "50Gi"
      ) "every catalog app is typed in vars.nix, with its entry's settings and their defaults")
      (is (
        refusedWith {
          vpn.enable = false;
          apps.vaultwarden.exposure = "lan";
          apps.jellyfin.exposure = "vpn";
        }
        && !(refusedWith { apps.jellyfin.exposure = "vpn"; })
      ) "exposure = \"vpn\" needs the VPN (here, natively)")
      (is (refusedWith {
        apps.jellyfin.runtime = "kubernetes";
      }) "Kubernetes asked for in a lab without k3s is refused")
      # Where an app runs (lib/catalog.nix runtimeFor), for every kind of app.
      (is
        (
          (import ../../modules/apps/catalog.nix {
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
            (import ../../modules/apps/catalog.nix {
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
  # (Vaultwarden, Uptime Kuma) and the tests' (tests/catalog/); an entry with single
  # sign-on also with it on.
  catalog-parity =
    let
      extraCatalog = ../catalog;
      c =
        (import ../../lib {
          inherit lib extraCatalog;
          inherit (nixlabDeps) handover interfaces;
        }).catalog;
      both = lib.filterAttrs (_: e: e ? native && e ? kubernetes) c.entries;
      sidesWith =
        overrides: name: e:
        let
          k8s = import ../../modules/apps/catalog.nix {
            inherit lib extraCatalog;
            userVars = typedVarsWith extraCatalog (
              lib.recursiveUpdate (lib.recursiveUpdate baseVars overrides) { apps.${name}.enable = true; }
            );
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
      withParity = lib.filterAttrs (_: e: e ? parity) both;
      checked =
        lib.mapAttrs (sidesWith { }) withParity
        // lib.mapAttrs' (
          name: e: lib.nameValuePair "${name} (single sign-on)" (sidesWith variants.sso.overrides name e)
        ) (lib.filterAttrs (_: e: (e.meta or { }) ? sso) withParity);
    in
    expect "catalog-parity" (
      [
        (is (lib.all (e: e ? parity) (lib.attrValues both))
          "every entry with both sides says the defaults they share (parity): ${
            toString (lib.attrNames (lib.filterAttrs (_: e: !(e ? parity)) both))
          }"
        )
        (is (checked ? whoami) "the tests' image entry is checked")
        (is
          (
            checked ? vaultwarden
            && checked ? "vaultwarden (single sign-on)"
            && checked.vaultwarden.native.SIGNUPS_ALLOWED == "false"
            && checked.vaultwarden.native.adminPage == "closed"
            && checked.vaultwarden.native.reachedBy == "gateway"
            && checked.vaultwarden.native.dataFolder == "/data"
            && checked."vaultwarden (single sign-on)".native.SSO_ENABLED == "true"
          )
          "nixlab's Vaultwarden is checked, with and without single sign-on: sign-ups off, the admin page closed, reached through the gateway only"
        )
        (is
          (
            checked ? uptime-kuma
            &&
              checked.uptime-kuma.native == {
                HOST = "0.0.0.0";
                PORT = "3001";
                UPTIME_KUMA_DB_TYPE = "sqlite";
                # The version moves with every image bump (version.follows = "image"):
                # the generic check below already compares both sides.
                inherit (checked.uptime-kuma.kubernetes) version;
                listen = "0.0.0.0";
                dataDir = "/app/data";
                adminSetup = "closed";
                reachedBy = "gateway";
              }
          )
          "nixlab's Uptime Kuma is checked: its address, port and database, its data, its admin account made at its first start (its setup page closed), reached through the gateway only"
        )
      ]
      ++ lib.mapAttrsToList (
        name: s:
        is (s.native == s.kubernetes)
          "${name}: both sides' defaults match (native ${builtins.toJSON s.native}, kubernetes ${builtins.toJSON s.kubernetes})"
      ) checked
    );

  # Which side of an entry is the source of truth (its `version`,
  # lib/catalog.nix): what `nix run .#fix` does for it, planned without the
  # network (planFor: the tool only acts on the plan), each entry's version
  # well-formed, and nixlab's entries in step (nothing left for fix to do:
  # each nixpkgs follower's image at its package's version, each image
  # follower's hashes in pins/lock.json for its image's version).
  catalog-versions =
    let
      c =
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        }).catalog;
      fix = "run `nix run .#fix`";
      lock = builtins.fromJSON (builtins.readFile ../../pins/lock.json);
      plan = c.versionPlan { inherit pkgs; };
      ref = tag: "docker.io/x/app:${tag}@sha256:${lib.fixedWidthString 64 "1" ""}";
      # follows = "nixpkgs": the image's tag set to the package's version.
      nixpkgsSide =
        packageVersion:
        c.planFor {
          name = "app";
          version = c.versionWith "app" {
            package = "app-lts";
            tagSuffix = "-rootless";
          };
          ref = ref "1.0.0-rootless";
          pkgs.app-lts.version = packageVersion;
        };
      behind = nixpkgsSide "1.0.2";
      inStep = nixpkgsSide "1.0.0";
      # follows = "image": the native package's hashes at the image's
      # version, written by fix (lock), its .NET dependencies among them
      # (lock.nuget.<source>).
      imageSide =
        lock:
        c.planFor {
          name = "app";
          version = c.versionWith "app" {
            follows = "image";
            tagSuffix = "-slim";
            sources = {
              app = {
                owner = "o";
                repo = "app";
                tagPrefix = "v";
                npm = true;
              };
              app-server = {
                owner = "o";
                repo = "server";
                nuget = true;
              };
            };
            override = _: null;
          };
          ref = ref "2.1.0-slim";
          inherit lock;
        };
      written = {
        version = "2.1.0";
        sources = {
          app = {
            src = "sha256-a";
            npmDeps = "sha256-b";
          };
          app-server = {
            src = "sha256-c";
          };
        };
        nuget.app-server = [ ];
      };
      fresh = imageSide null;
      partly = imageSide {
        version = "2.1.0";
        sources.app.src = "sha256-a";
      };
      done = imageSide written;
      older = imageSide (written // { version = "2.0.0"; });
      noNuget = imageSide (removeAttrs written [ "nuget" ]);
      # Entries of yours with a version that's wrong.
      bad =
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
          extraCatalog = {
            typo = {
              native.nixos = _: { };
              version = {
                follows = "latest";
                pakage = "x";
                image = "nope";
              };
            };
            unbuilt = {
              native.nixos = _: { };
              version = {
                follows = "image";
                image = "vaultwarden";
                sources.a.owner = "o";
              };
            };
          };
        }).catalog;
      has = needle: lib.any (lib.hasInfix needle);
    in
    expect "catalog-versions" [
      (is
        (
          behind.update
          && behind.wantTag == "1.0.2-rootless"
          && behind.repo == "docker.io/x/app"
          && behind.tag == "1.0.0-rootless"
          && !inStep.update
        )
        "follows = \"nixpkgs\": the image's tag moves to its package's version (prefix and suffix kept), and only when they differ"
      )
      (is
        (
          fresh.stale
          && fresh.version == "2.1.0"
          && fresh.sources.app.tag == "v2.1.0"
          && fresh.sources.app-server.tag == "2.1.0"
          && fresh.sources.app.npm
          && fresh.sources.app-server.nuget
        )
        "follows = \"image\": its version from the image's tag, each source at its own tag, all of its hashes to compute"
      )
      (is (
        partly.stale
        && lib.elem "app.npmDeps" partly.missing
        && lib.elem "app-server.src" partly.missing
        && !lib.elem "app.src" partly.missing
      ) "follows = \"image\": a hash not written yet is still to compute, one written isn't")
      (is (
        !done.stale && done.missing == [ ]
      ) "follows = \"image\": nothing to do once every hash and its .NET dependencies are there")
      (is older.stale "follows = \"image\": hashes for another version are computed again")
      (is noNuget.stale "follows = \"image\": its .NET dependencies missing from the lock are computed again")
      (is (lib.all (n: c.versionErrors n == [ ]) (lib.attrNames c.entries))
        "nixlab's entries' versions are well-formed: ${builtins.toJSON (lib.concatMap c.versionErrors (lib.attrNames c.entries))}"
      )
      (is (
        let
          e = bad.versionErrors "typo";
        in
        has "follows is \"nixpkgs\" or \"image\"" e
        && has "version.pakage isn't one of its settings" e
        && has "has no images.nope" e
      ) "a version that's wrong is refused, saying what's wrong")
      (is (
        let
          e = bad.versionErrors "unbuilt";
        in
        has "needs override" e && has "sources.a needs owner and repo" e
      ) "follows = \"image\" needs its override and each source's repository")
      (is (
        lib.all (n: plan ? ${n} && plan.${n}.follows == "nixpkgs") [
          "forgejo"
          "nextcloud"
          "vaultwarden"
        ]
        && lib.all (n: plan ? ${n} && plan.${n}.follows == "image") [
          "jellyfin"
          "uptime-kuma"
        ]
      ) "Forgejo, Nextcloud and Vaultwarden follow nixpkgs; Jellyfin and Uptime Kuma their image")
      (is (lib.all (p: p.follows != "nixpkgs" || p.packageVersion != null) (
        lib.attrValues plan
      )) "each nixpkgs follower's package is in nixpkgs")
      (is (lib.all (p: p.follows != "nixpkgs" || !p.update) (lib.attrValues plan))
        "each nixpkgs follower's image is at its package's version (${fix}): ${
          builtins.toJSON (
            lib.mapAttrs (_: p: "${p.tag} -> ${p.wantTag}") (
              lib.filterAttrs (_: p: p.follows == "nixpkgs" && p.update) plan
            )
          )
        }"
      )
      (is (lib.all (p: p.follows != "image" || !p.stale) (lib.attrValues plan))
        "each image follower's hashes are in pins/lock.json for its image's version (${fix}): ${
          builtins.toJSON (
            lib.mapAttrs (_: p: p.missing) (lib.filterAttrs (_: p: p.follows == "image" && p.stale) plan)
          )
        }"
      )
      (is (
        (c.nativeSourcesOf "uptime-kuma" pkgs).uptime-kuma.src.outputHash
        == lock.native.uptime-kuma.sources.uptime-kuma.src
        && (c.nativePackageOf "uptime-kuma" pkgs).version == plan.uptime-kuma.version
      ) "an image follower's package is built by the hashes pins/lock.json has, at its image's version")
    ];

  # Every catalog entry's main unit (lib/native-state.nix unitOf: what its
  # native backup stops, its env goes to, nixlab logs shows) is a service
  # its NixOS module really has, and one that keeps running: Nextcloud's is
  # phpfpm-nextcloud (native.unit), its module having no nextcloud.service.
  catalog-units =
    let
      inherit
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        })
        nativeState
        ;
      unitsOf =
        extraCatalog:
        let
          c =
            (import ../../lib {
              inherit lib extraCatalog;
              inherit (nixlabDeps) handover interfaces;
            }).catalog;
          native = lib.filterAttrs (_: e: e ? native) c.entries;
        in
        lib.mapAttrs (
          name: e:
          let
            k8s = import ../../modules/apps/catalog.nix {
              inherit lib extraCatalog;
              userVars = typedVarsWith extraCatalog (
                lib.recursiveUpdate baseVars { apps.${name}.enable = true; }
              );
            };
            app = k8s.settingsOf name { enable = true; } // {
              runtime = "native";
            };
            services = nativeState.servicesOf {
              inherit pkgs;
              module = c.nixosOf name app;
              stateVersion = "26.05";
            };
            state = lib.attrNames (c.nativePathsOf name app);
            unit = nativeState.unitOf {
              inherit name services state;
              unit = e.native.unit or null;
            };
            handoverUnits = nativeState.handoverUnitsOf {
              inherit name services state;
              unit = e.native.unit or null;
              handoverUnits = e.native.handoverUnits or [ ];
            };
          in
          {
            inherit unit handoverUnits;
            # A service that runs (not a oneshot: without native.unit,
            # Nextcloud's was nextcloud-dump, the first with its state).
            exists =
              let
                svc = services.${lib.removeSuffix ".service" unit} or null;
              in
              svc != null && (svc.serviceConfig.Type or "simple") != "oneshot";
            # Every unit handoverUnitsOf names (the takeover's before=/
            # requiredBy=, modules/nixos/native/apps/handover.nix) is a
            # real service of its module, not a typo in native.handoverUnits.
            handoverUnitsKnown = lib.all (u: services ? ${lib.removeSuffix ".service" u}) handoverUnits;
          }
        ) native;
      nixlabs = unitsOf null;
      tests = unitsOf ../catalog;
    in
    expect "catalog-units" (
      [
        (is (nixlabs.nextcloud.unit == "phpfpm-nextcloud.service")
          "Nextcloud's main unit is the one it declares (native.unit: phpfpm-nextcloud), not nextcloud-dump (the first service with its state, a oneshot)"
        )
        (is (lib.length (lib.attrNames nixlabs) >= 5) "every native entry of nixlab's catalog is checked")
        (is
          (
            lib.elem "postgresql-setup.service" nixlabs.nextcloud.handoverUnits
            && lib.elem "postgresql.service" nixlabs.nextcloud.handoverUnits
            && lib.elem "phpfpm-nextcloud.service" nixlabs.nextcloud.handoverUnits
          )
          "Nextcloud's takeover gates its database's units too (native.handoverUnits), which its own StateDirectory=/ReadWritePaths=/WorkingDirectory= can't find (lib/native-state.nix handoverUnitsOf)"
        )
      ]
      ++ lib.mapAttrsToList (
        name: u: is u.exists "${name}: its main unit (${u.unit}) is a running service of its NixOS module"
      ) nixlabs
      ++ lib.mapAttrsToList (
        name: u:
        is u.handoverUnitsKnown "${name}: every unit its takeover gates (native.handoverUnits) is a real service of its NixOS module"
      ) nixlabs
      ++ lib.mapAttrsToList (
        name: u:
        is u.exists "${name} (the tests' catalog): its main unit (${u.unit}) is a running service of its NixOS module"
      ) tests
      ++ lib.mapAttrsToList (
        name: u:
        is u.handoverUnitsKnown "${name} (the tests' catalog): every unit its takeover gates (native.handoverUnits) is a real service of its NixOS module"
      ) tests
    );

  # Every native entry keeps its data where nixlab keeps it across reboots
  # and backs it up: its declared state (native.state). On a real node of
  # a lab with all of them on, with the node's stateVersion (a module's
  # defaults can depend on it: Vaultwarden's was /var/lib/bitwarden_rs
  # before 24.11), every directory its module's services use under /var/lib
  # (StateDirectory=, WorkingDirectory=, a path in their environment) is
  # inside a state path, as the node keeps it (a DynamicUser's under
  # /var/lib/private), and each state path is kept. A new entry is checked
  # by itself.
  catalog-state =
    let
      inherit
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        })
        catalog
        nativeState
        ;
      withNative = lib.attrNames (lib.filterAttrs (_: e: e ? native) catalog.entries);
      lab = mkTestLab (
        lib.recursiveUpdate variants.catalog {
          overrides.apps = lib.genAttrs withNative (_: {
            enable = true;
          });
        }
      );
      m = master lab;
      inherit (m.system) stateVersion;
      baseServices = lib.attrNames (
        nativeState.servicesOf {
          inherit pkgs stateVersion;
          module = { };
        }
      );
      kept = map (d: d.directory or d) m.environment.persistence."/persist".directories;
      checkOf =
        a:
        let
          # Its module's services (not those of any NixOS system), as this
          # node has them.
          names = lib.attrNames (
            removeAttrs (nativeState.servicesOf {
              inherit pkgs stateVersion;
              module = a.nixos;
            }) baseServices
          );
          services = lib.getAttrs (lib.filter (n: m.systemd.services ? ${n}) names) m.systemd.services;
          dynamic = nativeState.dynamicStateDirs services;
          # A path as the node keeps it: under /var/lib/private for a
          # DynamicUser's directory.
          real =
            p:
            let
              rel = lib.removePrefix "/var/lib/" (lib.removeSuffix "/" p);
              top = lib.head (lib.splitString "/" rel);
            in
            if lib.elem top dynamic then "/var/lib/private/${rel}" else "/var/lib/${rel}";
          underVarLib = v: lib.isString v && lib.hasPrefix "/var/lib/" v;
          used = lib.unique (
            map real (
              lib.concatMap (
                s:
                let
                  c = s.serviceConfig;
                in
                map (d: "/var/lib/${d}") (
                  lib.concatMap (v: lib.filter (d: d != "") (lib.splitString " " v)) (
                    lib.toList (c.StateDirectory or [ ])
                  )
                )
                ++ lib.filter underVarLib [ (lib.removePrefix "-" (c.WorkingDirectory or "")) ]
                ++ lib.filter underVarLib (map toString (lib.attrValues s.environment))
              ) (lib.attrValues services)
            )
          );
          declared = map (nativeState.persisted dynamic) a.state;
          inside = p: lib.any (d: p == d || lib.hasPrefix "${d}/" p) declared;
          # Not data, so not kept, when this app configured its own Redis
          # server (by its own name, the nextcloud and immich NixOS
          # modules' convention) to save nothing to disk (a cache or job
          # queue, services.redis.servers.<name>.save = [ ]): its state
          # directory, read the same way `used` finds any other (so a new
          # entry doing the same needs no edit here).
          redisNotData =
            let
              redis = services."redis-${a.name}" or null;
              saves = (m.services.redis.servers.${a.name} or { }).save or null;
              dirs = lib.concatMap (v: lib.filter (d: d != "") (lib.splitString " " v)) (
                lib.toList (redis.serviceConfig.StateDirectory or [ ])
              );
            in
            if redis == null || saves != [ ] then [ ] else map (d: real "/var/lib/${d}") dirs;
          # Not data either: nginx's own StateDirectory (its module gives
          # it one now, for its temp and cache directories - never the
          # app's own data, whichever app put nginx in front of itself).
          nginxNotData =
            let
              nginx = services.nginx or null;
              dirs = lib.concatMap (v: lib.filter (d: d != "") (lib.splitString " " v)) (
                lib.toList (nginx.serviceConfig.StateDirectory or [ ])
              );
            in
            if nginx == null then [ ] else map (d: real "/var/lib/${d}") dirs;
        in
        {
          outside = lib.filter (
            p: !(inside p) && !(lib.elem p redisNotData) && !(lib.elem p nginxNotData)
          ) used;
          unkept = lib.filter (d: !(lib.elem d kept)) declared;
          inherit used;
        };
      checked = lib.mapAttrs (_: checkOf) lab.nixidyEnv.config.nixlab.nativeApps;
    in
    expect "catalog-state" (
      [
        (is (
          lib.attrNames lab.nixidyEnv.config.nixlab.nativeApps == withNative
        ) "every entry with a native side runs natively in the lab: ${toString withNative}")
        (is (stateVersion == "24.05") "with the nodes' stateVersion (${stateVersion})")
        (is (
          checked.uptime-kuma.used == [ "/var/lib/private/uptime-kuma" ]
        ) "a DynamicUser's directory is where the node has it (/var/lib/private)")
        (is (
          m.services.redis.servers.nextcloud.save == [ ]
        ) "Nextcloud's Redis, left out as not data, saves nothing")
      ]
      ++ lib.concatLists (
        lib.mapAttrsToList (name: c: [
          (is (c.used != [ ]) "${name}: its module's data directories are found")
          (is (
            c.outside == [ ]
          ) "${name}: its data is inside its state (${toString c.used}; outside: ${toString c.outside})")
          (is (c.unkept == [ ]) "${name}: its state is kept across reboots (not: ${toString c.unkept})")
        ]) checked
      )
    );
}
