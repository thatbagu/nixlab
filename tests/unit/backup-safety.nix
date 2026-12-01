# Backups the cluster can't delete, and the control plane off-site
# (docs/backups.md): k3s' etcd snapshots to S3, backups.appendOnly (the
# cluster's keys can't delete; the master prunes with a key of its own),
# Object Lock on the off-site copy, the master's backup maintenance (restic
# check, what's off-site) and its alerts, and the secrets they take.
{
  expect,
  is,
  lib,
  master,
  mkTestLab,
  mkTools,
  object,
  pkgs,
  secretsScript,
  testLib,
  typedVars,
  baseVars,
  singleNode,
}:

let
  s3Apps = {
    target = "s3://homelab-backup@auto/longhorn";
    s3Endpoint = "https://acc.r2.cloudflarestorage.com";
    apps.enable = true;
  };
  lab = backups: mkTestLab { overrides.backups = backups; };
  etcdLab = lab s3Apps;
  appendLab = lab (s3Apps // { appendOnly = true; });
  noEtcdLab = lab (s3Apps // { etcd.enable = false; });
  singleLab = mkTestLab (lib.recursiveUpdate singleNode { overrides.backups = s3Apps; });
  # An NFS target (Longhorn) copied off-site, append-only, Object Lock.
  offsiteBackups = {
    enable = true;
    target = "nfs://192.168.1.10:/volume1/backups";
    offsite = {
      enable = true;
      target = "s3://offsite@us-east-1/longhorn";
    };
    appendOnly = true;
    immutable.days = 30;
  };
  offsiteLab = mkTestLab {
    overrides = {
      longhorn.enable = true;
      backups = offsiteBackups;
    };
  };

  worker = l: l.nixosConfigurations.tworker.config;
  etcdConfig = l: (master l).sops.templates."k3s-etcd-s3.yaml".content or null;
  hasUnit = c: name: c.systemd.services ? ${name};
  derived =
    backups:
    (import ../../modules/vars/derive.nix (
      typedVars (lib.recursiveUpdate baseVars { inherit backups; })
    )).backups;
  errorsOf = backups: (derived backups).errors;

  replicationSource =
    l:
    lib.findFirst (
      o: o.kind == "ReplicationSource"
    ) null l.nixidyEnv.config.applications.app-backups.objects;
  values = l: l.nixidyEnv.config.nixlab.secrets.values;
  rcloneArgs =
    l:
    (lib.head
      (object l "backups" "CronJob" "backup-offsite-copy").spec.jobTemplate.spec.template.spec.containers
    ).args;
  rcloneEnv =
    l:
    lib.listToAttrs (
      map (e: lib.nameValuePair e.name (e.value or null))
        (lib.head
          (object l "backups" "CronJob" "backup-offsite-copy").spec.jobTemplate.spec.template.spec.containers
        ).env
    );
in
{
  # k3s' etcd snapshots go to the S3 target, under <path>/etcd, from every
  # master with etcd; not with SQLite (profile = "single"), nor when off.
  backup-safety-etcd = expect "backup-safety-etcd" [
    (is (etcdConfig etcdLab != null) "S3 backups and etcd: the masters snapshot to S3")
    (is (lib.hasInfix "etcd-s3: true" (etcdConfig etcdLab)) "etcd-s3 on")
    (is (lib.hasInfix ''etcd-s3-bucket: "homelab-backup"'' (etcdConfig etcdLab)) "the target's bucket")
    (is (lib.hasInfix ''etcd-s3-folder: "longhorn/etcd"'' (etcdConfig etcdLab)) "under <path>/etcd")
    (is (lib.hasInfix ''etcd-s3-endpoint: "acc.r2.cloudflarestorage.com"'' (etcdConfig etcdLab)) "the endpoint as k3s takes it (no scheme)")
    (is (!lib.hasInfix "etcd-s3-insecure" (etcdConfig etcdLab)) "HTTPS")
    (is (lib.hasInfix ''etcd-snapshot-schedule-cron: "0 */6 * * *"'' (etcdConfig etcdLab)) "every 6 hours")
    (is (lib.hasInfix "etcd-s3-retention: 28" (etcdConfig etcdLab)) "keeping 28")
    (is (lib.hasInfix "ln -sfn ${(master etcdLab).sops.templates."k3s-etcd-s3.yaml".path} /etc/rancher/k3s/config.yaml.d/60-nixlab-etcd-s3.yaml" (master etcdLab).systemd.services.k3s.preStart) "linked into k3s' config.yaml.d when k3s starts (after /persist's /etc/rancher is mounted over it)")
    (is (lib.hasInfix "rm -f /etc/rancher/k3s/config.yaml.d/60-nixlab-etcd-s3.yaml" (master noEtcdLab).systemd.services.k3s.preStart) "turned off: the link goes")
    (is (lib.elem "k3s.service"
      (master etcdLab).sops.templates."k3s-etcd-s3.yaml".restartUnits
    ) "k3s restarts when it changes")
    (is (
      !lib.hasInfix "etcd-s3" (master etcdLab).services.k3s.extraFlags
    ) "no keys on k3s' command line (they're in the root-only file)")
    (is (etcdConfig noEtcdLab == null) "backups.etcd.enable = false: none")
    (is (etcdConfig singleLab == null) "profile = \"single\" (SQLite): none")
    (is (etcdConfig (lab { }) == null) "no backups: none")
    (is (!((worker etcdLab).sops.templates ? "k3s-etcd-s3.yaml")) "not on workers")
    (is (derived (s3Apps // { s3Endpoint = "http://192.168.1.1:9000"; })).etcdSnapshots.insecure
      "a plain-HTTP endpoint: etcd-s3-insecure"
    )
    (is (
      (derived (s3Apps // { s3Endpoint = ""; })).etcdSnapshots.endpoint == ""
    ) "AWS: k3s' default endpoint")
    (is (lib.elem "nixlab-restore-etcd" (
      map (p: p.name or "") (master etcdLab).environment.systemPackages
    )) "nixlab restore-etcd on the master")
    (is (
      (master etcdLab).systemd.timers ? nixlab-etcd-snapshot-metrics
    ) "the off-site snapshots' age, hourly")
  ];

  # backups.appendOnly: the cluster's writers never delete; pruning moves to
  # the master, with a key from secrets.yaml.
  backup-safety-append-only = expect "backup-safety-append-only" [
    (is (
      (replicationSource etcdLab).spec.restic.retain == {
        within = "7d";
        daily = 7;
        weekly = 4;
        monthly = 6;
      }
    ) "without it VolSync prunes, with backups.apps.retain")
    (is (
      (replicationSource appendLab).spec.restic.retain == { within = "100y"; }
    ) "with it, VolSync's forget keeps everything")
    (is ((replicationSource appendLab).spec.restic.pruneIntervalDays == 36500) "and never prunes")
    (is (hasUnit (master appendLab) "nixlab-backup-maintenance") "the master prunes")
    (is (!hasUnit (worker appendLab) "nixlab-backup-maintenance") "only the master")
    (is (
      (master appendLab).sops.secrets.nixlab-backup-key-id.key == "backup_prune_s3_access_key_id"
      &&
        (master appendLab).sops.secrets.nixlab-backup-key-id.sopsFile == (master appendLab)
        .sops.defaultSopsFile
    ) "with the prune key, from secrets.yaml (the nodes' file)")
    (is (lib.hasSuffix "_shared/backup-credentials.yaml" (toString (master etcdLab).sops.secrets.nixlab-backup-key-id.sopsFile)) "without appendOnly, the master uses the cluster's keys")
    (is (
      !lib.hasInfix "backup_prune" (secretsScript appendLab)
    ) "no Kubernetes Secret carries the prune key")
    (is (
      (values appendLab).backup_prune_s3_access_key_id.uses == [
        {
          file = "@nodes";
          key = "backup_prune_s3_access_key_id";
        }
      ]
    ) "nixlab secrets puts it in secrets.yaml")
    (is (
      (values appendLab).backup_prune_s3_secret_access_key.source ? external
    ) "asked for (an external value), with a hint")
    (is (!(values etcdLab) ? backup_prune_s3_access_key_id) "not without appendOnly")
    (is (lib.hasInfix "can't delete" (values appendLab).backup_s3_access_key_id.source.external) "the cluster's key's hint says it mustn't delete")
    (is (
      lib.elem "copy" (rcloneArgs offsiteLab) && !lib.elem "sync" (rcloneArgs offsiteLab)
    ) "the off-site copy only adds (rclone copy)")
    (is (lib.elem "sync" (
      rcloneArgs (mkTestLab {
        overrides = {
          longhorn.enable = true;
          backups = offsiteBackups // {
            appendOnly = false;
          };
        };
      })
    )) "without appendOnly it mirrors (rclone sync)")
    (is (
      (rcloneEnv offsiteLab).RCLONE_S3_OBJECT_LOCK_MODE == "GOVERNANCE"
      && (rcloneEnv offsiteLab).RCLONE_S3_OBJECT_LOCK_RETAIN_UNTIL_DATE == "30d"
    ) "immutable.days: each upload locked that long")
    (is (hasUnit (master offsiteLab) "nixlab-backup-maintenance") "(the master's maintenance, for the off-site copy)")
    (is (
      errorsOf (
        s3Apps
        // {
          appendOnly = true;
          enable = true;
        }
      ) != [ ]
    ) "refused with Longhorn on S3 (it deletes its own old backups)")
    (is (
      errorsOf {
        appendOnly = true;
        enable = true;
        target = "nfs://nas:/b";
      } != [ ]
    ) "refused with nothing it protects")
    (is (errorsOf (s3Apps // { appendOnly = true; }) == [ ]) "per-app backups: fine")
  ];

  # The maintenance and metrics scripts, against stand-ins for rclone and
  # restic: what they prune (only with appendOnly), check and report.
  backup-safety-tools =
    let
      rclone = pkgs.writeShellScriptBin "rclone" ''
        echo "rclone $*" >> "$HOME/calls"
        case "$*" in
          "lsf --dirs-only backup:bucket/path/volsync/") printf 'apps-a/\napps-b/\n' ;;
          "lsf --files-only --format t --time-format unix backup:bucket/path/etcd/") printf '100\n300\n200\n' ;;
          "lsf --files-only backup:bucket/path/etcd/") printf 'etcd-snapshot-m-100\netcd-snapshot-m-300\netcd-snapshot-m-200\n' ;;
          size*) echo '{"count": 42, "bytes": 1000}' ;;
        esac
      '';
      restic = pkgs.writeShellScriptBin "restic" ''
        echo "restic $*" >> "$HOME/calls"
        case "$*" in
          *"snapshots --json"*) echo '[{}, {}, {}]' ;;
          *apps-b*check*) exit 1 ;;
        esac
      '';
      toolsWith =
        appendOnly:
        import ../../modules/nixos/cluster/backup-safety-tools.nix {
          inherit
            pkgs
            lib
            rclone
            restic
            appendOnly
            ;
          s3 = {
            root = "bucket/path";
            region = "auto";
            endpoint = "https://s3.example";
          };
          envFile = pkgs.writeText "env" "AWS_ACCESS_KEY_ID=k\nAWS_SECRET_ACCESS_KEY=s\n";
          resticPasswordFile = "/build/pw";
          reposBase = "s3:s3.example/bucket/path/volsync";
          forgetArgs = [
            "--keep-daily"
            "7"
          ];
          etcdFolder = "bucket/path/etcd";
        };
      append = toolsWith true;
      plain = toolsWith false;
    in
    testLib.mkSandboxTest {
      name = "backup-safety-tools";
      setup = ''
        cd $HOME
        export NIXLAB_METRICS_DIR=$HOME/metrics RESTIC_CACHE_DIR=$HOME/cache
      '';
      runtimeInputs = [ pkgs.gnugrep ];
      steps = [
        {
          desc = "a failed restic check fails the run";
          succeed = "! ${lib.getExe append.maintenance} > out 2>&1";
        }
        {
          desc = "with appendOnly it prunes every repository with the retention";
          succeed = "grep -qx 'restic -r s3:s3.example/bucket/path/volsync/apps-a --retry-lock 1h forget --prune --keep-daily 7' calls && grep -q 'apps-b --retry-lock 1h forget --prune' calls";
        }
        {
          desc = "it checks each one, and reports it";
          succeed = ''grep -qx 'nixlab_backup_repository_check_success{repository="apps-a"} 1' metrics/backup-maintenance.prom && grep -qx 'nixlab_backup_repository_check_success{repository="apps-b"} 0' metrics/backup-maintenance.prom'';
        }
        {
          desc = "with their snapshot counts, and the run's result";
          succeed = ''grep -qx 'nixlab_backup_repository_snapshots{repository="apps-a"} 3' metrics/backup-maintenance.prom && grep -qx 'nixlab_backup_maintenance_success 0' metrics/backup-maintenance.prom && grep -q '^nixlab_backup_maintenance_last_run_timestamp_seconds ' metrics/backup-maintenance.prom'';
        }
        {
          desc = "each metric's lines together (the text format wants them so)";
          succeed = ''[ "$(cut -d'{' -f1 metrics/backup-maintenance.prom | cut -d' ' -f1 | uniq | sort | uniq -d)" = "" ]'';
        }
        {
          desc = "without appendOnly it never prunes";
          succeed = "rm calls; ${lib.getExe plain.maintenance} >/dev/null 2>&1 || true; ! grep -q forget calls && grep -q 'apps-a --retry-lock 1h check' calls";
        }
        {
          desc = "the off-site etcd snapshots: the newest's time, and how many";
          succeed = "${lib.getExe plain.etcdMetrics} && grep -qx 'nixlab_etcd_snapshot_offsite_last_timestamp_seconds 300' metrics/etcd-snapshots.prom && grep -qx 'nixlab_etcd_snapshot_offsite_count 3' metrics/etcd-snapshots.prom";
        }
      ];
    };

  # nixlab secrets with a value only the nodes get (the prune key): set, read
  # and listed in secrets.yaml, never in secrets/k8s/.
  backup-safety-secrets =
    let
      secrets =
        lib.getExe
          (mkTools {
            vars = baseVars;
            secretsData = {
              inherit (appendLab.nixidyEnv.config.nixlab.secrets) declared values;
            };
          }).secrets;
    in
    testLib.mkSandboxTest {
      name = "backup-safety-secrets";
      runtimeInputs = with pkgs; [
        age
        sops
        gnugrep
      ];
      setup = ''
        mkdir -p $HOME/repo && cd $HOME/repo && touch vars.nix flake.nix
        age-keygen -o $HOME/key.txt 2>/dev/null
        export SOPS_AGE_KEY_FILE=$HOME/key.txt
        cat > .sops.yaml <<EOF
        creation_rules:
          - path_regex: secrets\.yaml$
            key_groups:
              - age:
                  - $(age-keygen -y $HOME/key.txt)
        EOF
        echo 'user_password: "x"' | sops -e --filename-override secrets.yaml --input-type yaml --output-type yaml /dev/stdin > secrets.yaml
      '';
      steps = [
        {
          desc = "list: the prune key is missing, and goes to secrets.yaml";
          succeed = "${secrets} list | grep -E '^backup_prune_s3_access_key_id +external +MISSING +\\(secrets.yaml: the nodes only\\)'";
        }
        {
          desc = "set puts it in secrets.yaml";
          succeed = "printf prune-id | ${secrets} set backup_prune_s3_access_key_id >/dev/null && sops -d secrets.yaml | grep -qx 'backup_prune_s3_access_key_id: prune-id'";
        }
        {
          desc = "and nowhere in secrets/k8s/";
          succeed = "! grep -rq backup_prune secrets/k8s 2>/dev/null";
        }
        {
          desc = "get reads it back; list says it's set";
          succeed = "[ \"$(${secrets} get backup_prune_s3_access_key_id)\" = prune-id ] && ${secrets} list | grep -E '^backup_prune_s3_access_key_id +external +set' >/dev/null";
        }
      ];
    };

  # The alerts on what the maintenance reports, with promtool.
  backup-safety-rules =
    pkgs.runCommand "backup-safety-rules"
      {
        nativeBuildInputs = [ pkgs.prometheus.cli ];
        rules = builtins.toJSON (import ../../modules/k8s/platform/core/monitoring-rules.nix);
        tests = builtins.toJSON (import ../promtool/backup-safety-rules-test.nix);
        passAsFile = [
          "rules"
          "tests"
        ];
      }
      ''
        cp "$rulesPath" rules.yaml; cp "$testsPath" tests.yaml
        promtool test rules tests.yaml
        touch $out
      '';
}
