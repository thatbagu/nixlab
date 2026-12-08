# Scheduled jobs can't stall forever: each CronJob nixlab renders has a
# deadline sized to its work (with concurrencyPolicy Forbid, one hung run
# would hold every later one; the render checks refuse a CronJob without
# one), their network calls give up, and their native counterparts
# (systemd oneshots) time out too, as do the nodes' own timer jobs (a
# oneshot still running is never started again by its timer).
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  variants,
}:

let
  jobOf =
    lab: ns: name:
    (object lab ns "CronJob" name).spec.jobTemplate.spec;
  ddns = jobOf labs.default "cloudflare-ddns" "cloudflare-ddns";
  ddnsScript = lib.concatStrings (lib.head ddns.template.spec.containers).args;
  # The script's curl calls, one per line.
  curls = lib.filter (lib.hasInfix "curl ") (lib.splitString "\n" ddnsScript);
  timed = lib.hasInfix "curl -sf --connect-timeout 10 --max-time 30 ";
  offsite = jobOf labs.backups-nfs-offsite "backups" "backup-offsite-copy";
  rclone = lib.head offsite.template.spec.containers;
  # A nixlab.database with backups on: its nightly dump.
  dump =
    let
      lab = mkTestLab {
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.database {
              name = "myapp-db";
              namespace = "myapp";
            }
          )
        ];
        overrides.backups = {
          target = "s3://homelab-backup@auto/longhorn";
          s3Endpoint = "https://r2.example.com";
          apps.enable = true;
        };
      };
    in
    lib.findFirst (o: o.kind == "CronJob") null lab.nixidyEnv.config.applications.myapp-db-dump.objects;
  dumpEnv = lib.listToAttrs (
    map (
      e: lib.nameValuePair e.name (e.value or null)
    ) (lib.head dump.spec.jobTemplate.spec.template.spec.containers).env
  );
  # Natively: the DDNS unit; Nextcloud with per-app backups (its backup, its
  # database's dump).
  noKube = (master labs.no-kubernetes).systemd.services;
  native =
    (master (
      mkTestLab (
        lib.recursiveUpdate variants.native-apps {
          overrides.apps.nextcloud = {
            enable = true;
            runtime = "native";
          };
        }
      )
    )).systemd.services;
  # The master's backup jobs: S3 per-app backups, append-only (it prunes),
  # etcd snapshots off-site.
  backupMaster =
    (master (mkTestLab {
      overrides.backups = {
        target = "s3://homelab-backup@auto/longhorn";
        s3Endpoint = "https://r2.example.com";
        apps.enable = true;
        appendOnly = true;
      };
    })).systemd.services;
  backupTools = import ../../modules/nixos/cluster/backup-safety-tools.nix {
    inherit pkgs lib;
    s3 = {
      root = "bucket/path";
      region = "auto";
      endpoint = "https://s3.example";
    };
    envFile = "/env";
    reposBase = "s3:s3.example/bucket/path/volsync";
    etcdFolder = "bucket/path/etcd";
  };
  rcloneTimeouts = lib.hasInfix "export RCLONE_CONTIMEOUT=1m RCLONE_TIMEOUT=5m\n";
  # Hourly on the primary master: the default lab has them all.
  defaultMaster = (master labs.default).systemd.services;
in
{
  job-deadlines = expect "job-deadlines" [
    (is (
      ddns.activeDeadlineSeconds == 240
    ) "DDNS: a run still going after 4 minutes is stopped, before the next is due")
    (is (
      curls != [ ] && lib.all timed curls
    ) "each of its calls gives up: 10 s to connect, 30 s in all")
    (is (lib.all (
      l: lib.hasInfix "--retry 2" l != lib.hasInfix "-X POST" l
    ) curls) "each but the POST (which would create a record twice) is tried 3 times")
    (is (
      offsite.activeDeadlineSeconds == 12 * 3600
    ) "the off-site copy: stopped after 12 hours (the next run carries on)")
    (is (
      lib.elem "--contimeout=1m" rclone.args && lib.elem "--timeout=5m" rclone.args
    ) "rclone's connection and idle timeouts, said")
    (is (
      dump.spec.jobTemplate.spec.activeDeadlineSeconds == 3600
    ) "a database's dump: stopped after an hour")
    (is (dumpEnv.PGCONNECT_TIMEOUT == "30") "pg_dump gives up connecting after 30 s")
    (is (
      noKube.nixlab-ddns.serviceConfig.TimeoutStartSec == "4min"
    ) "natively, DDNS times out after 4 minutes too")
    (is (
      native.nixlab-backup-nextcloud.serviceConfig.TimeoutStartSec == "6h"
    ) "a native app's backup (the app stopped meanwhile): after 6 hours")
    (is (
      native.nextcloud-dump.serviceConfig.TimeoutStartSec == "1h"
    ) "Nextcloud's database dump: after an hour")
    (is (
      backupMaster.nixlab-backup-maintenance.serviceConfig.TimeoutStartSec == "12h"
    ) "the backup maintenance (restic check and prune of every repository): after 12 hours")
    (is (
      backupMaster.nixlab-etcd-snapshot-metrics.serviceConfig.TimeoutStartSec == "10min"
    ) "the etcd snapshots' metrics (one listing): after 10 minutes")
    (is (
      rcloneTimeouts backupTools.maintenance.text && rcloneTimeouts backupTools.etcdMetrics.text
    ) "their rclone calls: 1 minute to connect, 5 idle")
    (is (lib.all (u: defaultMaster.${u}.serviceConfig.TimeoutStartSec == "30min") [
      "nixlab-leftovers"
      "nixlab-dns-records"
    ]) "tidying up after removed apps and Pi-hole's records: after 30 minutes")
    (is (
      defaultMaster.nixlab-gc-failed-pods.serviceConfig.TimeoutStartSec == "10min"
    ) "deleting replaced pods: after 10 minutes")
  ];
}
