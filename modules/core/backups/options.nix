# Backups, as vars.nix sees it: declared here, not in
# modules/vars/options.nix (which only imports this file through its own
# `imports`), so this aspect's settings stay in one folder
# (docs/architecture-direction.md, "One folder per feature"). A section
# (like every other multi-setting option in options.nix): takes only the
# settings below, any other one is a mistake, not silently ignored.
#
# cleanup.volumes and cleanup.backups stay in modules/vars/options.nix:
# what a removed app leaves behind (its volumes too, not only its
# backups), not this aspect's placement - the same reasoning that kept
# wireguardUsers out of modules/core/vpn/options.nix.
{ lib, ... }:

let
  inherit (lib) mkOption types;

  enable =
    description: default:
    mkOption {
      type = types.bool;
      inherit default description;
    };
  # A group that takes only the settings listed: any other one is a mistake
  # (with a "did you mean"), not silently ignored.
  section =
    description: options:
    mkOption {
      type = types.submodule { inherit options; };
      default = { };
      inherit description;
    };
  str =
    description: default:
    mkOption {
      type = types.str;
      inherit default description;
    };
  count =
    description: default:
    mkOption {
      type = types.ints.unsigned;
      inherit default description;
    };
in
{
  options.backups = section "Backups of the volumes (docs: Backups)." {
    enable = enable "Back up every Longhorn volume." false;
    target = str "Where Longhorn backs up to: s3://<bucket>@<region>/<path> or nfs://<host>:/<path>." "";
    s3Endpoint = str "An S3-compatible service's endpoint for the target (empty: AWS)." "";
    schedule = str "When Longhorn backs up (cron, in the nodes' time zone)." "0 2 * * *";
    retain = count "How many backups of each volume Longhorn keeps." 14;
    dumpSchedule = str "When databases are dumped (pg_dump) for the backup (cron, in the nodes' time zone)." "30 1 * * *";
    offsite = section "A copy of an nfs:// target's backups in S3." {
      enable = enable "Copy the backups off-site." false;
      target = str "Where to: s3://<bucket>@<region>/<path>." "";
      s3Endpoint = str "An S3-compatible service's endpoint for it (empty: AWS)." "";
      schedule = str "When (cron, in the nodes' time zone)." "0 5 * * *";
    };
    appendOnly = enable "The cluster's S3 keys can't delete backups: create backup_s3_* without delete rights (docs: Backups), and old backups are pruned from the master, with a second key (backup_prune_s3_*) the cluster never gets. Needs an nfs:// target if Longhorn backs up (it prunes its own backups)." false;
    immutable =
      section "Object Lock on the bucket (docs: Backups): you turn it on when you create the bucket."
        {
          days = count "How long each object version is locked (0: no Object Lock). The off-site copy sets it on what it uploads; for the rest it's the bucket's default retention." 0;
        };
    etcd =
      section
        "The control plane's snapshots (k3s' etcd) to the S3 target (or the off-site one), under <path>/etcd. Masters with etcd only (not profile = \"single\": SQLite)."
        {
          enable = enable "Take them when backups (or per-app backups) go to S3." true;
          schedule = str "When (cron, in the nodes' time zone)." "0 */6 * * *";
          retain = count "How many snapshots of each master the bucket keeps." 28;
        };
    maintenance =
      section
        "The master's backup maintenance: checks the repositories (restic check), counts what's off-site, and with appendOnly prunes."
        {
          schedule = str "When (systemd calendar, in the nodes' time zone): after the nightly backups and upgrades." "*-*-* 07:00:00";
        };
    apps =
      section
        "Per-app backups: each app's volumes on their own, with restic, to the S3 target (or the off-site one). Independent of Longhorn's (backups.enable), so they work on one machine too."
        {
          enable = enable "Back up each app's volumes." false;
          schedule = str "When (cron, UTC: unlike the others, not the nodes' time zone)." "15 2 * * *";
          retain = section "Which backups are kept." {
            within = str "Every backup of this last stretch (a restore as of an earlier one the same day needs it)." "7d";
            daily = count "The newest of each of this many days." 7;
            weekly = count "Of weeks." 4;
            monthly = count "Of months." 6;
          };
          volumes = mkOption {
            type = types.listOf (
              types.strMatching "[a-z0-9-]+/[a-z0-9.-]+"
              // {
                description = "<namespace>/<claim>";
              }
            );
            default = [ ];
            example = [ "media/jellyfin-config" ];
            description = "More volumes than the apps' own: <namespace>/<claim>.";
          };
        };
  };
}
