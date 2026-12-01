# Apps from a Compose file, on Kubernetes and natively.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  variants,
}:

{
  # An app from a Compose file.
  compose-app =
    let
      lab = labs.compose-app;
      objs = lab.nixidyEnv.config.applications.shop.objects;
      of = kind: lib.filter (o: o.kind == kind) objs;
      pod = (lib.head (of "Deployment")).spec.template.spec;
      c = n: lib.findFirst (x: x.name == n) null pod.containers;
      # Names, read-only volumes, a user's volumes, environment values.
      edge = mkTestLab {
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.composeApp {
              name = "shop";
              file = ../compose/edge-cases.yml;
            }
          )
        ];
      };
      edgeObjs = edge.nixidyEnv.config.applications.shop.objects;
      edgePod = (lib.findFirst (o: o.kind == "Deployment") null edgeObjs).spec.template.spec;
      edgeClaims = map (o: o.metadata.name) (lib.filter (o: o.kind == "PersistentVolumeClaim") edgeObjs);
      edgeSide = lib.findFirst (c: lib.hasPrefix "db-backup-" c.name) null edgePod.containers;
      refused =
        f:
        !(builtins.tryEval
          (mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.composeApp {
                  name = "x";
                  file = f;
                }
              )
            ];
          }).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "compose-app" [
      (is (
        (c "shop").image == "docker.io/library/nginx:1.29"
        && (lib.head (c "shop").ports).containerPort == 80
      ) "the service with ports is the app, on its container port")
      (is (
        (c "shop").args == [
          "nginx"
          "-g"
          "daemon off;"
        ]
      ) "its command becomes the container's arguments, split like a shell (quotes kept together)")
      (is (
        lib.elem {
          name = "DB_HOST";
          value = "db";
        } (c "shop").env
        && lib.elem {
          name = "DB_PORT";
          value = "5432";
        } (c "shop").env
      ) "its environment")
      (is (
        (c "db").image == "docker.io/library/postgres:17"
        && lib.elem {
          name = "POSTGRES_PASSWORD";
          value = "example";
        } (c "db").env
      ) "the other service runs next to it (list-style environment too)")
      (is (
        pod.hostAliases == [
          {
            ip = "127.0.0.1";
            hostnames = [
              "db"
              "web"
            ];
          }
        ]
      ) "services reach each other by name")
      (is (
        lib.sort (a: b: a < b) (map (p: p.metadata.name) (of "PersistentVolumeClaim")) == [
          "shop-dbdata"
          "shop-uploads"
        ]
        &&
          (lib.findFirst (p: p.metadata.name == "shop-dbdata") null (of "PersistentVolumeClaim"))
          .spec.resources.requests.storage == "5Gi"
      ) "named volumes become volumes, sized by volumeSizes")
      (is (
        lib.elem {
          name = "shop-dbdata";
          mountPath = "/var/lib/postgresql/data";
        } (c "db").volumeMounts
        && lib.elem {
          name = "shop-uploads";
          mountPath = "/var/www/uploads";
        } (c "shop").volumeMounts
      ) "each mounted where its service has it")
      (is (
        lib.length (lib.filter (v: v.namespace == "shop") lab.nixidyEnv.config.nixlab.backupVolumes) == 2
      ) "both volumes are backed up")
      (is (
        lib.elem "shop.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.hosts
        && of "HTTPRoute" != [ ]
      ) "it gets a route")
      (is (refused ../compose/bind-mount.yml) "a bind mount is refused")
      (is (refused ../compose/privileged.yml) "a Compose key nixlab can't carry over (privileged) is refused, not dropped")
      (is (
        let
          ex = mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.composeApp {
                  name = "shop";
                  file = ../compose/extras.yml;
                  node = "tmaster";
                }
              )
            ];
          };
          p =
            (lib.findFirst (o: o.kind == "Deployment") null ex.nixidyEnv.config.applications.shop.objects)
            .spec.template.spec;
          cx = n: lib.findFirst (x: x.name == n) null p.containers;
        in
        (cx "shop").workingDir == "/srv"
        && (cx "shop").securityContext.runAsUser == 101
        && (cx "shop").securityContext.runAsGroup == 101
        &&
          (cx "shop").securityContext.capabilities == {
            add = [ "NET_BIND_SERVICE" ];
            drop = [ "ALL" ];
          }
        &&
          (cx "cache").securityContext == {
            allowPrivilegeEscalation = false;
            runAsUser = 999;
            capabilities.add = [ "SYS_RESOURCE" ];
          }
        && lib.elem {
          ip = "192.168.1.50";
          hostnames = [ "printer.lan" ];
        } p.hostAliases
        && lib.elem {
          name = "tmp-web-0";
          emptyDir = {
            medium = "Memory";
            sizeLimit = "64Mi";
          };
        } p.volumes
        && lib.elem {
          name = "tmp-web-0";
          mountPath = "/var/cache/nginx";
        } (cx "shop").volumeMounts
        && lib.elem {
          name = "tmp-cache-0";
          mountPath = "/tmp";
        } (cx "cache").volumeMounts
        && lib.any (v: (v.hostPath.path or null) == "/dev/ttyUSB0") p.volumes
      ) "user, working_dir, cap_add/cap_drop, extra_hosts, tmpfs (in memory) and devices carry over")
      (is
        (
          let
            names = import ../../lib/names.nix { inherit lib; };
            valid = n: names.isDnsLabel n && builtins.stringLength n <= 63;
          in
          lib.all valid (edgeClaims ++ map (v: v.name) edgePod.volumes ++ map (c: c.name) edgePod.containers)
          && lib.elem "shop-shared" edgeClaims
          && lib.any (lib.hasPrefix "shop-postgres-data-") edgeClaims
          && lib.all (
            c: lib.all (m: lib.any (v: v.name == m.name) edgePod.volumes) c.volumeMounts
          ) edgePod.containers
          && edgeSide != null
          && !(lib.any (h: lib.elem "db_backup" h.hostnames) edgePod.hostAliases)
        )
        "Compose names Kubernetes can't take (postgres_data, db_backup) become valid ones, still matching; valid ones stay as they are"
      )
      (is
        (
          let
            mount = c: path: lib.findFirst (m: m.mountPath == path) null c.volumeMounts;
            web = lib.head edgePod.containers;
          in
          (mount web "/srv/shared").readOnly
          && !((mount web "/var/lib/data") ? readOnly)
          && (mount edgeSide "/shared").readOnly
          && !((mount edgeSide "/data") ? readOnly)
          && edgePod.securityContext.fsGroup == 1001
          && edgePod.securityContext.fsGroupChangePolicy == "OnRootMismatch"
          && edgePod.securityContext.seccompProfile.type == "RuntimeDefault"
          &&
            ((lib.findFirst (o: o.kind == "Deployment") null
              (mkTestLab {
                extraAppModules = [
                  (
                    { nixlab, ... }:
                    nixlab.composeApp {
                      name = "shop";
                      file = ../compose/edge-cases.yml;
                      pod.securityContext.fsGroup = null;
                    }
                  )
                ];
              }).nixidyEnv.config.applications.shop.objects
            ).spec.template.spec.securityContext.fsGroup or null
            ) == null
        )
        "read-only volumes are mounted read-only; a user's volumes are its group's (fsGroup, unless set to null)"
      )
      (is
        (
          let
            envOf = c: lib.listToAttrs (map (e: lib.nameValuePair e.name e.value) c.env);
          in
          envOf (lib.head edgePod.containers) == {
            ENABLED = "true";
            DISABLED = "false";
            RATIO = "0.5";
            COUNT = "3";
          }
          && envOf edgeSide == { FROM_LIST = "a=b"; }
        )
        "environment values: booleans as true/false, floats as written; FOO alone or FOO: null left unset, not empty"
      )
      (is
        (
          let
            ex = mkTestLab {
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.composeApp {
                    name = "shop";
                    file = ../compose/interpolation/docker-compose.yml;
                    env.FROM_APP = "app";
                  }
                )
              ];
            };
            cx =
              lib.head
                (lib.findFirst (o: o.kind == "Deployment") null ex.nixidyEnv.config.applications.shop.objects)
                .spec.template.spec.containers;
            env = lib.listToAttrs (map (e: lib.nameValuePair e.name e.value) cx.env);
          in
          cx.image == "docker.io/library/nginx:1.29"
          &&
            cx.args == [
              "sh"
              "-c"
              "echo $HOME hi fallback  replaced"
            ]
          && env.FROM_ENV == "app"
          && env.ALT == "set"
          && env.QUOTED == "a # b"
          && env.COMMENTED == "value"
          && refused ../compose/interpolation/unset.yml
          && refused ../compose/interpolation/required.yml
        )
        "variables are interpolated as Compose does ($$, defaults, .env, the app's env), an unset one without a default refused"
      )
    ];

  # The same Compose file natively: Podman containers sharing a network.
  compose-native =
    let
      lab = labs.compose-native;
      m = master lab;
      cs = m.virtualisation.oci-containers.containers;
      dirs = map (d: d.directory or d) m.environment.persistence."/persist".directories;
      objs = lab.nixidyEnv.config.applications.shop.objects;
      refused =
        !(builtins.tryEval
          (mkTestLab (
            lib.recursiveUpdate variants.compose-native {
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.composeApp {
                    name = "x";
                    file = ../compose/bind-mount.yml;
                    runtime = "native";
                    node = "tmaster";
                  }
                )
              ];
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "compose-native" [
      (is (
        cs.shop.image == "docker.io/library/nginx:1.29" && cs.shop.ports == [ "8080:80" ]
      ) "the routed service is the app, on the node's side of its ports entry")
      (is (
        cs.shop.cmd == [
          "nginx"
          "-g"
          "daemon off;"
        ]
        && !(cs.shop ? entrypoint && cs.shop.entrypoint != null)
      ) "its command: arguments to the image's entrypoint")
      (is (
        cs.shop.environment.DB_HOST == "db" && cs.shop-db.environment.POSTGRES_PASSWORD == "example"
      ) "each service's environment")
      (is (
        cs.shop-db.image == "docker.io/library/postgres:17"
        && cs.shop-db.extraOptions == [ "--network=container:shop" ]
        && cs.shop-db.dependsOn == [ "shop" ]
      ) "the other service runs in the app container's network, after it")
      (is (
        lib.elem "--add-host=db:127.0.0.1" cs.shop.extraOptions
        && lib.elem "--add-host=web:127.0.0.1" cs.shop.extraOptions
      ) "services reach each other by name")
      (is (
        lib.elem "/var/lib/nixlab/shop/uploads:/var/www/uploads" cs.shop.volumes
        && lib.elem "/var/lib/nixlab/shop/dbdata:/var/lib/postgresql/data" cs.shop-db.volumes
      ) "named volumes are directories on the node, mounted where each service has them")
      (is (
        lib.all (d: lib.elem d dirs) [
          "/var/lib/nixlab/shop/uploads"
          "/var/lib/nixlab/shop/dbdata"
        ]
        && lib.all (d: lib.hasInfix d m.systemd.services.nixlab-backup-shop.script) [
          "/var/lib/nixlab/shop/uploads|shop-shop-uploads"
          "/var/lib/nixlab/shop/dbdata|shop-shop-dbdata"
        ]
      ) "kept across reboots and backed up")
      (is (
        m.systemd.services.podman-shop-db.partOf == [ "podman-shop.service" ]
      ) "it restarts with the app container")
      (is (
        lib.any (o: o.kind == "HTTPRoute") objs
        && !(lib.any (o: o.kind == "Deployment") objs)
        && (lib.head (lib.findFirst (o: o.kind == "EndpointSlice") null objs).ports).port == 8080
      ) "routed to the node, no pods")
      (is refused "a bind mount is refused natively too")
      (is (
        let
          ex = master (
            mkTestLab (
              lib.recursiveUpdate variants.compose-native {
                extraAppModules = [
                  (
                    { nixlab, ... }:
                    nixlab.composeApp {
                      name = "shop";
                      file = ../compose/extras.yml;
                      runtime = "native";
                      node = "tmaster";
                    }
                  )
                ];
              }
            )
          );
          xs = ex.virtualisation.oci-containers.containers;
        in
        lib.all (o: lib.elem o xs.shop.extraOptions) [
          "--user=101:101"
          "--workdir=/srv"
          "--cap-add=NET_BIND_SERVICE"
          "--cap-drop=ALL"
          "--tmpfs=/var/cache/nginx:size=64m"
          "--add-host=printer.lan:192.168.1.50"
        ]
        && xs.shop.devices == [ "/dev/ttyUSB0" ]
        &&
          xs.shop-cache.extraOptions == [
            "--network=container:shop"
            "--user=999"
            "--cap-add=SYS_RESOURCE"
            "--tmpfs=/tmp"
          ]
      ) "natively the same keys become Podman options (devices: the app container's)")
      (is (
        let
          xs =
            (master (
              mkTestLab (
                lib.recursiveUpdate variants.compose-native {
                  extraAppModules = [
                    (
                      { nixlab, ... }:
                      nixlab.composeApp {
                        name = "shop";
                        file = ../compose/edge-cases.yml;
                        runtime = "native";
                        node = "tmaster";
                      }
                    )
                  ];
                }
              )
            )).virtualisation.oci-containers.containers;
        in
        lib.elem "/var/lib/nixlab/shop/shared:/srv/shared:ro" xs.shop.volumes
        && lib.elem "/var/lib/nixlab/shop/postgres_data:/var/lib/data" xs.shop.volumes
        && lib.elem "/var/lib/nixlab/shop/shared:/shared:ro" xs.shop-db_backup.volumes
        && xs.shop.environment.ENABLED == "true"
        && !(xs.shop.environment ? UNSET)
      ) "natively too: read-only volumes, and environment values (names stay Podman's)")
      (is (
        !(builtins.tryEval
          (mkTestLab (
            lib.recursiveUpdate variants.compose-native {
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.composeApp {
                    name = "x";
                    file = ../compose/docker-compose.yml;
                    runtime = "native";
                    node = "tmaster";
                    vpnEgress.provider = "mullvad";
                  }
                )
              ];
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "webApp settings it can't carry natively (vpnEgress) are refused")
    ];

}
