# The app catalog (catalog/) and its NixOS images on Kubernetes (lib/oci.nix).
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  mkTools,
  object,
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
          mkTestLab (
            lib.recursiveUpdate variants.catalog {
              overrides.apps.vaultwarden.native.services.vaultwarden.config.SIGNUPS_ALLOWED = true;
            }
          )
        )).services.vaultwarden.config.SIGNUPS_ALLOWED
      ) "Vaultwarden: no sign-ups unless asked (apps.vaultwarden.native)")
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

  # Every catalog entry without a Kubernetes side of its own builds a NixOS
  # image (lib/oci.nix): its system evaluates, with no unit setting the pod
  # can't apply. Checked here, so the render never has to evaluate it.
  catalog-nixos-images =
    let
      inherit (import ../../lib { inherit lib; }) catalog oci;
      images = lib.filterAttrs (name: _: catalog.kinds.${name} == "nixos-image") catalog.entries;
      app = name: {
        host = "${name}.example.org";
        node = null;
        runtime = "kubernetes";
        proxies = [ "10.42.0.0/16" ];
      };
      systemOf =
        name:
        (oci.system {
          inherit pkgs;
          stateVersion = "26.05";
          nixos = catalog.imageNixosOf name (app name);
        }).config;
      bad = lib.filterAttrs (_: p: p != [ ]) (
        lib.mapAttrs (name: _: oci.problems name (systemOf name)) images
      );
      builds = lib.all (
        name:
        (builtins.tryEval (
          builtins.unsafeDiscardStringContext
            (oci.image {
              inherit pkgs name;
              stateVersion = "26.05";
              nixos = catalog.imageNixosOf name (app name);
              tag = "test";
            }).drvPath
        )).success
      ) (lib.attrNames images);
      # A made-up app using what the pod can't apply, and what it can.
      made =
        oci.problems "made"
          (oci.system {
            inherit pkgs;
            stateVersion = "26.05";
            nixos = {
              systemd.services = {
                dyn.serviceConfig.DynamicUser = true;
                moved.serviceConfig.BindPaths = [ "/var/lib/a:/srv/a" ];
                same.serviceConfig = {
                  BindReadOnlyPaths = "-/etc/ssl /var/lib/b:/var/lib/b";
                  PrivateUsers = true;
                  ProtectSystem = "strict";
                };
                off = {
                  enable = false;
                  serviceConfig.RootDirectory = "/srv/root";
                };
              };
            };
          }).config;
      sys = systemOf "forgejo";
    in
    expect "catalog-nixos-images" [
      (is (
        lib.attrNames images == [
          "forgejo"
          "jellyfin"
          "nextcloud"
          "uptime-kuma"
          "vaultwarden"
        ]
      ) "nixlab's entries without a Kubernetes side of their own")
      (is (bad == { }) "none uses a unit setting the pod can't apply: ${builtins.toJSON bad}")
      (is builds "each one's image evaluates")
      (is
        (
          made == [
            "apps.made can't run as a NixOS image: dyn.service sets DynamicUser, which needs privileges the pod doesn't have (a mount namespace). Run it natively (apps.made.runtime = \"native\"), or override the setting (apps.made.native.systemd.services.dyn.serviceConfig.DynamicUser)"
            "apps.made can't run as a NixOS image: moved.service sets BindPaths, which needs privileges the pod doesn't have (a mount namespace). Run it natively (apps.made.runtime = \"native\"), or override the setting (apps.made.native.systemd.services.moved.serviceConfig.BindPaths)"
          ]
        )
        "a unit using a refused setting is reported, by unit and setting (a path bound onto itself, a disabled unit: not)"
      )
      (is
        (
          sys.boot.isContainer
          && sys.boot.nixStoreMountOpts == [ ]
          && !sys.systemd.services.forgejo.serviceConfig.PrivateUsers
          && sys.environment.etc.machine-id.text != ""
          && !sys.systemd.oomd.enable
          && !sys.networking.resolvconf.enable
          && lib.hasInfix "ForwardToConsole=yes" sys.services.journald.extraConfig
          && sys.services.forgejo.enable
        )
        "the image's system: a container, PrivateUsers off for every unit, a machine id, the pod's DNS, the journal on the console, and the app"
      )
    ];

  # Nextcloud from the catalog: its entry, its NixOS configuration, its
  # units in its NixOS image on Kubernetes, and natively with backups.
  catalog-nextcloud =
    let
      inherit (import ../../lib { inherit lib; }) catalog oci;
      c = catalog;
      e = c.entries.nextcloud;
      ssoOverrides = variants.sso.overrides;
      # The settings the image is built with (catalog.nix), with SSO.
      inherit
        (lib.findFirst (a: a.name == "nextcloud") null
          (import ../../modules/k8s/catalog.nix {
            inherit lib;
            userVars = typedVars (lib.recursiveUpdate baseVars ssoOverrides);
          }).kubernetesApps
        )
        settings
        ;
      plain = {
        host = "nextcloud.example.org";
        node = null;
        runtime = "kubernetes";
        proxies = [ "10.42.0.0/16" ];
      };
      nixosOf =
        app:
        (pkgs.nixos {
          imports = [ (c.nixosOf "nextcloud" app) ];
          boot.isContainer = true;
          system.stateVersion = "26.05";
        }).config;
      withSso = nixosOf settings;
      without = nixosOf plain;
      nc = withSso.services.nextcloud;
      image =
        (oci.system {
          inherit pkgs;
          stateVersion = "26.05";
          nixos = c.imageNixosOf "nextcloud" settings;
        }).config;
      units = image.systemd.services;
      inherit (image.systemd) timers;
      sso = units.nextcloud-sso;
      # a is ordered before b (by either's setting).
      before =
        a: b: lib.elem "${a}.service" units.${b}.after || lib.elem "${b}.service" units.${a}.before;
      lab = mkTestLab { overrides = ssoOverrides; };
      deployment = object lab "nextcloud" "Deployment" "nextcloud";
      # Natively, next to k3s, with per-app backups.
      native = master (
        mkTestLab (
          lib.recursiveUpdate variants.native-apps {
            overrides.apps.nextcloud = {
              enable = true;
              runtime = "native";
            };
          }
        )
      );
    in
    expect "catalog-nextcloud" [
      (is
        (
          e.meta.exposure == "vpn"
          &&
            e.meta.sso.redirectPaths == [
              "/apps/user_oidc/code"
              "/index.php/apps/user_oidc/code"
            ]
          && e.settings.dataSize.default == "50Gi"
        )
        "the entry: only VPN users by default, single sign-on through user_oidc, its files' size as a setting"
      )
      (is
        (
          c.stateOf "nextcloud" plain == {
            "/var/lib/nextcloud" = "50Gi";
            "/var/lib/postgresql" = "10Gi";
            "/var/lib/nextcloud-dumps" = "10Gi";
          }
          && (c.stateOf "nextcloud" (plain // { dataSize = "1Ti"; }))."/var/lib/nextcloud" == "1Ti"
          && e.native.noBackup == [ "/var/lib/postgresql" ]
        )
        "its state: files, database and dumps (dataSize sizes the files); the live database isn't backed up"
      )
      (is
        (
          nc.database.createLocally
          && nc.config.dbtype == "pgsql"
          && nc.configureRedis
          && withSso.services.redis.servers.nextcloud.save == [ ]
          && nc.config.adminuser == "admin"
          && nc.config.adminpassFile == "/var/lib/nextcloud/admin-password"
          && lib.versions.major nc.package.version == "33"
          && nc.hostName == "nextcloud.yourdomain.example.com"
          && nc.https
          && nc.settings.overwriteprotocol == "https"
          && nc.settings."overwrite.cli.url" == "https://nextcloud.yourdomain.example.com"
          && nc.settings.trusted_proxies == [ "10.42.0.0/16" ]
          &&
            withSso.services.nginx.virtualHosts."nextcloud.yourdomain.example.com".listen == [
              {
                addr = "0.0.0.0";
                port = 8380;
                ssl = false;
                extraParameters = [ ];
                proxyProtocol = false;
              }
            ]
        )
        "its NixOS configuration: PostgreSQL and Redis inside, a generated admin password, HTTPS behind the gateway's pods, on its port"
      )
      (is
        (
          nc.extraApps ? user_oidc
          && nc.settings.allow_local_remote_servers
          && nc.settings.default_certificates_bundle_path == "/nixlab/ca/ca-bundle.crt"
          && !(without.services.nextcloud.extraApps ? user_oidc)
          && !(without.services.nextcloud.settings ? allow_local_remote_servers)
          && !(without.systemd.services ? nextcloud-sso)
        )
        "with single sign-on: user_oidc, Dex's private address allowed, the internal CA trusted; without, none of it"
      )
      (is
        (
          sso.serviceConfig.LoadCredential == "client-secret:/nixlab/sso/client-secret"
          && sso.serviceConfig.User == "nextcloud"
          && lib.all (f: lib.hasInfix f sso.script) [
            "user_oidc:provider VPN"
            "--clientid=nextcloud"
            "--clientsecret-file=\"$CREDENTIALS_DIRECTORY/client-secret\""
            "--discoveryuri=https://auth.yourdomain.example.com/.well-known/openid-configuration"
            "--unique-uid=1"
            "--mapping-uid=preferred_username"
          ]
          && before "nextcloud-setup" "nextcloud-sso"
        )
        "single sign-on: a oneshot after the setup adds (or updates) the provider VPN, the secret from its credential, accounts by a hash (never an existing one: not admin)"
      )
      (is
        (
          before "nextcloud-admin-password" "nextcloud-setup"
          && before "nextcloud-restore" "nextcloud-setup"
          && before "postgresql-setup" "nextcloud-restore"
          && timers.nextcloud-dump.timerConfig.OnUnitActiveSec == "1h"
          && units.nextcloud-dump.serviceConfig.User == "postgres"
          && lib.hasInfix "pg_dump --format=custom nextcloud" units.nextcloud-dump.script
          && lib.hasInfix "mv \"$d/nextcloud.dump.tmp\" \"$d/nextcloud.dump\"" units.nextcloud-dump.script
          && lib.hasInfix "pg_restore --no-owner --role=nextcloud --dbname=nextcloud" units.nextcloud-restore.script
          && lib.hasInfix "table_schema = 'public'" units.nextcloud-restore.script
          && lib.hasInfix "dropdb nextcloud" units.nextcloud-restore.script
          && lib.hasInfix "\"$d/database-id\"" units.nextcloud-dump.script
          && lib.hasInfix "\"$d/database-id\"" units.nextcloud-restore.script
          && lib.hasInfix "rm -f \"$d/restore\"" units.nextcloud-restore.script
          && timers ? nextcloud-cron
        )
        "its units: the password before the setup, an hourly dump with its database's id, a restore from it before the setup into a database that's empty or not the dumps' own, Nextcloud's cron"
      )
      (is
        (lib.all (u: u.nextcloud-update-db.environment.NEXTCLOUD_CONFIG_DIR == "/var/lib/nextcloud/config")
          [
            units
            native.systemd.services
          ]
        )
        "update-db checks the install with the config directory (it said \"Cannot write into config directory!\" at every start)"
      )
      (is
        (
          let
            occ = lib.filter (
              p: p.name == "nextcloud-occ" && (p.meta.priority or 5) < 5
            ) image.environment.systemPackages;
          in
          lib.length occ == 1
          && lib.hasInfix "setpriv --reuid=nextcloud --regid=nextcloud --init-groups" (lib.head occ).text
          && lib.hasInfix "USER=nextcloud" (lib.head occ).text
          && !(lib.any (
            p: p.name == "nextcloud-occ" && (p.meta.priority or 5) < 5
          ) native.environment.systemPackages)
        )
        "in its NixOS image, nextcloud-occ works for root (kubectl exec): it becomes nextcloud with setpriv, no sudo or PAM; natively the module's own"
      )
      (is (
        oci.problems "nextcloud" image == [ ]
        && image.systemd.globalEnvironment.SSL_CERT_FILE == "/nixlab/ca/ca-bundle.crt"
      ) "its NixOS image: nothing the pod can't apply, the internal CA trusted by every unit")
      (is
        (
          (lib.head deployment.spec.template.spec.containers).ports == [
            {
              name = "http";
              containerPort = 8380;
            }
          ]
          &&
            lib.length (
              lib.filter (
                o: o.kind == "PersistentVolumeClaim"
              ) lab.nixidyEnv.config.applications.nextcloud.objects
            ) == 3
          && lib.any (
            v: v.name == "sso" && v.secret.secretName == "sso-nextcloud"
          ) deployment.spec.template.spec.volumes
          && lib.elem "nextcloud.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.vpnHosts
        )
        "on Kubernetes: a pod on its port with its three volumes and its client secret, served only through the VPN"
      )
      (is
        (
          native.services.nextcloud.enable
          &&
            native.services.nextcloud.settings.trusted_proxies == [
              "127.0.0.1"
              "::1"
              "10.42.0.0/16"
              "192.168.1.10"
            ]
          && lib.all (p: lib.hasInfix p native.systemd.services.nixlab-backup-nextcloud.script) [
            "/var/lib/nextcloud|nextcloud-nextcloud-var-lib-nextcloud\n"
            "/var/lib/nextcloud-dumps|nextcloud-nextcloud-var-lib-nextcloud-dumps\n"
          ]
          && !(lib.hasInfix "postgresql" native.systemd.services.nixlab-backup-nextcloud.script)
        )
        "natively: the gateway's addresses trusted (this node, the pods, the nodes), backed up without the live database"
      )
    ];

  # The catalog in a lab with k3s: on Kubernetes by default, an entry
  # without a Kubernetes side of its own as a NixOS image when allowed.
  catalog-k8s =
    let
      lab = labs.catalog-k8s;
      obj =
        app: kind:
        lib.findFirst (o: o.kind == kind) null (lab.nixidyEnv.config.applications.${app}.objects or [ ]);
      container = app: lib.head (obj app "Deployment").spec.template.spec.containers;
      pod = (obj "jellyfin" "Deployment").spec.template.spec;
      native = lab.nixidyEnv.config.nixlab.nativeApps;
      inherit (import ../../lib { inherit lib; }) oci;
      catalogOf =
        apps:
        import ../../modules/k8s/catalog.nix {
          inherit lib;
          userVars = typedVars (
            lib.recursiveUpdate baseVars {
              nodes.tmaster.address = "192.168.1.10";
              inherit apps;
            }
          );
        };
      m = master lab;
      # The k3s drop-in, linked from the runtime's file.
      dropIn = lib.any (
        r:
        lib.hasPrefix "L+ /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d/50-nixlab-systemd.toml - - - - /nix/store/" r
        && lib.hasSuffix "-nixlab-systemd.toml" r
      );
    in
    expect "catalog-k8s" [
      (is
        (
          lib.hasPrefix "docker.io/nixlab-catalog/jellyfin:" (container "jellyfin").image
          && !(native ? jellyfin)
          && lib.any (m: m.mountPath == "/var/lib/jellyfin") (container "jellyfin").volumeMounts
        )
        "with k3s and nixosImage, an entry without a Kubernetes side of its own runs as its NixOS image, its data at the same path as natively"
      )
      (is
        (
          (catalogOf { jellyfin.enable = true; }).formErrors == [
            "apps.jellyfin has no Kubernetes deployment of its own (no chart or image). Run it natively (apps.jellyfin.runtime = \"native\"), or allow a NixOS image on Kubernetes: apps.jellyfin.nixosImage = true."
          ]
          &&
            (catalogOf {
              jellyfin = {
                enable = true;
                runtime = "kubernetes";
              };
            }).formErrors == (catalogOf { jellyfin.enable = true; }).formErrors
          &&
            (catalogOf {
              jellyfin = {
                enable = true;
                runtime = "native";
              };
            }).formErrors == [ ]
        )
        "without nixosImage, such an entry on Kubernetes (by default with k3s, or asked) is an error offering both choices; natively it's fine"
      )
      (is
        (
          pod.runtimeClassName == "nixlab-systemd"
          && pod.terminationGracePeriodSeconds == 60
          && pod.securityContext.seccompProfile.type == "RuntimeDefault"
          && (container "jellyfin").tty
          && (container "jellyfin").imagePullPolicy == "Never"
          && (container "jellyfin").securityContext == { allowPrivilegeEscalation = false; }
          && (container "jellyfin").livenessProbe.httpGet.path == "/health"
          && (container "jellyfin").startupProbe.httpGet.path == "/health"
          && (obj "jellyfin" "Deployment").metadata.labels."nixlab.dev/kind" == "nixos-image"
          && (obj "jellyfin" "Deployment").spec.template.metadata.labels."nixlab.dev/kind" == "nixos-image"
          &&
            (obj "jellyfin" "Deployment").spec.selector.matchLabels == {
              "app.kubernetes.io/name" = "jellyfin";
            }
        )
        "its pod: the RuntimeClass, a terminal, never pulled (built on the nodes), time to stop, no privilege escalation, RuntimeDefault seccomp, its health path restarting it, the label nixlab.dev/kind: nixos-image"
      )
      (is (
        lib.elem {
          name = "run";
          emptyDir.medium = "Memory";
        } pod.volumes
        && lib.elem {
          name = "tmp";
          emptyDir = { };
        } pod.volumes
        && lib.elem {
          name = "run";
          mountPath = "/run";
        } (container "jellyfin").volumeMounts
        && lib.elem {
          name = "tmp";
          mountPath = "/tmp";
        } (container "jellyfin").volumeMounts
      ) "its /run (in memory) and /tmp: emptyDirs")
      (is (
        obj "nixos-images" "RuntimeClass" == {
          apiVersion = "node.k8s.io/v1";
          kind = "RuntimeClass";
          metadata.name = "nixlab-systemd";
          handler = "nixlab-systemd";
        }
        && !(labs.default.nixidyEnv.config.applications ? nixos-images)
      ) "the RuntimeClass nixlab-systemd, with a NixOS image (none without)")
      (is
        (
          lib.all (x: dropIn x.systemd.tmpfiles.rules) [
            m
            (master labs.default)
          ]
          && lib.hasInfix "[plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.nixlab-systemd]" oci.containerdRuntime
          && lib.hasInfix ''runtime_type = "io.containerd.runc.v2"'' oci.containerdRuntime
          && lib.hasInfix "cgroup_writable = true" oci.containerdRuntime
          && lib.hasInfix "SystemdCgroup = true" oci.containerdRuntime
          && m.systemd.services.k3s.restartTriggers != [ ]
        )
        "every Kubernetes node has the containerd runtime (a writable cgroup, systemd's cgroup driver) as a k3s drop-in, and k3s restarts for it"
      )
      (is (lib.any (i: (i.name or "") == "jellyfin.tar.gz")
        (master lab).services.k3s.images
      ) "the nodes carry its image, for k3s to import")
      (is
        (
          let
            imageOf =
              l:
              builtins.unsafeDiscardStringContext
                (lib.findFirst (i: (i.name or "") == "jellyfin.tar.gz") null (master l).services.k3s.images)
                .drvPath;
            other = mkTestLab (
              variants.catalog-k8s
              // {
                extraNixosModules = [
                  {
                    system.stateVersion = lib.mkForce "25.05";
                    nixpkgs.overlays = [ (_: prev: { nixlab-test-overlay = prev.hello; }) ];
                  }
                ];
              }
            );
          in
          imageOf lab == imageOf other
        )
        "a node's stateVersion and overlays don't change the image under its tag (the render can't see them)"
      )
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
              overrides.apps.vaultwarden.native.services.vaultwarden.config.SMTP_HOST = "other.example.com";
            }
          );
        in
        tag lab != tag other
      ) "apps.<name>.native changes a NixOS image (its tag), as it changes the native service")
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

  # Catalog entries v2 (catalog/default.nix), with the test-only entries of
  # tests/catalog/ as a repo's own (extraCatalog): a Kubernetes side of
  # their own, nixlab's settings typed, overrides per runtime, the data's
  # paths for the runtime switch, and an entry of yours over nixlab's.
  catalog-entries =
    let
      extraCatalog = ../catalog;
      c = (import ../../lib { inherit lib extraCatalog; }).catalog;
      # vars.nix as typed settings, with these entries (mkNixlab's view).
      typedWith = vars: (import ../../modules/vars { inherit lib; } { inherit vars extraCatalog; }).vars;
      labWith =
        apps:
        mkTestLab {
          inherit extraCatalog;
          overrides = { inherit apps; };
        };
      lab = labWith {
        whoami = {
          enable = true;
          greeting = "hello";
          kubernetes.env.EXTRA = "1";
        };
        jellyfin = {
          enable = true;
          runtime = "native";
        };
      };
      env = lab.nixidyEnv.config;
      obj = kind: lib.findFirst (o: o.kind == kind) null env.applications.whoami.objects;
      container = lib.head (obj "Deployment").spec.template.spec.containers;
      envOf = c: lib.listToAttrs (map (e: lib.nameValuePair e.name e.value) c.env);
      # Natively, with a NixOS override.
      native = master (labWith {
        whoami = {
          enable = true;
          runtime = "native";
          native.systemd.services.whoami.environment.WHOAMI_NAME = "mine";
        };
      });
      catalogOf =
        apps:
        import ../../modules/k8s/catalog.nix {
          inherit lib extraCatalog;
          userVars = typedWith (lib.recursiveUpdate baseVars { inherit apps; });
        };
      refused = apps: !(builtins.tryEval (labWith apps).nixidyEnv.environmentPackage.drvPath).success;
      appsData = import ../../lib/build/apps-data.nix {
        inherit lib extraCatalog;
        config = env;
        userVars = typedWith (
          lib.recursiveUpdate baseVars {
            apps = {
              whoami.enable = true;
              jellyfin = {
                enable = true;
                runtime = "native";
              };
            };
          }
        );
      };
      chart = labWith {
        chartdemo = {
          enable = true;
          kubernetes.deployment = {
            replicas = 2;
            podAnnotations = null;
          };
        };
      };
      release = chart.nixidyEnv.config.applications.chartdemo.helm.releases.chartdemo;
      # An image entry without a NixOS form (echo): with single sign-on and
      # lists of your own for its pod; with null for a webApp argument.
      objsOf =
        apps: overrides:
        (mkTestLab {
          inherit extraCatalog;
          overrides = lib.recursiveUpdate overrides { inherit apps; };
        }).nixidyEnv.config.applications.echo.objects;
      podOf = objs: (lib.findFirst (o: o.kind == "Deployment") null objs).spec.template.spec;
      echo = objsOf { echo.enable = true; } { };
      echoSso = objsOf {
        echo = {
          enable = true;
          kubernetes = {
            extraVolumes = [
              {
                name = "mine";
                emptyDir = { };
              }
            ];
            extraMounts = [
              {
                name = "mine";
                mountPath = "/mine";
              }
            ];
          };
        };
      } variants.sso.overrides;
      echoRoot = objsOf {
        echo = {
          enable = true;
          kubernetes.runAsUser = null;
        };
      } { };
      # The NixOS image's tag of an entry, with the catalog as given.
      tagWith =
        extra:
        (import ../../lib {
          inherit lib;
          extraCatalog = extra;
        }).catalog.tagOf
          {
            name = "helped";
            settings = { };
            nixpkgs = "";
          };
      # The documented lib.mkNixlab + lib.mkTools pattern (docs/customizing.md),
      # with a typed setting of an entry of yours.
      toolsWith =
        args:
        mkTools (
          {
            vars = lib.recursiveUpdate baseVars {
              apps.whoami = {
                enable = true;
                greeting = "hi";
              };
            };
            paths = {
              vars = "homelab/vars.nix";
              secrets = "secrets/secrets.yaml";
              hosts = "homelab/hosts";
            };
          }
          // args
        );
      evaluates = x: (builtins.tryEval (builtins.unsafeDiscardStringContext x)).success;
    in
    expect "catalog-entries" [
      (is (
        c.kinds.whoami == "image"
        && c.kinds.chartdemo == "chart"
        && c.kinds.vaultwarden == "nixos-image"
        && c.kinds."telegram-proxy" == "module"
        && c.runtimesOf c.entries.chartdemo == [ "kubernetes" ]
      ) "an entry's Kubernetes side is its image, its chart, its NixOS image, or a platform module")
      (is (
        container.image == "docker.io/traefik/whoami:v1.11.0"
        && !(lib.any (i: lib.hasPrefix "whoami" (i.name or "")) (master lab).services.k3s.images)
      ) "on Kubernetes an image entry runs its image (pulled: nothing built on the nodes)")
      (is
        (
          (envOf container).WHOAMI_NAME == "hello"
          && (envOf container).WHOAMI_PORT_NUMBER == "8080"
          && native.systemd.services.whoami.environment.WHOAMI_PORT_NUMBER == "8080"
          && (c.withSettings "whoami" { }).greeting == "nixlab"
        )
        "nixlab's setting for it (typed, with its default) reaches its Kubernetes side, as its native one"
      )
      (is
        ((envOf container).EXTRA == "1" && native.systemd.services.whoami.environment.WHOAMI_NAME == "mine")
        "each runtime's overrides, in its own words: apps.<name>.kubernetes (webApp arguments) and apps.<name>.native (NixOS)"
      )
      (is (
        lib.any (m: m.mountPath == "/data" && m.name == "whoami-data") container.volumeMounts
        && (obj "PersistentVolumeClaim").spec.resources.requests.storage == "1Gi"
        && lib.elem {
          namespace = "whoami";
          claim = "whoami-data";
        } env.nixlab.backupVolumes
      ) "its volumes: its native state at the paths stateMap gives, backed up")
      (is (
        (obj "HTTPRoute").metadata.annotations."nixlab.dev/exposure" == "lan"
        && (obj "HTTPRoute").spec.hostnames == [ "whoami.yourdomain.example.com" ]
        && env.nixlab.healthchecks.whoami == "/health"
      ) "the platform's part is applied for it: its host, exposure and health path")
      (is
        (
          appsData.catalog.whoami.stateMap == {
            "/var/lib/whoami" = "/data";
          }
          && appsData.catalog.whoami.kind == "image"
          && appsData.catalog.whoami.move.enable
          && appsData.catalog.jellyfin.stateMap == { "/var/lib/jellyfin" = "/var/lib/jellyfin"; }
        )
        "where each app's data is on either side (stateMap) is in the render's data, for the runtime switch"
      )
      (is (
        env.nixlab.nativeApps.jellyfin.port == 8097
        && c.entries.jellyfin.meta.description == "Jellyfin, from your own catalog."
      ) "an entry of yours wins over nixlab's of the same name")
      (is
        (
          # (Not the runtime switch's, tests/unit/handover.nix.)
          (lib.filter (w: !lib.hasInfix "won't carry its data" w)
            (catalogOf {
              whoami = {
                enable = true;
                nixosImage = true;
                native.services.foo = 1;
              };
              jellyfin = {
                enable = true;
                nixosImage = true;
                kubernetes.env.X = "1";
              };
              vaultwarden = {
                enable = true;
                runtime = "native";
                kubernetes.env.X = "1";
              };
            }).warnings
          ) == [
            "apps.jellyfin.kubernetes is set, but jellyfin has no Kubernetes side of its own (it runs as a NixOS image): it won't apply (apps.jellyfin.native does)"
            "apps.vaultwarden.kubernetes is set, but vaultwarden runs natively: it won't apply (apps.vaultwarden.native does)"
            "apps.whoami.native is set, but whoami runs on Kubernetes (its image): it won't apply (apps.whoami.kubernetes does)"
            "apps.whoami.nixosImage is set, but whoami has a Kubernetes deployment of its own (its image), which it uses: it's ignored (remove it)"
          ]
        )
        "overrides for the side an app doesn't run on are warned about (kept for a switch, not applied), and so is nixosImage for an entry with a Kubernetes side of its own"
      )
      (is
        (
          refused {
            whoami = {
              enable = true;
              kubernetes.host = "x.example.org";
            };
          }
          && refused {
            whoami = {
              enable = true;
              greeting = 1;
            };
          }
          && refused {
            chartdemo = {
              enable = true;
              auth = true;
            };
          }
        )
        "the platform's part can't be set through apps.<name>.kubernetes; nixlab's settings are typed; a chart can't have auth (yet)"
      )
      (is
        (
          release.values.deployment.replicas == 2
          && !release.values.ingressRoute.dashboard.enabled
          && chart.nixidyEnv.config.nixlab.healthchecks.chartdemo == "/ping"
          && lib.elem {
            namespace = "chartdemo";
            claim = "chartdemo-data";
          } chart.nixidyEnv.config.nixlab.backupVolumes
        )
        "a chart entry: its values, apps.<name>.kubernetes over them (Helm values), its health path and backed-up claims"
      )
      (is (
        (podOf echo).containers != [ ]
        && !(lib.any (o: o.kind == "PersistentVolumeClaim") echo)
        && (podOf echo).securityContext.runAsUser == 65534
      ) "an image entry with only a Kubernetes side, without state, runs there (no volumes)")
      (is
        (
          let
            pod = podOf echoSso;
            names = map (v: v.name) pod.volumes;
            mounts = map (m: m.mountPath) (lib.head pod.containers).volumeMounts;
          in
          lib.all (n: lib.elem n names) [
            "mine"
            "sso"
            "sso-ca"
            "ca-bundle"
          ]
          && lib.elem "/mine" mounts
          && lib.elem "/nixlab/sso" mounts
          && lib.elem "/nixlab/ca" mounts
          && lib.any (c: c.name == "ca-bundle") pod.initContainers
          && lib.any (o: o.kind == "Certificate" && o.metadata.name == "sso-ca") echoSso
        )
        "with single sign-on, lists of yours in apps.<name>.kubernetes keep the platform's: the client secret's volume and mount, the CA bundle's init container and certificate"
      )
      (is
        (
          !((podOf echoRoot).securityContext ? runAsUser)
          && release.values.deployment ? podAnnotations
          && release.values.deployment.podAnnotations == null
        )
        "null in apps.<name>.kubernetes reaches the side: a webApp argument dropped (runAsUser), a Helm value set to null (which removes the chart's default)"
      )
      (is
        (
          tagWith extraCatalog != tagWith { helped = ../catalog/_helped-changed; }
          && tagWith extraCatalog == tagWith { helped = ../catalog/helped; }
        )
        "an entry in a directory: its NixOS image's tag follows the helper files next to it, not the files around it"
      )
      (is (
        (catalogOf {
          signal-proxy = {
            enable = true;
            kubernetes.replicas = 2;
          };
        }).formErrors == [
          "apps.signal-proxy.kubernetes: signal-proxy is placed and routed by the platform (no Kubernetes side of its own to apply it to): remove the setting"
        ]
      ) "apps.<name>.kubernetes on a platform module (the proxies) is refused, not ignored")
      (is
        (
          evaluates (toolsWith { inherit extraCatalog; }).status.drvPath
          && !(evaluates (toolsWith { }).status.drvPath)
        )
        "lib.mkTools with extraCatalog takes an entry of yours' typed settings (without it, they're refused: the catalog doesn't have it)"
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
