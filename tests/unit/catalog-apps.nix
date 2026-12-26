# The catalog's apps, one check each where they do more than the generic
# entry: Forgejo, Vaultwarden, Uptime Kuma, Nextcloud.
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  nativeNextcloudLab,
  object,
  pkgs,
  refused,
  typedVars,
  variants,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
in
{
  # Forgejo from the catalog: its mirrors, sign-ups and URL.
  catalog-forgejo =
    let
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
          "https://github.com/nixlab-sh/nixlab"
          "https://codeberg.org/forgejo/forgejo.git"
        ];
      };
      forgejoNone = forgejo { mirrors = [ ]; };
    in
    expect "catalog-forgejo" [
      (is (!(forgejoDefault.systemd.services ? forgejo-mirrors)) "Forgejo: no mirrors by default")
      (is (
        forgejoTwo.systemd.timers.forgejo-mirrors.timerConfig.OnUnitActiveSec == "1h"
      ) "Forgejo: the mirrors are checked hourly")
      (is (lib.hasInfix "codeberg.org/forgejo/forgejo.git" forgejoTwo.systemd.services.forgejo-mirrors.script) "Forgejo: the mirrors you list")
      (is (!(forgejoNone.systemd.services ? forgejo-mirrors)) "Forgejo: no mirrors with [ ]")
      (
        let
          m = forgejoTwo.systemd.services.forgejo-mirrors;
        in
        is
          (
            forgejoTwo.systemd.services.forgejo.serviceConfig.Type == "notify"
            && lib.elem "forgejo.service" m.after
            && lib.elem "forgejo.service" m.requires
            && !(lib.hasInfix "/version" m.script)
            && !(lib.hasInfix "exit 0" m.script)
            && lib.hasInfix "set -euo pipefail" m.script
          )
          "Forgejo: the mirrors start once Forgejo says it's ready (Type=notify), no polling, and fail when they fail"
      )
      (is forgejoDefault.services.forgejo.settings.service.DISABLE_REGISTRATION "Forgejo: no sign-ups unless asked")
      (is (lib.hasPrefix "https://forgejo." forgejoDefault.services.forgejo.settings.server.ROOT_URL) "Forgejo: its URL is https://forgejo.<domain>/")
    ];

  # Vaultwarden from the catalog: no sign-ups unless asked, VPN-only by
  # default; on Kubernetes from its official image, the same way.
  catalog-vaultwarden =
    let
      lab = labs.catalog;
      m = master lab;
      native = lab.nixidyEnv.config.nixlab.nativeApps;
      entries = import ../../catalog {
        inherit lib;
        inherit (nixlabDeps) handover interfaces;
      };
      refusedWith = changes: refused (lib.recursiveUpdate variants.catalog { overrides = changes; });
      # On Kubernetes (by default with k3s), with an override of its own.
      kube = labs.catalog-k8s;
      deployment = object kube "vaultwarden" "Deployment" "vaultwarden";
      pod = deployment.spec.template.spec;
      container = lib.head pod.containers;
      env = lib.listToAttrs (map (e: lib.nameValuePair e.name (e.value or null)) container.env);
    in
    expect "catalog-vaultwarden" [
      (is
        (
          container.image == (import ../../lib/images.nix { inherit lib; }).images.vaultwarden
          && lib.hasPrefix "docker.io/vaultwarden/server:" container.image
          && !(kube.nixidyEnv.config.nixlab.nativeApps ? vaultwarden)
          && !(lib.any (i: lib.hasPrefix "vaultwarden" (i.name or "")) (master kube).services.k3s.images)
        )
        "on Kubernetes, by default, Vaultwarden runs its official image, pinned (pins/default.nix), not a NixOS image built on the nodes"
      )
      (is
        (
          env.SIGNUPS_ALLOWED == "false"
          && env.DOMAIN == "https://vaultwarden.yourdomain.example.com"
          && env.ROCKET_PORT == "8222"
          && env.DATA_FOLDER == "/data"
          && env.SMTP_HOST == "smtp.example.com"
          && !(lib.any (n: env ? ${n}) [
            "ADMIN_TOKEN"
            "ADMIN_TOKEN_FILE"
            "DISABLE_ADMIN_TOKEN"
          ])
          && !(env ? SSO_ENABLED)
        )
        "its environment: no sign-ups, no admin token (the admin page is disabled), its URL and port, its data in /data, apps.vaultwarden.kubernetes over the entry's"
      )
      (is
        (
          pod.securityContext.runAsUser == 1000
          && pod.securityContext.runAsNonRoot
          && pod.securityContext.fsGroup == 1000
          &&
            container.securityContext == {
              allowPrivilegeEscalation = false;
              capabilities.drop = [ "ALL" ];
            }
          &&
            container.ports == [
              {
                name = "http";
                containerPort = 8222;
              }
            ]
          &&
            (object kube "vaultwarden" "Service" "vaultwarden").spec.ports == [
              {
                name = "http";
                port = 80;
                targetPort = "http";
              }
            ]
          && !(pod.hostNetwork or false)
        )
        "as an unprivileged user (no capabilities), on 8222 (above 1024), reached through its Service only"
      )
      (is (
        lib.elem {
          name = "vaultwarden-data";
          mountPath = "/data";
        } container.volumeMounts
        &&
          (object kube "vaultwarden" "PersistentVolumeClaim" "vaultwarden-data")
          .spec.resources.requests.storage == "1Gi"
      ) "its data: the volume data, /var/lib/vaultwarden natively and /data in its image, 1Gi")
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
      (is (
        entries.vaultwarden.meta.exposure == "vpn"
        && native.vaultwarden.exposure == "vpn"
        &&
          lib.hasInfix "@outside not remote_ip 10.0.100.0/24"
            m.services.caddy.virtualHosts."vaultwarden.home.arpa".extraConfig
        && refusedWith { vpn.enable = false; }
        && !(refusedWith {
          vpn.enable = false;
          apps.vaultwarden.exposure = "lan";
        })
      ) "Vaultwarden is VPN-only by default (so it needs the VPN, or another exposure)")
      (is
        (
          m.system.stateVersion == "24.05"
          && m.services.vaultwarden.config.DATA_FOLDER == "/var/lib/vaultwarden"
          && m.systemd.services.vaultwarden.serviceConfig.StateDirectory == "vaultwarden"
          && lib.any (lib.hasInfix "vaultwarden-from-bitwarden-rs") (
            lib.toList m.systemd.services.vaultwarden.serviceConfig.ExecStartPre
          )
        )
        "natively its data is in its state, /var/lib/vaultwarden (kept and backed up), whatever the node's stateVersion (the module's default before 24.11: /var/lib/bitwarden_rs), and what was left there is brought over once"
      )
      (is
        (
          !(pkgs.nixos {
            imports = [
              (
                (import ../../lib {
                  inherit lib;
                  inherit (nixlabDeps) handover interfaces;
                }).catalog.nixosOf
                  "vaultwarden"
                  {
                    host = "v.example.com";
                    runtime = "native";
                  }
              )
            ];
            services.vaultwarden.enable = lib.mkForce false;
            boot.isContainer = true;
            system.stateVersion = "24.05";
          }).config.systemd.services
            ? vaultwarden
        )
        "with its service turned off, no vaultwarden unit is left behind (its directory and data move are the service's)"
      )
    ];

  # Uptime Kuma from the catalog: natively from its NixOS module, on
  # Kubernetes from its official image, the same way; its admin account made
  # at its first start (its setup page never open to others), with the
  # generated password, on both sides.
  catalog-uptime-kuma =
    let
      kube = mkTestLab (
        lib.recursiveUpdate variants.catalog-k8s { overrides.apps.uptime-kuma.runtime = "kubernetes"; }
      );
      deployment = object kube "uptime-kuma" "Deployment" "uptime-kuma";
      pod = deployment.spec.template.spec;
      container = lib.head pod.containers;
      envOf = c: lib.listToAttrs (map (e: lib.nameValuePair e.name (e.value or null)) c.env);
      env = envOf container;
      init = lib.findFirst (c: c.name == "admin") null pod.initContainers;
      noPrivileges = {
        allowPrivilegeEscalation = false;
        capabilities.drop = [ "ALL" ];
      };
      # Natively, without Kubernetes.
      m = master labs.catalog;
      svc = m.systemd.services.uptime-kuma.serviceConfig;
      step = lib.findFirst (lib.hasInfix "uptime-kuma-admin") null (lib.toList svc.ExecStartPre);
    in
    expect "catalog-uptime-kuma" [
      (is
        (
          container.image == (import ../../lib/images.nix { inherit lib; }).images.uptime-kuma
          && lib.hasPrefix "docker.io/louislam/uptime-kuma:" container.image
          && !(kube.nixidyEnv.config.nixlab.nativeApps ? uptime-kuma)
          && !(lib.any (i: lib.hasPrefix "uptime-kuma" (i.name or "")) (master kube).services.k3s.images)
        )
        "on Kubernetes Uptime Kuma runs its official image, pinned (pins/default.nix), not a NixOS image built on the nodes"
      )
      (is
        (
          env == {
            HOST = "0.0.0.0";
            PORT = "3001";
            UPTIME_KUMA_DB_TYPE = "sqlite";
            DATA_DIR = "/app/data/";
          }
          && envOf init == env
        )
        "its environment (and its init container's): its address and port, SQLite (no database setup page), its data in /app/data"
      )
      (is
        (
          pod.securityContext.runAsUser == 1000
          && !pod.enableServiceLinks
          && pod.securityContext.runAsNonRoot
          && pod.securityContext.fsGroup == 1000
          &&
            pod.securityContext.sysctls == [
              {
                name = "net.ipv4.ping_group_range";
                value = "1000 1000";
              }
            ]
          &&
            container.securityContext == {
              allowPrivilegeEscalation = false;
              capabilities = {
                drop = [ "ALL" ];
                add = [ "NET_RAW" ];
              };
            }
          && init.securityContext == noPrivileges
          &&
            container.ports == [
              {
                name = "http";
                containerPort = 3001;
              }
            ]
          && !(pod.hostNetwork or false)
        )
        "as its unprivileged user (uid 1000, no privilege escalation, no capability held: NET_RAW only left in the bounding set, for the image's ping to start), pinging through ICMP sockets, on 3001, reached through its Service only"
      )
      (is (
        lib.elem {
          name = "uptime-kuma-app-data";
          mountPath = "/app/data";
        } container.volumeMounts
        &&
          (object kube "uptime-kuma" "PersistentVolumeClaim" "uptime-kuma-app-data")
          .spec.resources.requests.storage == "2Gi"
      ) "its data: the volume app-data, /var/lib/uptime-kuma natively and /app/data in its image, 2Gi")
      (is
        (
          init.image == container.image
          &&
            lib.sort (a: b: a < b) (map (v: v.name) init.volumeMounts) == [
              "secret-admin-account"
              "uptime-kuma-app-data"
            ]
          && lib.all (v: lib.any (p: p.name == v.name) pod.volumes) init.volumeMounts
          && lib.elem {
            name = "secret-admin-account";
            mountPath = "/nixlab/secrets/admin-account";
            readOnly = true;
          } init.volumeMounts
          && lib.hasInfix "ADMIN_PASSWORD_FILE=/nixlab/secrets/admin-account/password" (lib.last init.command)
          && lib.hasInfix "HOST=127.0.0.1 UPTIME_KUMA_HOST=127.0.0.1 node server/server.js &" (
            lib.last init.command
          )
          && lib.hasInfix ''.emit("setup", "admin", password'' (lib.last init.command)
          && lib.last (map (c: c.name) pod.initContainers) == "admin"
        )
        "on Kubernetes its admin account is made by an init container (after the handover's): Uptime Kuma on localhost only, the account \"admin\" with the generated password from its Secret"
      )
      (is
        (
          step != null
          && svc.LoadCredential == [ "admin-password:/run/secrets/nixlab-uptime-kuma-admin-account-password" ]
          && svc.TimeoutStartSec == "15min"
          && m.services.uptime-kuma.settings.UPTIME_KUMA_DB_TYPE == "sqlite"
          && m.sops.secrets ? nixlab-uptime-kuma-admin-account-password
          && !(m.users.users ? uptime-kuma)
          && svc.DynamicUser
        )
        "natively the same step runs before its unit starts, the password read with LoadCredential from sops-nix's copy; it keeps nixpkgs' DynamicUser (no static user)"
      )
      (is (
        kube.nixidyEnv.config.nixlab.secrets.values.uptime_kuma_admin_account_password.source == {
          generate = "hex";
          length = 24;
        }
      ) "its admin password is a generated value: nixlab secrets get uptime_kuma_admin_account_password")
    ];

  # Nextcloud from the catalog: its entry, its NixOS configuration, its
  # units in its NixOS image on Kubernetes, and natively with backups.
  catalog-nextcloud =
    let
      inherit
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        })
        catalog
        oci
        ;
      c = catalog;
      e = c.entries.nextcloud;
      ssoOverrides = variants.sso.overrides;
      # The settings the image is built with (catalog.nix), with SSO.
      inherit
        (lib.findFirst (a: a.name == "nextcloud") null
          (import ../../modules/apps/catalog.nix {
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
      native = master nativeNextcloudLab;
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
          c.nativePathsOf "nextcloud" plain == {
            "/var/lib/nextcloud" = "50Gi";
            "/var/lib/postgresql" = "10Gi";
            "/var/lib/nextcloud-dumps" = "10Gi";
          }
          && (c.nativePathsOf "nextcloud" (plain // { dataSize = "1Ti"; }))."/var/lib/nextcloud" == "1Ti"
          &&
            lib.attrNames (lib.filterAttrs (_: v: !v.backup) (c.volumesOf "nextcloud" plain)) == [
              "var-lib-postgresql"
            ]
        )
        "its state: files, database and dumps (dataSize sizes the files); the live database isn't backed up"
      )
      (is
        (
          nc.database.createLocally
          && nc.config.dbtype == "pgsql"
          && nc.configureRedis
          && withSso.services.redis.servers.nextcloud.save == [ ]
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
        "its NixOS configuration: PostgreSQL and Redis inside, its admin password from its generated secret (in its pod), HTTPS behind the gateway's pods, on its port"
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
          before "nextcloud-setup" "nextcloud-admin-password"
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
        "its units: the admin password kept the secret's after the setup, an hourly dump with its database's id, a restore from it before the setup into a database that's empty or not the dumps' own, Nextcloud's cron"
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
          && lib.any (e: e.exposure == "vpn" && lib.elem "nextcloud.yourdomain.example.com" e.hosts) (
            lib.attrValues lab.nixidyEnv.config.nixlab.gateway.exposures
          )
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

  # A catalog entry's own secrets (its `secrets`), on both runtimes, with
  # Nextcloud's admin password: a generated value in a Secret of its own,
  # mounted in its NixOS image's pod on Kubernetes, sops-nix's copy on its
  # node natively, and the file the entry reads where it runs.
  catalog-entry-secrets =
    let
      inherit
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        })
        catalog
        oci
        ;
      c = catalog;
      lab = mkTestLab { inherit (variants.sso) overrides; };
      cfg = lab.nixidyEnv.config;
      deployment = object lab "nextcloud" "Deployment" "nextcloud";
      pod = deployment.spec.template.spec;
      container = lib.head pod.containers;
      # The settings its NixOS image is built with.
      inherit
        (lib.findFirst (a: a.name == "nextcloud") null
          (import ../../modules/apps/catalog.nix {
            inherit lib;
            userVars = typedVars (lib.recursiveUpdate baseVars variants.sso.overrides);
          }).kubernetesApps
        )
        settings
        ;
      image =
        (oci.system {
          inherit pkgs;
          nixos = c.imageNixosOf "nextcloud" settings;
        }).config;
      units = image.systemd.services;
      unit = units.nextcloud-admin-password;
      # Natively, next to k3s.
      native = master nativeNextcloudLab;
      sopsName = "nixlab-nextcloud-admin-account-password";
      nativeFile = "/run/secrets/${sopsName}";
    in
    expect "catalog-entry-secrets" [
      (is
        (
          c.secrets.of "nextcloud" == {
            admin-account.password.generate = 24;
          }
          && c.secrets.secretName "nextcloud" "admin-account" == "nextcloud-admin-account"
          && c.secrets.valueName "my-app" "api-keys" "read-only" == "my_app_api_keys_read_only"
          &&
            c.secrets.keysOf "myapp" "creds" {
              token = "myapp_token";
              seed.generate = 16;
            } == {
              token.name = "myapp_token";
              seed = {
                generate = 16;
                name = "myapp_creds_seed";
              };
            }
        )
        "an entry's secret is the Secret <app>-<secret>, each key the value <app>_<secret>_<key> (generated, or one you name)"
      )
      (is
        (
          cfg.nixlab.secrets.values.nextcloud_admin_account_password == {
            source = {
              generate = "hex";
              length = 24;
            };
            uses = [
              {
                file = "nextcloud/nextcloud-admin-account";
                key = "password";
              }
            ];
          }
          && lib.any (
            s: s.namespace == "nextcloud" && s.secretName == "nextcloud-admin-account"
          ) cfg.nixlab.secrets.declared
          && cfg.nixlab.secrets.errors == [ ]
        )
        "Nextcloud's admin password is a declared, generated value (nixlab secrets get nextcloud_admin_account_password), alone in its own file (CI generates new files)"
      )
      (is
        (
          lib.any (
            v:
            v.name == "secret-admin-account"
            && v.secret.secretName == "nextcloud-admin-account"
            && v.secret.defaultMode == 256
          ) pod.volumes
          && lib.any (
            m: m.name == "secret-admin-account" && m.mountPath == "/nixlab/secrets/admin-account" && m.readOnly
          ) container.volumeMounts
          && settings.secretFiles == { admin-account.password = "/nixlab/secrets/admin-account/password"; }
          &&
            image.systemd.services.nextcloud-admin-password.serviceConfig.LoadCredential
            == "admin-password:/nixlab/secrets/admin-account/password"
        )
        "on Kubernetes: the Secret mounted in its NixOS image's pod (root's only), and the file the entry gets is there"
      )
      (is
        (
          native.sops.secrets ? ${sopsName}
          && native.sops.secrets.${sopsName}.key == "stringData/password"
          && lib.hasSuffix "/nextcloud/nextcloud-admin-account.yaml" (
            toString native.sops.secrets.${sopsName}.sopsFile
          )
          && native.sops.secrets.${sopsName}.path == nativeFile
          && native.sops.secrets.${sopsName}.mode == "0400"
          && lib.elem native.sops.secrets.${sopsName}.owner [
            null
            "root"
          ]
          && native.sops.secrets.${sopsName}.restartUnits == [ "phpfpm-nextcloud.service" ]
          &&
            native.systemd.services.nextcloud-admin-password.serviceConfig.LoadCredential
            == "admin-password:${nativeFile}"
        )
        "natively: sops-nix puts the key on its node (root's, a new value restarts the app), and the file the entry gets is that"
      )
      (is
        (
          unit.serviceConfig.LoadCredential == "admin-password:/nixlab/secrets/admin-account/password"
          && unit.serviceConfig.User == "nextcloud"
          && lib.elem "nextcloud-setup.service" unit.after
          && lib.elem "phpfpm-nextcloud.service" unit.before
          && lib.hasInfix "user:add --password-from-env --display-name=admin admin" unit.script
          && lib.hasInfix "group:adduser admin admin" unit.script
          && lib.hasInfix "user:resetpassword --password-from-env admin" unit.script
          && lib.hasInfix "OC_PASS=\"$(<\"$CREDENTIALS_DIRECTORY/admin-password\")\"" unit.script
          && lib.hasInfix "nextcloud-admin-password-check.php" unit.script
          && !(lib.elem "nextcloud-setup.service" (unit.requiredBy or [ ]))
          && !(lib.any (u: lib.hasInfix "/dev/urandom" (u.script or "")) (lib.attrValues units))
          && !(lib.hasInfix "set -x" unit.script)
        )
        "Nextcloud: the install no longer makes an admin at all, so after setup this creates it (and puts it in the admin group) from the secret; an admin password that isn't the secret's (an install from before) is set from it too, through the environment, never logged"
      )
    ];
}
