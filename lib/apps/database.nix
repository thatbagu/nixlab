# A PostgreSQL database for an app: one pod with its volume, a Service at
# <name>.<namespace>.svc:5432, and a generated
# password in the Secret <name>, key password (`nix run .#secrets -- sync`
# makes it); the user and database are `username` and `database`. Use it
# from your app with
#   secretEnv.DB_PASSWORD = { secret = "<name>"; key = "password"; };
# e.g. { nixlab, ... }: nixlab.database { name = "myapp-db"; namespace = "myapp"; }
# With backups on, a nightly pg_dump (backups.dumpSchedule) lands on the
# volume <name>-dumps, which is what's backed up, not the live database's
# files: a dump restores cleanly, while a copy of the live files is only
# crash-consistent (and on storage that can't clone, k3s' local-path, not
# even that). nixlab restore-db restores from it.
{
  lib,
  vars,
  isolate,
}:

let
  inherit (import ../images.nix { inherit lib; }) images;
in
{
  name,
  namespace ? name,
  database ? "app",
  username ? "app",
  storage ? "5Gi",
  image ? images.postgres,
  syncWave ? 3, # before the apps using it (4)
  allowFrom ? [ ], # apps (or namespaces) whose pods may connect to it, besides its own (isolation.nix)
  isolation ? true, # false: every pod in the cluster may connect to its namespace
}:
let
  labels = {
    "app.kubernetes.io/name" = name;
  };
  claim = "${name}-data";
  dumps = vars.backups.enable || vars.backups.apps.enable;
