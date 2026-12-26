# Native apps (Podman or a NixOS module on a node): the platform's side and the
# node's, their settings and their data on the NAS.
{
  expect,
  hostRefused,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  refused,
  variants,
}:

{
  # Native apps: the platform's side (route to the node) and the node's.
  native-apps =
    let
      lab = labs.native-apps;
      m = master lab;
      backupOf = lib.mapAttrs (n: _: m.systemd.services."nixlab-backup-${n}".script) {
        whoami = null;
        kuma = null;
      };
      obj =
        app: kind: lib.findFirst (o: o.kind == kind) null lab.nixidyEnv.config.applications.${app}.objects;
      slice = obj "whoami" "EndpointSlice";
      refusedWith =
        changes:
        refused (
          lib.recursiveUpdate { overrides.nodes.tmaster.address = "192.168.1.10"; } {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.app (
                  {
                    name = "x";
                    port = 8080;
                    image = "x";
                    runtime = "native";
                    node = "tmaster";
                  }
                  // changes
                )
              )
            ];
          }
        );
    in
    expect "native-apps" [
      (is
        (
          let
            # The shared backup credentials, as `nixlab secrets` sees them.
            credsOf =
              l:
              lib.filter (s: s.file == "_shared/backup-credentials") l.nixidyEnv.config.nixlab.secrets.declared;
            noKube = mkTestLab {
              overrides = variants.native-apps.overrides // {
                kubernetes.enable = false;
              };
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.app {
                    name = "web";
                    port = 8080;
                    image = "x";
                    volumes.data = {
                      size = "1Gi";
                      native = "/data";
                    };
                    runtime = "native";
                    node = "tmaster";
                  }
                )
              ];
            };
            # (Next to the Kubernetes volumes' copies of it, here.)
            creds = lib.filter (s: s.nodeOnly) (credsOf lab);
          in
          lib.length creds == 1
          &&
            lib.sort lib.lessThan (lib.head creds).keys == [
              "AWS_ACCESS_KEY_ID"
              "AWS_SECRET_ACCESS_KEY"
              "RESTIC_PASSWORD"
            ]
          && lib.elem {
            file = "_shared/backup-credentials";
            key = "RESTIC_PASSWORD";
          } lab.nixidyEnv.config.nixlab.secrets.values.backup_restic_password.uses
          && !lib.any (
            o: o.metadata.name == "nixlab-shared"
          ) lab.nixidyEnv.config.applications.nixlab-secrets.objects
          && map (s: s.nodeOnly) (credsOf noKube) == [ true ]
          && (master noKube).systemd.services ? nixlab-backup-web
          && credsOf labs.default == [ ]
        )
        "native apps' backups: nixlab secrets sync makes the shared credentials the nodes read (no cluster Secret) (DEBUG: creds_count=${
          toString (
            lib.length (
              lib.filter (s: s.nodeOnly) (
                lib.filter (s: s.file == "_shared/backup-credentials") lab.nixidyEnv.config.nixlab.secrets.declared
              )
            )
          )
        })"
      )
      (is (
        !(obj "whoami" "Service").spec ? selector
        &&
          lib.head slice.endpoints == {
            addresses = [ "192.168.1.10" ];
            conditions.ready = true;
          }
        && (lib.head slice.ports).port == 8080
      ) "the gateway reaches it at the node's address and port")
      (is (
        (lib.head (lib.head (obj "whoami" "HTTPRoute").spec.rules).backendRefs).name == "whoami"
        && lib.elem "whoami.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.hosts
      ) "it gets a route, a listener and a certificate")
      (is (
        obj "whoami" "Deployment" == null && obj "k8sapp" "Deployment" != null
      ) "native: no pods; Kubernetes: as webApp")
      (is
        (
          let
            guarded = mkTestLab {
              overrides = {
                nodes.tmaster.address = "192.168.1.10";
                auth.allowedEmails = [ "alice@example.com" ];
              };
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.app {
                    name = "x";
                    port = 8080;
                    image = "x";
                    runtime = "native";
                    node = "tmaster";
                    auth = true;
                  }
                )
              ];
            };
            route = object guarded "x" "HTTPRoute" "x";
          in
          lib.any (f: (f.extensionRef.name or null) == "nixlab-auth") (lib.head route.spec.rules).filters
          && object guarded "x" "Middleware" "nixlab-auth" != null
          && guarded.nixidyEnv.config.applications ? oauth2-proxy
        )
        "auth = true on a native app next to Kubernetes: its route goes through the login, as a Kubernetes app's"
      )
      (is
        (
          lib.hasInfix "meta l4proto tcp ct status dnat ct direction original ct original proto-dst { 8080 } jump restrict" m.networking.nftables.tables.nixlab-native.content
          && lib.hasInfix "ip saddr 192.168.1.10 return" m.networking.nftables.tables.nixlab-native.content
          && lib.hasInfix "ip6 saddr ::1 return\n  drop\n" m.networking.nftables.tables.nixlab-native.content
        )
        "a container app's published port is kept to the lab's own machines (Podman forwards it past the input rules)"
      )
      (is
        (
          lib.hasInfix "ip saddr { 192.168.1.10 } tcp dport 3001 accept" m.networking.firewall.extraInputRules
          && !lib.hasInfix "dport 8080" m.networking.firewall.extraInputRules
        )
        "a NixOS-module app's port takes the nodes' addresses (the gateway on another node comes masqueraded as it), not the LAN"
      )
      (is (
        m.virtualisation.oci-containers.containers.whoami.image == "docker.io/traefik/whoami:v1.11.0"
        && m.virtualisation.oci-containers.containers.whoami.ports == [ "8080:8080" ]
        &&
          m.virtualisation.oci-containers.containers.whoami.volumes == [ "/var/lib/nixlab/whoami/data:/data" ]
      ) "a container app runs under Podman on its node")
      (is (
        m.virtualisation.oci-containers.containers.whoami.environmentFiles
        == [ m.sops.templates."native-whoami.env".path ]
        && lib.hasInfix "API_KEY=" m.sops.templates."native-whoami.env".content
      ) "its Secrets reach the container (an env file from sops)")
      (is (
        m.virtualisation.oci-containers.containers.whoami.entrypoint == "/whoami"
        &&
          m.virtualisation.oci-containers.containers.whoami.cmd == [
            "--port"
            "8080"
          ]
      ) "its command becomes the container's entrypoint and arguments")
      (is m.services.uptime-kuma.enable "a NixOS-module app runs from its module")
      (is (lib.all
        (d: lib.elem d (map (x: x.directory or x) m.environment.persistence."/persist".directories))
        [
          "/var/lib/nixlab/whoami/data"
          "/var/lib/private/uptime-kuma"
        ]
      ) "its data is kept across reboots (DynamicUser services: /var/lib/private)")
      (is (
        m.sops.secrets.native-whoami-API_KEY.key == "stringData/api-key"
        && lib.hasSuffix "myapp/myapp-credentials.yaml" (
          toString m.sops.secrets.native-whoami-API_KEY.sopsFile
        )
      ) "its Secret comes from the same secrets/k8s file")
      (is
        (
          lib.hasInfix "/var/lib/nixlab/whoami/data|myapp-whoami-data" backupOf.whoami
          && lib.hasInfix "r=s3:https://r2.example.com/homelab-backup/longhorn/volsync/$repo" backupOf.whoami
          && lib.hasInfix "/var/lib/private/uptime-kuma|kuma-kuma-var-lib-uptime-kuma" backupOf.kuma
        )
        "backed up to the same S3 target as Kubernetes apps' volumes, one repository per path: its volume's on Kubernetes"
      )
      (is (lib.hasInfix "forget --prune --keep-within 7d --keep-daily 7" backupOf.whoami) "its backups are kept as retain says, within included")
      (is (
        m.systemd.timers.nixlab-backup-whoami.timerConfig.OnCalendar == "*-*-* 2:15:00 UTC"
      ) "on backups.apps.schedule, in UTC as on Kubernetes")
      (is (
        lib.hasInfix "units=(podman-whoami.service)" backupOf.whoami
        && lib.hasInfix "systemctl stop" backupOf.whoami
        && lib.hasInfix "units=(uptime-kuma.service)" backupOf.kuma
        && lib.hasInfix "systemctl start --no-block" backupOf.kuma
      ) "the app stops while it's backed up (its files at rest), and starts again after")
      (is (
        let
          c =
            (import ../../lib {
              inherit lib;
              inherit (import ../nixlab-deps.nix { inherit lib; }) handover interfaces;
            }).cron.toCalendar
              "test";
          refused = cron: !(builtins.tryEval (c cron)).success;
        in
        c "15 2 * * *" == "*-*-* 2:15:00 UTC"
        && c "0 3 * * 0" == "Sun *-*-* 3:0:00 UTC"
        && c "30 1 * * 1-5" == "Mon..Fri *-*-* 1:30:00 UTC"
        && c "0 4 * * 0-5" == "Sun,Mon..Fri *-*-* 4:0:00 UTC"
        && c "0 4 * * 0-7" == "Sun,Mon..Sun *-*-* 4:0:00 UTC"
        && c "0 4 * * 5-7" == "Fri..Sun *-*-* 4:0:00 UTC"
        && refused "0 4 * * 5-1"
        && c "0 */6 * * *" == "*-*-* 0/6:0:00 UTC"
        && c "*/15 * * * *" == "*-*-* *:0/15:00 UTC"
        && c "0 1,13 * * *" == "*-*-* 1,13:0:00 UTC"
        && refused "0 2 1 * *"
        && refused "@daily"
        && refused "0 2-4 * * *"
      ) "a backup cron becomes a systemd calendar, or is refused (not silently daily)")
      (is
        (
          (import ../../lib/build/apps-data.nix {
            inherit lib pkgs;
            inherit (lab.nixidyEnv) config;
          }).native.kuma.nativeDirs."/var/lib/uptime-kuma" == "/var/lib/private/uptime-kuma"
        )
        "the render's app data knows where a DynamicUser app's state is kept on its node (as the node persists it)"
      )
      (is (
        !((master labs.default).virtualisation.oci-containers.containers ? whoami)
      ) "nothing native without native apps")
      (is (
        lib.hasInfix "uptime-kuma.service" (master labs.native-apps-monitored)
        .systemd.services.nixlab-native-apps-metrics.script
        && lib.hasInfix "podman-whoami.service" (master labs.native-apps-monitored)
        .systemd.services.nixlab-native-apps-metrics.script
      ) "monitored: its unit's state goes to node-exporter")
      (is (refusedWith { node = "nope"; }) "an unknown node is refused")
      (is (refusedWith { runtime = "nativ"; }) "an unknown runtime is refused")
    ];

  # Natively, webApp's settings carry over or are refused by name, never
  # dropped: resources, runAsUser, hostAliases, args as Podman options,
  # responseHeaders on the gateway (Kubernetes' and Caddy).
  native-settings =
    let
      app =
        extra:
        { nixlab, ... }:
        nixlab.app (
          {
            name = "web";
            port = 8080;
            image = "docker.io/traefik/whoami:v1.11.0";
            volumes.data = {
              size = "1Gi";
              native = "/data";
            };
            runtime = "native";
            node = "tmaster";
            resources = {
              limits = {
                memory = "512Mi";
                cpu = "500m";
              };
              requests.memory = "64Mi";
            };
            runAsUser = 1000;
            hostAliases = [
              {
                ip = "10.0.0.1";
                hostnames = [ "db.lan" ];
              }
            ];
            args = [
              "--port"
              "8080"
            ];
            responseHeaders."X-Frame-Options" = "DENY";
          }
          // extra
        );
      lab = mkTestLab {
        overrides.nodes.tmaster.address = "192.168.1.10";
        extraAppModules = [ (app { }) ];
      };
      c = (master lab).virtualisation.oci-containers.containers.web;
      route = object lab "web" "HTTPRoute" "web";
      noKube = mkTestLab {
        overrides = {
          kubernetes.enable = false;
          nodes.tmaster.address = "192.168.1.10";
        };
        extraAppModules = [ (app { }) ];
      };
      vhost = (master noKube).services.caddy.virtualHosts."web.yourdomain.example.com".extraConfig;
      nativeSettings = import ../../lib/apps/native-settings.nix { inherit lib; };
      errorsOf =
        args: container:
        (nativeSettings {
          who = "nixlab.app x";
          inherit args container;
          own = [ "name" ];
        }).errors;
      refusedWith =
        changes:
        refused {
          overrides.nodes.tmaster.address = "192.168.1.10";
          extraAppModules = [ (app changes) ];
        };
    in
    expect "native-settings" [
      (is (lib.all (o: lib.elem o c.extraOptions) [
        "--memory=536870912"
        "--memory-reservation=67108864"
        "--cpus=0.500"
        "--user=1000:1000"
        "--add-host=db.lan:10.0.0.1"
      ]) "resources, runAsUser and hostAliases become Podman options: ${builtins.toJSON c.extraOptions}")
      (is (
        c.cmd == [
          "--port"
          "8080"
        ]
      ) "args reach the container (the image's entrypoint stays)")
      (is (lib.elem "d /var/lib/nixlab/web/data 0750 1000 1000 -" (master lab).systemd.tmpfiles.rules) "with runAsUser, its data is its user's")
      (is (lib.elem {
        type = "ResponseHeaderModifier";
        responseHeaderModifier.set = [
          {
            name = "X-Frame-Options";
            value = "DENY";
          }
        ];
      } (lib.head route.spec.rules).filters) "responseHeaders: on its route, as a webApp's")
      (is (lib.hasInfix ''X-Frame-Options "DENY"'' vhost) "responseHeaders without Kubernetes: Caddy sets them")
      (is (
        lib.any (lib.hasInfix "vpnEgress isn't available natively") (
          errorsOf {
            vpnEgress.provider = "mullvad";
          } true
        )
        && lib.any (lib.hasInfix "nixlab.app x (runtime = \"native\"): tpyo: unknown setting") (
          errorsOf {
            tpyo = 1;
          } true
        )
        && lib.any (lib.hasInfix "resources is for a container") (
          errorsOf {
            resources.limits.memory = "1Gi";
          } false
        )
        &&
          errorsOf {
            replicas = 1;
            serviceAccountToken = false;
            responseHeaders.A = "b";
            routeRules = [ { } ];
          } true == [ ]
      ) "the error names the app and the setting (and what to do instead)")
      (is (refusedWith {
        vpnEgress.provider = "mullvad";
      }) "vpnEgress is refused natively (its traffic would go out directly)")
      (is (refusedWith { sidecars = [ { name = "x"; } ]; }) "sidecars are refused natively")
      (is (refusedWith { replicas = 2; }) "replicas other than 1 are refused natively")
      (is (refusedWith { tpyo = 1; }) "a typo is refused natively, as on Kubernetes")
      (is (refusedWith {
        image = null;
        nixos.services.uptime-kuma.enable = true;
      }) "container settings with a NixOS module are refused (set them in the module)")
      (is (refusedWith { resources.limits.memory = "1.5Gi"; }) "a quantity Podman can't take is refused")
    ];
  native-settings-caddy =
    pkgs.runCommand "native-settings-caddy" { nativeBuildInputs = [ pkgs.caddy ]; }
      ''
        export HOME=$TMPDIR
        caddy adapt --config ${pkgs.writeText "Caddyfile" "web.yourdomain.example.com {\n${
          (master (mkTestLab {
            overrides = {
              kubernetes.enable = false;
              nodes.tmaster.address = "192.168.1.10";
            };
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.app {
                  name = "web";
                  port = 8080;
                  image = "x";
                  runtime = "native";
                  node = "tmaster";
                  responseHeaders."X-Frame-Options" = "DENY";
                }
              )
            ];
          })).services.caddy.virtualHosts."web.yourdomain.example.com".extraConfig
        }\n}\n"} --adapter caddyfile > adapted.json
        grep -q '"X-Frame-Options":\["DENY"\]' adapted.json || { cat adapted.json; exit 1; }
        grep -q '"deferred":true' adapted.json || { echo "not deferred: the app's own header would win"; exit 1; }
        touch $out
      '';

  # A NixOS-module app's env and secretEnv reach its systemd service.
  native-module-env =
    let
      lab = mkTestLab {
        overrides.nodes.tmaster.address = "192.168.1.10";
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.app {
              name = "kuma";
              port = 3001;
              volumes.var-lib-uptime-kuma = {
                size = "1Gi";
                native = "/var/lib/uptime-kuma";
              };
              nixos.services.uptime-kuma.enable = true;
              env = {
                NIXLAB_TEST = "yes";
                NIXLAB_ON = true;
                NIXLAB_OFF = false;
                NIXLAB_RATIO = 0.5;
                NIXLAB_GONE = null;
              };
              secretEnv.API_KEY = {
                secret = "myapp-credentials";
                key = "api-key";
              };
              runtime = "native";
              node = "tmaster";
            }
          )
        ];
      };
      m = master lab;
      svc = m.systemd.services.uptime-kuma;
    in
    expect "native-module-env" [
      (is (svc.environment.NIXLAB_TEST == "yes") "env: on the app's service (the one with its state)")
      (is (
        svc.environment.NIXLAB_ON == "true"
        && svc.environment.NIXLAB_OFF == "false"
        && svc.environment.NIXLAB_RATIO == "0.5"
        && !(svc.environment ? NIXLAB_GONE)
      ) "env values: booleans as true/false, floats as written, null left out")
      (is (
        lib.elem m.sops.templates."native-kuma.env".path (lib.toList svc.serviceConfig.EnvironmentFile)
        && lib.hasInfix "API_KEY=" m.sops.templates."native-kuma.env".content
      ) "secretEnv: its sops env file, on the same service")
      (is (
        let
          bad = mkTestLab {
            overrides.nodes.tmaster.address = "192.168.1.10";
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.app {
                  name = "other";
                  port = 3001;
                  nixos.services.uptime-kuma.enable = true;
                  env.X = "y";
                  runtime = "native";
                  node = "tmaster";
                }
              )
            ];
          };
        in
        hostRefused (master bad)
      ) "when its service can't be told (no service named like the app, no state), env is refused")
    ];

  # A native app's data on the NAS: mounted on its node, served by the NAS.
  native-nas =
    let
      lab = labs.native-nas;
      m = master lab;
      w = lab.nixosConfigurations.tworker.config;
      refusedWith = changes: refused (lib.recursiveUpdate variants.native-nas { overrides = changes; });
    in
    expect "native-nas" [
      (is (lib.any (
        mt:
        mt.where == "/var/lib/nixlab/notes/data"
        && mt.what == "192.168.1.10:/tank/apps/notes/data"
        && mt.type == "nfs"
      ) w.systemd.mounts) "on its node, the data is an NFS mount from the NAS")
      (is (
        w.systemd.services.podman-notes.unitConfig.RequiresMountsFor == [ "/var/lib/nixlab/notes/data" ]
      ) "the app starts once its data is mounted")
      (is (
        !(lib.elem "/var/lib/nixlab/notes/data" (
          map (d: d.directory or d) w.environment.persistence."/persist".directories
        ))
        && !(w.systemd.services ? nixlab-backup-notes)
      ) "no local copy or restic job: the NAS keeps it (with its snapshots)")
      (is (
        lib.hasInfix "/tank/apps/notes 192.168.1.10(rw,sync,no_subtree_check,no_root_squash) 192.168.1.11(rw" m.services.nfs.server.exports
        && m.services.nfs.server.enable
      ) "the NAS exports it to the nodes only (any node: the app can move)")
      (is (
        lib.hasInfix "zfs create tank/apps/notes" m.systemd.services.nixlab-nas-pool.script
        && lib.hasInfix "/tank/apps/notes/data" m.systemd.services.nixlab-nas-pool.script
      ) "a dataset per app on the NAS")
      (is (
        lib.any (
          mt: mt.where == "/var/lib/nixlab/shop/dbdata" && mt.what == "192.168.1.10:/tank/apps/shop/dbdata"
        ) m.systemd.mounts
        && lib.hasInfix "/tank/apps/shop/dbdata" m.systemd.services.nixlab-nas-pool.script
      ) "a Compose app's named volumes are on the NAS too (mounted, and made there)")
      (is (refusedWith { nas.enable = false; }) "stateOn = nas without the NAS is refused")
      (is (refusedWith { nodes.tmaster.address = null; }) "stateOn = nas needs the NAS node's address")
    ];

}
