# NixOS VM test of resuming the declarative runtime switch (modules/apps/
# handover) after it's interrupted mid-restore: for a catalog app
# (tests/catalog/whoami.nix, through extraCatalog) switching from
# Kubernetes to native, its native takeover (modules/nixos/native/apps/
# handover.nix, running modules/apps/handover/script.nix) is killed once
# it's begun restoring (its own state file, .nixlab-restoring) and before
# it's done, on a one-node lab with per-app backups to S3 (an S3 target on a
# second machine: s3.nix). The file is sizeable (64MiB of random data) so
# its restore takes a few seconds: long enough for the test to catch it
# mid-flight reliably, not so long that a slow one holds (holdExit, 30
# minutes). Checks that:
# - systemd's own retry (Restart=on-failure, RestartSec=1min) runs the
#   takeover again, on its own: no GitOps, no human
# - the rerun's restore is safe to redo (restore()'s own check for
#   .nixlab-restoring: it wipes the half-restored data first), so the app
#   ends up with exactly the data handed over, not corrupted or doubled
# - the app, whose own start already failed (its dependency, the takeover,
#   had), is started once the retry succeeds: the unit's own ExecStartPost,
#   the documented retry (its .retry file)
# - nothing is left waiting for a human once it's done: the retry file is
#   gone and the status line says "restored" (the cheap stand-in for its
#   alert clearing; the alert itself needs the monitoring stack, which this
#   lab doesn't run)
{
  allPodsReady,
  pkgs,
  images,
  k,
  alsoSystem,
  mkVmLab,
  mkVmTest,
  vmNode,
  allLayersOff,
  s3,
}:

let
  inherit (pkgs) lib;
  lab = mkVmLab {
    extraCatalog = ../catalog;
    overrides = allLayersOff // {
      nodes.tmaster.address = "192.168.1.2";
      backups = {
        target = "s3://homelab-backup@us-east-1/apps";
        s3Endpoint = "http://192.168.1.1:9000";
        apps.enable = true;
      };
      apps.whoami.enable = true;
    };
  };
  nativeLab = mkVmLab {
    extraCatalog = ../catalog;
    overrides = allLayersOff // {
      nodes.tmaster.address = "192.168.1.2";
      backups = {
        target = "s3://homelab-backup@us-east-1/apps";
        s3Endpoint = "http://192.168.1.1:9000";
        apps.enable = true;
      };
      apps.whoami = {
        enable = true;
        runtime = "native";
      };
    };
  };
  nativeModules = map (a: a.nixos) (
    lib.filter (a: a.node == "tmaster" && a.nixos != null) (
      lib.attrValues nativeLab.nixidyEnv.config.nixlab.nativeApps
    )
  );
  preloaded =
    let
      pick = group: names: map (n: images.${group}.${n}) names;
    in
    pick "vm-app-backups" [
      "volsync"
      "snapshot-controller"
      "alpine"
    ]
    ++ pick "vm-native-app" [ "whoami" ];
  inherit (s3) mc;
  # A command in a pod with the app's volume at /data, its output.
  onVolume =
    name: cmd:
    let
      overrides = builtins.toJSON {
        spec = {
          containers = [
            {
              inherit name;
              image = images.vm-app-backups.alpine.ref;
              command = [
                "sh"
                "-c"
                cmd
              ];
              volumeMounts = [
                {
                  name = "data";
                  mountPath = "/data";
                }
              ];
            }
          ];
          volumes = [
            {
              name = "data";
              persistentVolumeClaim.claimName = "whoami-data";
            }
          ];
        };
      };
    in
    ''
      ${k} -n whoami delete pod ${name} --ignore-not-found --wait >/dev/null
      ${k} -n whoami run ${name} --image=${images.vm-app-backups.alpine.ref} --restart=Never --overrides=${lib.escapeShellArg overrides} >/dev/null
      phase=""
      for _ in $(seq 150); do
        phase=$(${k} -n whoami get pod ${name} -o jsonpath='{.status.phase}')
        case "$phase" in Succeeded | Failed) break ;; esac
        sleep 2
      done
      if [ "$phase" != Succeeded ]; then
        echo "pod ${name}: $phase" >&2
        ${k} -n whoami describe pod ${name} >&2 || true
      fi
      ${k} -n whoami logs ${name}'';
  marker = "root/homelab-backup/apps/volsync/whoami-whoami.handover";
  dir = "/var/lib/private/whoami";
