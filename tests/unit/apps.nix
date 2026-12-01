# App types and their settings: sidecars, charts, databases, host devices.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
}:

{
  # nixlab.webApp with a sidecar container sharing its volume.
  web-app-sidecars =
    let
      lab = mkTestLab {
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.webApp {
              name = "blog";
              image = "docker.io/library/nginx:1.29";
              port = 80;
              storage = {
                "/usr/share/nginx/html" = "1Gi";
                # Not a valid name as it is ("blog-app-.config").
                "/app/.config" = "1Gi";
              };
              env = {
                ON = true;
                OFF = false;
                RATIO = 0.5;
                PORT = 8080;
                GONE = null;
              };
              sidecars = [
                {
                  name = "sync";
                  image = "docker.io/library/alpine:3.22";
                  command = [
                    "sleep"
                    "infinity"
                  ];
                  volumeMounts = [
                    {
                      name = "blog-usr-share-nginx-html";
                      mountPath = "/data";
                    }
                  ];
                }
              ];
            }
          )
        ];
      };
      pod =
        (lib.findFirst (o: o.kind == "Deployment") null lab.nixidyEnv.config.applications.blog.objects)
        .spec.template.spec;
      # An app that talks to the Kubernetes API.
      withToken =
        (lib.findFirst (o: o.kind == "Deployment") null
          (mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.webApp {
                  name = "operator";
                  image = "docker.io/traefik/whoami:v1.11.0";
                  port = 80;
                  serviceAccountToken = true;
                }
              )
            ];
          }).nixidyEnv.config.applications.operator.objects
        ).spec.template.spec;
    in
    expect "web-app-sidecars" [
      (is (
        map (c: c.name) pod.containers == [
          "blog"
          "sync"
        ]
      ) "the app's container, then the sidecar, in one pod")
      (is (
        lib.any (v: v.name == "blog-usr-share-nginx-html") pod.volumes
        &&
          (lib.elemAt pod.containers 1).volumeMounts == [
            {
              name = "blog-usr-share-nginx-html";
              mountPath = "/data";
            }
          ]
      ) "the sidecar mounts the app's volume")
      (is (
        !pod.automountServiceAccountToken
        && !(lib.head pod.containers).securityContext.allowPrivilegeEscalation
      ) "no Kubernetes API token in the pod unless asked, and no privilege escalation")
      (is (
        let
          names = import ../../lib/names.nix { inherit lib; };
          claims = map (v: v.persistentVolumeClaim.claimName) (
            lib.filter (v: v ? persistentVolumeClaim) pod.volumes
          );
        in
        lib.length claims == 2
        && lib.elem "blog-usr-share-nginx-html" claims
        && lib.any (lib.hasPrefix "blog-app-config-") claims
        && lib.all names.isDnsLabel claims
        && lib.all (m: lib.elem m.name claims) (lib.head pod.containers).volumeMounts
      ) "each storage path's volume has a valid name (a valid one as before)")
      (is (
        lib.listToAttrs (map (e: lib.nameValuePair e.name e.value) (lib.head pod.containers).env) == {
          ON = "true";
          OFF = "false";
          RATIO = "0.5";
          PORT = "8080";
        }
      ) "env values: booleans as true/false, floats as written, null left out")
      (is withToken.automountServiceAccountToken "an app that talks to the Kubernetes API can have the token (serviceAccountToken = true)")
    ];

  # nixlab.chartApp: a chart, routed and backed up like a webApp.
  chart-app =
    let
      lab = mkTestLab {
        extraAppModules = [
          (
            { nixlab, charts, ... }:
            nixlab.chartApp {
              name = "lb";
              chart = charts.metallb.metallb;
              host = "lb.yourdomain.example.com";
              service = "lb-web";
              port = 8080;
              backupClaims = [ "data" ];
            }
          )
        ];
      };
      app = lab.nixidyEnv.config.applications.lb;
      route = lib.findFirst (o: o.kind == "HTTPRoute") null app.objects;
    in
    expect "chart-app" [
      (is (
        app.helm.releases ? lb && lib.any (o: o.kind == "Deployment") app.objects
      ) "the chart is rendered")
      (is (
        lib.head (lib.head route.spec.rules).backendRefs == {
          name = "lb-web";
          port = 8080;
        }
        && route.spec.hostnames == [ "lb.yourdomain.example.com" ]
      ) "routed at its host to the chart's Service")
      (is (lib.elem "lb.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.hosts) "the gateway gets a listener (and certificate) for it")
      (is (lib.elem {
        namespace = "lb";
        claim = "data";
      } lab.nixidyEnv.config.nixlab.backupVolumes) "its volume is backed up")
    ];

  # nixlab.database: Postgres with a generated password, backed up.
  database =
    let
      # As the docs show it: with its app, in one file.
      dbApp = {
        extraAppModules = [
          (
            { lib, nixlab, ... }:
            lib.mkMerge [
              (nixlab.database {
                name = "myapp-db";
                namespace = "myapp";
              })
              (nixlab.webApp {
                name = "myapp";
                image = "docker.io/traefik/whoami:v1.11.0";
                port = 80;
                secretEnv.DB_PASSWORD = {
                  secret = "myapp-db";
                  key = "password";
                };
              })
            ]
          )
        ];
      };
      lab = mkTestLab dbApp;
      # With per-app backups on Longhorn, and on local storage.
      backedUp =
        overrides:
        mkTestLab (
          dbApp
          // {
            overrides = lib.recursiveUpdate {
              backups = {
                target = "s3://homelab-backup@auto/longhorn";
                s3Endpoint = "https://r2.example.com";
                apps.enable = true;
              };
            } overrides;
          }
        );
      withBackups = backedUp { };
      localBackups = backedUp { longhorn.enable = false; };
      dumpApp = withBackups.nixidyEnv.config.applications.myapp-db-dump;
      dumpJob = lib.findFirst (o: o.kind == "CronJob") null dumpApp.objects;
      sources =
        l:
        map (o: o.metadata.name) (
          lib.filter (
            o: o.kind == "ReplicationSource" && o.metadata.namespace == "myapp"
          ) l.nixidyEnv.config.applications.app-backups.objects
        );
      app = lab.nixidyEnv.config.applications.myapp-db;
      sts = lib.findFirst (o: o.kind == "StatefulSet") null app.objects;
      secret = lib.findFirst (
        s: s.secretName == "myapp-db"
      ) null lab.nixidyEnv.config.nixlab.secrets.declared;
    in
    expect "database" [
      (is (
        sts != null
        && lib.any (o: o.kind == "Service") app.objects
        && lib.any (o: o.kind == "PersistentVolumeClaim") app.objects
      ) "a StatefulSet with its volume and a Service")
      (is
        (
          secret != null
          && secret.keys == [ "password" ]
          && (
            let
              src = lab.nixidyEnv.config.nixlab.secrets.values.myapp_myapp-db_password.source;
            in
            removeAttrs src [ "database" ] == {
              generate = "hex";
              length = 32;
            }
            && lib.hasInfix "ALTER USER app PASSWORD" src.database
          )
        )
        "its password is a generated Secret (nix run .#secrets -- sync), which says how to change it in the database"
      )
      (is (
        !(lab.nixidyEnv.config.applications ? myapp-db-dump)
        && lab.nixidyEnv.config.nixlab.backupVolumes == [ ]
      ) "without backups: no dumps")
      (is (
        dumpJob.metadata.namespace == "myapp"
        && dumpJob.metadata.labels."nixlab/database" == "myapp-db"
        && dumpJob.spec.schedule == "30 1 * * *"
        &&
          (lib.head dumpJob.spec.jobTemplate.spec.template.spec.volumes).persistentVolumeClaim.claimName
          == "myapp-db-dumps"
        && lib.any (
          e: e.name == "PGHOST" && e.value == "myapp-db"
        ) (lib.head dumpJob.spec.jobTemplate.spec.template.spec.containers).env
        && lib.any (
          o: o.kind == "PersistentVolumeClaim" && o.metadata.name == "myapp-db-dumps"
        ) dumpApp.objects
      ) "with backups: a nightly pg_dump onto its own volume, myapp-db-dumps")
      (is (lib.all (l: lib.elem "myapp-db-dumps" (sources l) && !(lib.elem "myapp-db-data" (sources l))) [
        withBackups
        localBackups
      ]) "per-app backups take its dumps, not its live files (on Longhorn and on local storage)")
      (is (
        app.syncWave < lab.nixidyEnv.config.applications.myapp.syncWave
      ) "it comes before the app using it, both from one file")
      (is (
        !sts.spec.template.spec.automountServiceAccountToken
        && !(lib.head sts.spec.template.spec.containers).securityContext.allowPrivilegeEscalation
      ) "no Kubernetes API token in its pod, and no privilege escalation")
    ];

  # Host devices for apps (Zigbee sticks, serial adapters).
  devices =
    let
      lab = labs.devices;
      pod =
        (lib.findFirst (o: o.kind == "Deployment") null lab.nixidyEnv.config.applications.zigbee.objects)
        .spec.template.spec;
      c = lib.head pod.containers;
      refused =
        !(builtins.tryEval
          (mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.webApp {
                  name = "x";
                  image = "x";
                  port = 1;
                  devices = [ "/dev/ttyUSB0" ];
                }
              )
            ];
          }).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "devices" [
      (is (
        pod.nodeSelector == { "kubernetes.io/hostname" = "tmaster"; } && !(pod ? affinity)
      ) "on Kubernetes, the pod runs on the device's node")
      (is (
        lib.elem {
          name = "dev-0";
          mountPath = "/dev/ttyUSB0";
        } c.volumeMounts
        && lib.elem {
          name = "dev-0";
          hostPath.path = "/dev/ttyUSB0";
        } pod.volumes
      ) "the device is mounted from the host")
      (is (c.securityContext == { privileged = true; }) "privileged (needed to use a host device)")
      (is (
        (master lab).virtualisation.oci-containers.containers.serial.devices == [ "/dev/ttyACM0" ]
      ) "natively, Podman gets the device")
      (is refused "devices without node are refused")
    ];

}
