# Scheduled jobs can't stall forever: each CronJob nixlab renders has a
# deadline sized to its work (with concurrencyPolicy Forbid, one hung run
# would hold every later one; the render checks refuse a CronJob without
# one), their network calls give up, and their native counterparts
# (systemd oneshots) time out too.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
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
  ];
}