in
mkVmTest {
  name = "nixlab-handover-resume";
  node =
    { ... }:
    {
      imports = [
        (vmNode lab "tmaster" {
          memory = 4096;
          cores = 4;
          diskSize = 8192;
          persist = 8192;
          images = preloaded;
        })
        # The same machine with apps.whoami.runtime = "native": that lab's
        # render and settings, and the app's NixOS module.
        (alsoSystem {
          option = "runtime";
          value = "kubernetes";
          inherit lab;
          to = {
            value = "native";
            lab = nativeLab;
          };
          etc = "native";
          extraModules = nativeModules;
        })
      ];
      # Preloaded images keep only their tag (no internet to resolve digests).
      modules.k8s.stripImageDigests = true;
      system.switch.enable = true;
    };

  # The S3 target (s3.nix), up and set up before tmaster boots.
  extraNodes.s3 = s3.node;
  startFirst = s3.ready;

  subtests = [
    {
      name = "on Kubernetes, the app writes a sizeable file to its volume";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n whoami rollout status deploy/whoami --timeout=10s";
          timeout = 900;
        }
        {
          desc = "its takeover found nothing to take, and said where its data lives";
          on = "s3";
          waitUntil = "${mc} ls ${marker}/snapshots/ | grep -c . >/dev/null";
          timeout = 300;
        }
        {
          # 64MiB, not a few bytes: its handover (a restic backup, then a
          # restore) takes a few seconds, long enough to reliably catch the
          # takeover mid-restore below (a one-line file would come and go
          # between two polls).
          desc = "a sizeable, incompressible file: its handover takes long enough to catch mid-flight";
          succeed = onVolume "writer" ''
            dd if=/dev/urandom of=/data/hello bs=1M count=64 2>/dev/null
            sha256sum /data/hello | cut -d' ' -f1 > /data/hello.sha256
          '';
          timeout = 400;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "switching to native, the takeover is interrupted mid-restore, and resumes on its own";
      steps = [
        {
          desc = "the switch starts in the background: its takeover (modules/nixos/native/apps/handover.nix) waits for the retire Job, then restores";
          succeed = "systemd-run --unit=nixlab-test-switch --quiet /etc/nixlab-test-native/bin/switch-to-configuration test";
        }
        {
          desc = "its takeover has started restoring: its own state file, before it's done (restore(), script.nix)";
          waitUntil = "test -e ${dir}/.nixlab-restoring";
          timeout = 1500;
        }
        {
          desc = "it's still running when killed (a restart systemd hadn't started yet would make the rest of this test a no-op)";
          succeed = "[ \"$(systemctl show -P ActiveState nixlab-handover-whoami.service)\" = activating ] && [ \"$(systemctl show -P NRestarts nixlab-handover-whoami.service)\" = 0 ]";
        }
        {
          desc = "killed mid-restore (its default signal, TERM: a shutdown would do the same; its own trap still runs and leaves its retry file)";
          succeed = "systemctl kill nixlab-handover-whoami.service";
        }
        {
          desc = "the kill left its own retry file (the ExecStartPost that starts the app once a later run works looks for it)";
          waitUntil = "test -e /run/nixlab/handover/whoami.takeover.retry";
          timeout = 60;
        }
        {
          desc = "systemd's own retry (Restart=on-failure, RestartSec=1min) runs the takeover again, with no help from GitOps or a human, and it finishes";
          waitUntil = "[ \"$(systemctl show -P NRestarts nixlab-handover-whoami.service)\" -ge 1 ] && grep -c restored /run/nixlab/handover/whoami.takeover >/dev/null";
          timeout = 600;
        }
        {
          # The status line (checked above) is written mid-script, before
          # it exits; the retry file is only removed after, by the unit's
          # ExecStartPost, once it's exited successfully: a moment later,
          # not necessarily the same one.
          desc = "the retry file is gone (nothing left waiting for a human: the cheap stand-in for its alert clearing)";
          waitUntil = "! test -e /run/nixlab/handover/whoami.takeover.retry";
          timeout = 60;
        }
        {
          desc = "no half-restored data lingers either";
          succeed = "! test -e ${dir}/.nixlab-restoring";
        }
        {
          desc = "the app, whose own start had failed with its dependency, was started by the retry's ExecStartPost";
          waitUntil = "systemctl is-active whoami.service";
          timeout = 300;
        }
        {
          desc = "the rerun's restore wasn't corrupted or duplicated by the interrupted one: exactly the file handed over, byte for byte";
          succeed = "cd ${dir} && [ \"$(sha256sum hello | cut -d' ' -f1)\" = \"$(cat hello.sha256)\" ]";
        }
        {
          desc = "the app itself is up and running (not just the takeover unit)";
          succeed = "[ \"$(systemctl show -P SubState whoami.service)\" = running ]";
        }
      ];
    }
  ];

  onFailure = [
    "systemctl status nixlab-handover-whoami.service --no-pager | tail -30"
    "journalctl -u nixlab-handover-whoami -u whoami --no-pager | tail -80"
    "${k} -n whoami get all,pvc,jobs -o wide 2>&1; ${k} -n whoami describe pods | tail -60"
  ];
}
