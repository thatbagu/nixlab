# A nightly pg_dump of a PostgreSQL database onto a volume of its own, which
# is what gets backed up: a dump restores cleanly, while a copy of the live
# database's files is only crash-consistent (and on storage that can't
# clone, k3s' local-path, not even that). Nextcloud's database
# (modules/k8s/platform/core/backups.nix) and nixlab.database
# (lib/apps/database.nix) use it; nixlab-restore-nextcloud-db and
# nixlab-restore-db restore from it.
# Returns { pvc; cronJob; }.
{
  name, # the CronJob's
  namespace,
  claim, # the dumps' volume
  storageClass,
  size,
  schedule,
  image, # Postgres: the server's version or newer (pg_dump's rule)
  host, # the database's Service
  user,
  database,
  passwordSecret, # the Secret with the user's password
  passwordKey ? "password",
  prefix, # dump files: /dumps/<prefix>-<time>.dump
  kept ? 7, # dumps kept on the volume (older ones live in the backups)
  labels ? { },
}:

let
  # Restricted-profile security context for the job's container.
  restricted = {
    allowPrivilegeEscalation = false;
    capabilities.drop = [ "ALL" ];
  };
in
{
  pvc = {
    apiVersion = "v1";
    kind = "PersistentVolumeClaim";
    metadata = {
      name = claim;
      inherit namespace;
    };
    spec = {
      accessModes = [ "ReadWriteOnce" ];
      storageClassName = storageClass;
      resources.requests.storage = size;
    };
  };

  cronJob = {
    apiVersion = "batch/v1";
    kind = "CronJob";
    metadata = {
      inherit name namespace;
    }
    // (if labels == { } then { } else { inherit labels; });
    spec = {
      inherit schedule;
      concurrencyPolicy = "Forbid";
      successfulJobsHistoryLimit = 1;
      failedJobsHistoryLimit = 3;
      jobTemplate.spec = {
        backoffLimit = 2;
        activeDeadlineSeconds = 3600;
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
              inherit image;
              securityContext = restricted;
              env = [
                {
                  name = "PGHOST";
                  value = host;
                }
                {
                  name = "PGUSER";
                  value = user;
                }
                {
                  name = "PGDATABASE";
                  value = database;
                }
                {
                  name = "PGPASSWORD";
                  valueFrom.secretKeyRef = {
                    name = passwordSecret;
                    key = passwordKey;
                  };
                }
              ];
              command = [
                "/bin/sh"
                "-ec"
              ];
              args = [
                ''
                  f="/dumps/${prefix}-$(date -u +%Y%m%dT%H%M%SZ).dump"
                  pg_dump --format=custom --file="$f.partial"
                  # A dump that can't be listed is broken; don't keep it.
                  pg_restore --list "$f.partial" > /dev/null
                  mv "$f.partial" "$f"
                  echo "wrote $f ($(du -h "$f" | cut -f1))"
                  ls -1t /dumps/${prefix}-*.dump | tail -n +${toString (kept + 1)} | xargs -r rm -f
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
              persistentVolumeClaim.claimName = claim;
            }
          ];
        };
      };
    };
  };
}
