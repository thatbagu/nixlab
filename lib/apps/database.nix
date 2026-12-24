# A PostgreSQL database for an app: one pod with its volume, a Service at
# <name>.<namespace>.svc:5432, and a generated
# password in the Secret <name>, key password (`nix run .#secrets -- sync`
# makes it); the user and database are `username` and `database`. The
# password is the Secret's at every start (an init container sets it in the
# database), and its pod and its apps' restart when the Secret changes
# (platform/core/secrets.nix): `nixlab secrets set` changes it. Use it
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

  # The role's password, set to the Secret's at every start (the pod's init
  # container): Postgres reads POSTGRES_PASSWORD only when it creates the
  # database, so a new one (`nixlab secrets set`, a regenerated file) would
  # otherwise lock its apps out. On a server of its own, before the real
  # one: on a socket in a private directory that it trusts (no network, no
  # password to log in with), logging no statements. The password goes from
  # its file ($PASSWORD_FILE) into psql's variable, on stdin: never on a
  # command line, in the environment or in a log. A new database (no
  # PG_VERSION yet) is left to the image, which creates it with the password.
  passwordScript = ''
    set -eu
    if [ ! -s "$PGDATA/PG_VERSION" ]; then
      echo "a new database: the image creates it with the Secret's password"
      exit 0
    fi
    [ -s "$PASSWORD_FILE" ] || { echo "no password in $PASSWORD_FILE" >&2; exit 1; }
    run=$(mktemp -d)
    printf 'local all all trust\n' > "$run/hba.conf"
    pg_ctl -D "$PGDATA" -w -t 600 -l "$run/log" \
      -o "-c listen_addresses= -c unix_socket_directories=$run -c hba_file=$run/hba.conf -c log_statement=none -c log_min_error_statement=panic" \
      start >/dev/null || { cat "$run/log" >&2; rm -rf "$run"; exit 1; }
    trap 'pg_ctl -D "$PGDATA" -m fast -w stop >/dev/null || cat "$run/log" >&2; rm -rf "$run"' EXIT
    psql -X -q -v ON_ERROR_STOP=1 -h "$run" -d postgres -v role="$PGUSER" <<'SQL'
    \set password `cat "$PASSWORD_FILE"`
    ALTER ROLE :"role" PASSWORD :'password';
    SQL
    echo "the role $PGUSER has the Secret's password"
  '';
  # Where its data is: its claim, and the data directory in it (its
  # PGDATA, the claim mounted at /var/lib/postgresql/data).
  layout = {
    claimOf = name: "${name}-data";
    pgdataIn = "pgdata";
  };
  database =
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
      # false: kept at rest, not served: only its data's claim (and its
      # Secret), no pod, no dumps of its own. A chart's own database while
      # its app runs natively (modules/apps/catalog.nix): the app's handover
      # reads it from the claim when the app comes back.
      serve ? true,
    }:
    let
      labels = {
        "app.kubernetes.io/name" = name;
      };
      claim = layout.claimOf name;
      pgdata = "/var/lib/postgresql/data/${layout.pgdataIn}";
      passwordDir = "/run/nixlab-database";
      dumps = serve && (vars.backups.enable || vars.backups.apps.enable);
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
                # A homelab database dumps in minutes, over the cluster's
                # network; a run still going after an hour is stopped (the
                # next night's run tries again).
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
                          # Connecting gives up after 30 s (libpq waits forever).
                          name = "PGCONNECT_TIMEOUT";
                          value = "30";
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
          map builtins.toJSON (
            [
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
            ]
            ++ lib.optionals serve [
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
                      # The password, the Secret's (passwordScript): Postgres only
                      # reads POSTGRES_PASSWORD when it creates the database.
                      initContainers = [
                        {
                          name = "password";
                          inherit image;
                          securityContext.allowPrivilegeEscalation = false;
                          env = [
                            {
                              name = "PGDATA";
                              value = pgdata;
                            }
                            {
                              name = "PGUSER";
                              value = username;
                            }
                            {
                              # Where it is, not what it is.
                              name = "PASSWORD_FILE";
                              value = "${passwordDir}/password";
                            }
                          ];
                          command = [
                            "/bin/sh"
                            "-c"
                            passwordScript
                          ];
                          volumeMounts = [
                            {
                              name = "data";
                              mountPath = "/var/lib/postgresql/data";
                            }
                            {
                              name = "password";
                              mountPath = passwordDir;
                              readOnly = true;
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
                              value = pgdata;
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
                        {
                          name = "password";
                          secret = {
                            secretName = name;
                            items = [
                              {
                                key = "password";
                                path = "password";
                              }
                            ];
                            # Readable by postgres (fsGroup 70), no one else.
                            defaultMode = 288; # 0440
                          };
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
          )
          # Who may connect to it: its namespace's pods, allowFrom (isolation.nix).
          ++ lib.optionals serve (
            map builtins.toJSON (
              isolate.policies {
                inherit
                  name
                  namespace
                  isolation
                  allowFrom
                  ;
                scraped = false;
              }
            )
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
      # Its password, generated; username and database, literal (username
      # also in the same Secret, key "username", not generated: a consumer
      # that can only read a database's credentials from one Secret, as a
      # Helm chart's own template sometimes does, reads both there). A new
      # password applies itself (the init container, at the restart it
      # causes).
      nixlab.appSecrets.${name} = {
        inherit namespace;
        keys = {
          password.generate = 32;
          username.literal = username;
        };
      };
      # Its dumps, not its live files.
      nixlab.backupVolumes = lib.optionalAttrs dumps {
        "${namespace}/${name}-dumps" = {
          inherit namespace;
          claim = "${name}-dumps";
        };
      };
    };
in
{
  inherit layout;
  __functor = _: database;
}
