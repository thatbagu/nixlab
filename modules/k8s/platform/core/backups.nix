{
  lib,
  vars,
  nixlab,
  ...
}:

# Backups (see vars.nix "BACKUPS"):
# - Longhorn backs up every volume to vars.backups.target on a schedule
# - optionally, an NFS backup store is copied to S3 every night (off-site)
let
  inherit (nixlab) images;
  b = vars.backups;
  longhornNs = vars.namespaces.longhorn;

  rcloneImage = images.rclone;

  # Restricted-profile security context for the job containers.
  restricted = {
    allowPrivilegeEscalation = false;
    capabilities.drop = [ "ALL" ];
  };

  # Longhorn's backup target. "default" is the target every volume uses;
  # Longhorn creates it empty, this fills it in.
  backupTarget = {
    apiVersion = "longhorn.io/v1beta2";
    kind = "BackupTarget";
    metadata = {
      name = "default";
      namespace = longhornNs;
    };
    spec = {
      backupTargetURL = b.target;
      credentialSecret = if b.isS3 then "backup-s3" else "";
      pollInterval = "5m0s";
    };
  };

  # Every volume is in the "default" group unless it has its own recurring
  # job labels, so this covers all of them, including future ones.
  recurringBackup = {
    apiVersion = "longhorn.io/v1beta2";
    kind = "RecurringJob";
    metadata = {
      name = "backup-daily";
      namespace = longhornNs;
    };
    spec = {
      task = "backup";
      cron = b.schedule;
      inherit (b) retain;
      concurrency = 1;
      groups = [ "default" ];
      labels = { };
    };
  };

  # Off-site copy of an NFS backup store to S3. rclone mirrors the store, so
  # deletions done by Longhorn's retention are mirrored too; enable bucket
  # versioning / object lock if you want protection from that. With
  # backups.appendOnly it only adds and updates (rclone copy): its key needs
  # no delete rights, and the master mirrors the deletions with its own
  # (nixos/cluster/backup-safety.nix). With backups.immutable.days, each
  # object it uploads is locked that long (Object Lock, GOVERNANCE mode).
  offsite = b.offsiteParsed;
  offsiteCronJob = {
    apiVersion = "batch/v1";
    kind = "CronJob";
    metadata = {
      name = "backup-offsite-copy";
      namespace = longhornNs;
    };
    spec = {
      inherit (b.offsite) schedule;
      concurrencyPolicy = "Forbid";
      successfulJobsHistoryLimit = 1;
      failedJobsHistoryLimit = 3;
      jobTemplate.spec = {
        backoffLimit = 2;
        # Kept 3 days after it finished (a failed run's logs, over a
        # weekend), then deleted, if the history limits above haven't
        # already.
        ttlSecondsAfterFinished = 3 * 86400;
        # Only what changed since the last copy is uploaded (a night's
        # backups: well under an hour on a home uplink); a run still going
        # after 12 hours is stopped, and the next one carries on from what
        # it uploaded (rclone skips what's there). A big first copy may
        # take a few runs.
        activeDeadlineSeconds = 12 * 3600;
        template.spec = {
          restartPolicy = "OnFailure";
          securityContext.seccompProfile.type = "RuntimeDefault";
          containers = [
            {
              name = "rclone";
              image = rcloneImage;
              securityContext = restricted // {
                readOnlyRootFilesystem = true;
              };
              env = [
                {
                  name = "RCLONE_CONFIG_OFFSITE_TYPE";
                  value = "s3";
                }
                {
                  name = "RCLONE_CONFIG_OFFSITE_PROVIDER";
                  value = if b.offsite.s3Endpoint == "" then "AWS" else "Other";
                }
                {
                  name = "RCLONE_CONFIG_OFFSITE_REGION";
                  value = builtins.elemAt offsite 1;
                }
                {
                  name = "RCLONE_CONFIG_OFFSITE_ENDPOINT";
                  value = b.offsite.s3Endpoint;
                }
                {
                  name = "RCLONE_CONFIG_OFFSITE_ACCESS_KEY_ID";
                  valueFrom.secretKeyRef = {
                    name = "backup-s3";
                    key = "AWS_ACCESS_KEY_ID";
                  };
                }
                {
                  name = "RCLONE_CONFIG_OFFSITE_SECRET_ACCESS_KEY";
                  valueFrom.secretKeyRef = {
                    name = "backup-s3";
                    key = "AWS_SECRET_ACCESS_KEY";
                  };
                }
                {
                  name = "RCLONE_CONFIG_DIR";
                  value = "/tmp";
                }
                {
                  name = "RCLONE_CACHE_DIR";
                  value = "/tmp/cache";
                }
              ]
              ++ lib.optionals (b.immutable.days > 0) [
                {
                  name = "RCLONE_S3_OBJECT_LOCK_MODE";
                  value = "GOVERNANCE";
                }
                {
                  name = "RCLONE_S3_OBJECT_LOCK_RETAIN_UNTIL_DATE";
                  value = "${toString b.immutable.days}d";
                }
              ];
              args = [
                (if b.appendOnly then "copy" else "sync")
                "/store"
                "offsite:${builtins.elemAt offsite 0}/${builtins.elemAt offsite 2}"
                "--fast-list"
                # (rclone's defaults, said here: a connection gives up
                # after 1 minute, a transfer idle for 5.)
                "--contimeout=1m"
                "--timeout=5m"
                "--transfers=4"
                "--stats=1m"
                "--stats-one-line"
                "-v"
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
                  name = "store";
                  mountPath = "/store";
                  readOnly = true;
                }
                {
                  name = "tmp";
                  mountPath = "/tmp";
                }
              ];
            }
          ];
          volumes = [
            {
              name = "store";
              nfs = {
                server = b.nfsServer;
                path = b.nfsPath;
                readOnly = true;
              };
            }
            {
              name = "tmp";
              emptyDir = { };
            }
          ];
        };
      };
    };
  };
in
{
  # vars is a module argument: the module's attribute names can't depend on
  # it (that recurses), so the checks sit in a value, not around the set.
  config = lib.mkMerge [
    { docs.services.backups.summary = "Longhorn's volume backups, to S3 or NFS, nightly."; }
    (lib.mkIf b.enable {
      applications.backups = {
        namespace = longhornNs;
        # After Longhorn (wave 0) and before the apps whose volumes it covers.
        syncWave = 1;
        yamls =
          assert lib.assertMsg (b.errors == [ ]) (lib.concatStringsSep "\n" b.errors);
          map builtins.toJSON (
            [
              backupTarget
              recurringBackup
            ]
            ++ lib.optional b.offsite.enable offsiteCronJob
          );
      };
    })
  ];
}
