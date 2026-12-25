# NixOS VM test of per-app backups: an app with a volume on k3s' local
# storage, and an S3 server on another machine (tests/vm/s3.nix) as the
# target, with backups.appendOnly: the cluster's key (volsync-test) may
# write, read and list, and delete only restic's lock files; the master
# prunes with its root key (secrets.yaml's backup_prune_s3_*). Checks that:
# - VolSync runs, with a backup scheduled for the app's volume, and its
#   restic repository's Secret delivered from secrets.yaml
# - nixlab-backup-now backs the volume up into the bucket
# - the cluster's key can't delete a backup (the S3 target refuses it)
# - nixlab-restore brings back what was backed up, and starts the app again
# - the master's maintenance prunes and checks the repository (restic check)
# - an etcd snapshot of the control plane lands in the bucket (<path>/etcd)
{
  allPodsReady,
  pkgs,
  images,
  k,
  mkVmLab,
  mkVmTest,
  vmNode,
  appBackupsVm,
  s3,
}:

let
  inherit (pkgs) lib;
  lab = mkVmLab (lib.recursiveUpdate appBackupsVm { overrides.backups.appendOnly = true; });
  inherit (s3) mc;
  notes = "${k} -n notes exec deploy/notes --";
in
mkVmTest {
  name = "nixlab-app-backups";
  inherit lab;

  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 3072;
        cores = 2;
        diskSize = 8192;
        persist = 8192;
        images = builtins.attrValues images.vm-app-backups;
      })
    ];
    # Preloaded images keep only their tag (no internet to resolve digests).
    modules.k8s.stripImageDigests = true;
  };

  # The S3 target (s3.nix), up and set up before tmaster boots.
  extraNodes.s3 = s3.node;
  startFirst = s3.ready;

  subtests = [
    {
      name = "VolSync runs, with a backup scheduled for the app's volume";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          waitUntil = "${k} -n volsync-system rollout status deploy/volsync --timeout=10s";
          timeout = 900;
        }
        {
          desc = "and stays up (else: why)";
          succeed = "sleep 120; r=$(${k} -n volsync-system get pods -o jsonpath='{.items[*].status.containerStatuses[*].restartCount}'); echo \"restarts: $r\" >&2; case \" $r \" in *' 0 '*|' 0 ') ;; *) ${k} -n volsync-system logs deploy/volsync --all-containers --previous --tail=60 >&2; ${k} -n volsync-system describe pods | tail -40 >&2; false ;; esac";
        }
        {
          waitUntil = "${k} -n notes rollout status deploy/notes --timeout=10s";
          timeout = 600;
        }
        {
          waitUntil = "${k} -n notes get replicationsource notes-data";
          timeout = 300;
        }
        {
          desc = "its repository's Secret, from secrets.yaml";
          waitUntil = "[ \"$(${k} -n notes get secret volsync-notes-data -o jsonpath='{.data.RESTIC_REPOSITORY}' | base64 -d)\" = s3:http://192.168.1.1:9000/homelab-backup/apps/volsync/notes-notes-data ]";
          timeout = 600;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "a backup now";
      steps = [
        { succeed = "${notes} sh -c 'echo backed-up > /data/hello'"; }
        {
          succeed = "nixlab-backup-now notes/notes-data";
          timeout = 900;
        }
        {
          on = "s3";
          desc = "restic's repository is in the bucket";
          succeed = "${mc} ls root/homelab-backup/apps/volsync/notes-notes-data/snapshots/ | grep -q .";
        }
      ];
    }
    {
      name = "the cluster's key can't delete a backup";
      steps = [
        {
          on = "s3";
          desc = "the S3 target refuses its delete";
          fail = "${mc} rm writer/homelab-backup/apps/volsync/notes-notes-data/config";
        }
        {
          on = "s3";
          desc = "and the repository is whole";
          succeed = "${mc} stat root/homelab-backup/apps/volsync/notes-notes-data/config";
        }
        {
          desc = "the cluster's Secrets don't carry the prune key";
          succeed = "s=$(${k} get secrets -A -o yaml); ! grep -q bWluaW8tYWRtaW4 <<<\"$s\"";
        }
      ];
    }
    {
      name = "a restore brings it back";
      steps = [
        { succeed = "${notes} sh -c 'echo changed-since > /data/hello'"; }
        {
          succeed = "nixlab-restore notes/notes-data --yes";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n notes rollout status deploy/notes --timeout=10s";
          timeout = 300;
        }
        {
          desc = "the backed-up contents, and the app running again";
          succeed = "[ \"$(${notes} cat /data/hello)\" = backed-up ]";
        }
        {
          desc = "the next backup unlocks the repository first (a restore can leave its lock)";
          succeed = "[ -n \"$(${k} -n notes get replicationsource notes-data -o jsonpath='{.spec.restic.unlock}')\" ]";
        }
        {
          succeed = "nixlab-backup-now notes/notes-data";
          timeout = 900;
        }
        {
          desc = "and succeeds";
          succeed = "[ \"$(${k} -n notes get replicationsource notes-data -o jsonpath='{.status.latestMoverStatus.result}')\" = Successful ] && [ -n \"$(${k} -n notes get replicationsource notes-data -o jsonpath='{.status.restic.lastUnlocked}')\" ]";
        }
      ];
    }
    {
      # A rebuild backs up, then the new cluster backs up its fresh volumes
      # the same day: restoring "as of" the first must still find it
      # (restic's forget keeps only the newest per day without retain.within).
      name = "a restore as of an earlier backup the same day";
      steps = [
        { succeed = "${notes} sh -c 'echo first > /data/hello'"; }
        {
          succeed = "nixlab-backup-now notes/notes-data && date -u +%Y-%m-%dT%H:%M:%SZ > /tmp/as-of";
          timeout = 900;
        }
        { succeed = "sleep 2; ${notes} sh -c 'echo second > /data/hello'"; }
        {
          succeed = "nixlab-backup-now notes/notes-data";
          timeout = 900;
        }
        {
          succeed = "nixlab-restore notes/notes-data --as-of $(cat /tmp/as-of) --yes";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n notes rollout status deploy/notes --timeout=10s";
          timeout = 300;
        }
        {
          desc = "the first one's contents";
          succeed = "c=$(${notes} cat /data/hello); echo \"got: $c\" >&2; [ \"$c\" = first ]";
        }
      ];
    }
    {
      name = "the master prunes and checks the repositories";
      steps = [
        {
          succeed = "systemctl start nixlab-backup-maintenance";
          timeout = 600;
        }
        {
          desc = "restic check passed, pruning too, and the snapshots are counted";
          succeed = ''
            m=/var/lib/nixlab-metrics/backup-maintenance.prom; cat $m >&2
            grep -qx 'nixlab_backup_repository_check_success{repository="notes-notes-data"} 1' $m
            grep -qx 'nixlab_backup_repository_prune_success{repository="notes-notes-data"} 1' $m
            grep -q '^nixlab_backup_repository_snapshots{repository="notes-notes-data"} [1-9]' $m
            grep -qx 'nixlab_backup_maintenance_success 1' $m
          '';
        }
      ];
    }
    {
      name = "an etcd snapshot lands in the bucket";
      steps = [
        {
          desc = "k3s has the bucket from config.yaml.d";
          succeed = "grep -q 'etcd-s3-folder: \"apps/etcd\"' /etc/rancher/k3s/config.yaml.d/60-nixlab-etcd-s3.yaml";
        }
        {
          succeed = "k3s etcd-snapshot save --name nixlab-test";
          timeout = 300;
        }
        {
          on = "s3";
          desc = "under <path>/etcd";
          waitUntil = "${mc} ls root/homelab-backup/apps/etcd/ | grep -q nixlab-test";
          timeout = 300;
        }
        {
          desc = "and the master counts it";
          succeed = "systemctl start nixlab-etcd-snapshot-metrics && grep -q '^nixlab_etcd_snapshot_offsite_count [1-9]' /var/lib/nixlab-metrics/etcd-snapshots.prom";
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u nixlab-backup-maintenance -u nixlab-etcd-snapshot-metrics --no-pager | tail -40; journalctl -u k3s --no-pager | grep -i -e s3 -e snapshot | tail -20"
    "${k} -n notes get replicationsource,replicationdestination,pods -o wide; ${k} -n notes describe replicationsource notes-data | tail -30"
    "${k} -n volsync-system logs deploy/volsync --tail=40; ${k} -n notes logs -l app.kubernetes.io/created-by=volsync --tail=40 --all-containers"
  ];
}
