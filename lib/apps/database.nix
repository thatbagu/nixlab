# A PostgreSQL database for an app: one pod with its volume, a Service at
# <name>.<namespace>.svc:5432, and a generated
# password in the Secret <name>, key password (`nix run .#secrets -- sync`
# makes it); the user and database are `username` and `database`. Use it
# from your app with
#   secretEnv.DB_PASSWORD = { secret = "<name>"; key = "password"; };
# e.g. { nixlab, ... }: nixlab.database { name = "myapp-db"; namespace = "myapp"; }
# With backups on, a nightly pg_dump (backups.dumpSchedule) lands on the
# volume <name>-dumps, which is what's backed up, not the live database's
# files (lib/pg-dump.nix); nixlab restore-db restores from it.
{ lib, vars }:

{
  name,
  namespace ? name,
  database ? "app",
  username ? "app",
  storage ? "5Gi",
  image ? "docker.io/library/postgres:17.12-alpine@sha256:f9cf3e1f0066f0eb0c48707d864f0ac5941e9ff454a072077d97a4d278d07d73",
  syncWave ? 3, # before the apps using it (4)
}:
let
  labels = {
    "app.kubernetes.io/name" = name;
  };
  claim = "${name}-data";
  dumps = vars.backups.enable || vars.backups.apps.enable;
  dump = import ../pg-dump.nix {
    name = "${name}-dump";
    inherit namespace image database;
    claim = "${name}-dumps";
    inherit (vars) storageClass;
    size = storage;
    schedule = vars.backups.dumpSchedule;
    host = name;
    user = username;
    passwordSecret = name;
    prefix = database;
    # nixlab restore-db and restore-all find the databases by it.
    labels."nixlab/database" = name;
  };
in
{
  # Its nightly dump, with backups on (next to it, as Nextcloud's).
  applications."${name}-dump" = lib.mkIf dumps {
    inherit namespace;
    syncWave = syncWave + 1;
    yamls = map builtins.toJSON [
      dump.pvc
      dump.cronJob
    ];
  };
  applications.${name} = {
    inherit namespace syncWave;
    yamls = map builtins.toJSON [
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
    ];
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