in
{
  # Its nightly dump, with backups on (next to it).
  applications."${name}-dump" = lib.mkIf dumps {
    inherit namespace;
    syncWave = syncWave + 1;
    yamls = map builtins.toJSON [
      {
        apiVersion = "v1";
        kind = "PersistentVolumeClaim";
        metadata = {
          name = "${name}-dumps";
          inherit namespace;
        };
        spec = {
          accessModes = [ "ReadWriteOnce" ];
          storageClassName = vars.storageClass;
          resources.requests.storage = storage;
        };
      }
      {
        apiVersion = "batch/v1";
        kind = "CronJob";
        metadata = {
          name = "${name}-dump";
          inherit namespace;
          # nixlab restore-db and restore-all find the databases by it.
          labels."nixlab/database" = name;
        };
        spec = {
          schedule = vars.backups.dumpSchedule;
          concurrencyPolicy = "Forbid";
          successfulJobsHistoryLimit = 1;
          failedJobsHistoryLimit = 3;
          jobTemplate.spec = {
            backoffLimit = 2;
            activeDeadlineSeconds = 3600;
            # Kept 3 days after it finished (a failed run's logs, over a
            # weekend), then deleted, if the history limits above haven't
            # already.
            ttlSecondsAfterFinished = 3 * 86400;
            template.spec = {
              restartPolicy = "OnFailure";
              securityContext = {
                runAsNonRoot = true;
                runAsUser = 70; # postgres in the alpine image
                runAsGroup = 70;
                fsGroup = 70;
                seccompProfile.type = "RuntimeDefault";
              };
              containers = [
                {
                  name = "dump";
                  # (pg_dump needs the server's version or newer: the same image.)
                  inherit image;
                  securityContext = {
                    allowPrivilegeEscalation = false;
                    capabilities.drop = [ "ALL" ];
                  };
                  env = [
                    {
                      name = "PGHOST";
                      value = name;
                    }
                    {
                      name = "PGUSER";
                      value = username;
                    }
                    {
                      name = "PGDATABASE";
                      value = database;
                    }
                    {
                      name = "PGPASSWORD";
                      valueFrom.secretKeyRef = {
                        inherit name;
                        key = "password";
                      };
                    }
                  ];
                  command = [
                    "/bin/sh"
                    "-ec"
                  ];
                  # Dumps: /dumps/<database>-<time>.dump, the last 7 kept on
                  # the volume (older ones live in the backups).
                  args = [
                    ''
                      f="/dumps/${database}-$(date -u +%Y%m%dT%H%M%SZ).dump"
                      pg_dump --format=custom --file="$f.partial"
                      # A dump that can't be listed is broken; don't keep it.
                      pg_restore --list "$f.partial" > /dev/null
                      mv "$f.partial" "$f"
                      echo "wrote $f ($(du -h "$f" | cut -f1))"
                      ls -1t /dumps/${database}-*.dump | tail -n +8 | xargs -r rm -f
                      rm -f /dumps/*.partial
                    ''
                  ];
                  resources = {
                    requests = {
                      cpu = "50m";
                      memory = "64Mi";
                    };
                    limits.memory = "512Mi";
                  };
                  volumeMounts = [
                    {
                      name = "dumps";
                      mountPath = "/dumps";
                    }
                  ];
                }
              ];
              volumes = [
                {
                  name = "dumps";
                  persistentVolumeClaim.claimName = "${name}-dumps";
                }
              ];
            };
          };
        };
      }
    ];
  };
  applications.${name} = {
    inherit namespace syncWave;
    yamls =
      map builtins.toJSON [
        {
          apiVersion = "v1";
          kind = "PersistentVolumeClaim";
          metadata = {
            name = claim;
            inherit namespace labels;
          };
          spec = {
            accessModes = [ "ReadWriteOnce" ];
            storageClassName = vars.storageClass;
            resources.requests.storage = storage;
          };
        }
        {
          apiVersion = "apps/v1";
          kind = "StatefulSet";
          metadata = { inherit name namespace labels; };
          spec = {
            serviceName = name;
            replicas = 1;
            selector.matchLabels = labels;
            template = {
              metadata = { inherit labels; };
              spec = {
                automountServiceAccountToken = false;
                securityContext = {
                  runAsUser = 70;
                  runAsGroup = 70;
                  fsGroup = 70;
                  runAsNonRoot = true;
                };
                containers = [
                  {
                    name = "postgres";
                    inherit image;
                    securityContext.allowPrivilegeEscalation = false;
                    env = [
                      {
                        name = "POSTGRES_DB";
                        value = database;
                      }
                      {
                        name = "POSTGRES_USER";
                        value = username;
                      }
                      {
                        name = "POSTGRES_PASSWORD";
                        valueFrom.secretKeyRef = {
                          inherit name;
                          key = "password";
                        };
                      }
                      {
                        name = "PGDATA";
                        value = "/var/lib/postgresql/data/pgdata";
                      }
                    ];
                    ports = [
                      {
                        name = "postgres";
                        containerPort = 5432;
                      }
                    ];
                    readinessProbe.exec.command = [
                      "pg_isready"
                      "-U"
                      username
                      "-d"
                      database
                    ];
                    volumeMounts = [
                      {
                        name = "data";
                        mountPath = "/var/lib/postgresql/data";
                      }
                    ];
                    resources = {
                      requests = {
                        cpu = "50m";
                        memory = "128Mi";
                      };
                      limits.memory = "512Mi";
                    };
                  }
                ];
                volumes = [
                  {
                    name = "data";
                    persistentVolumeClaim.claimName = claim;
                  }
                ];
              };
            };
          };
        }
        {
          apiVersion = "v1";
          kind = "Service";
          metadata = { inherit name namespace labels; };
          spec = {
            selector = labels;
            ports = [
              {
                name = "postgres";
                port = 5432;
                targetPort = "postgres";
              }
            ];
          };
        }
      ]
      # Who may connect to it: its namespace's pods, allowFrom (isolation.nix).
      ++ map builtins.toJSON (
        isolate.policies {
          inherit
            name
            namespace
            isolation
            allowFrom
            ;
          scraped = false;
        }
      );
  };
  nixlab.isolation = isolate.entry {
    inherit
      name
      namespace
      isolation
      allowFrom
      ;
  };
  # Its password, generated; username and database, literal. (Postgres
  # reads it only when it creates the database.)
  nixlab.appSecrets.${name} = {
    inherit namespace;
    keys.password = {
      generate = 32;
      database = "kubectl -n ${namespace} exec statefulset/${name} -- psql -U ${username} -d ${database} -c \"ALTER USER ${username} PASSWORD '<new password>'\"";
    };
  };
  # Its dumps, not its live files.
  nixlab.backupVolumes = lib.optional dumps {
    inherit namespace;
    claim = "${name}-dumps";
  };
}
