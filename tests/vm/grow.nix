# NixOS VM test of growing one machine into a cluster without reinstalling
# it (docs/adding-nodes.md, "From one machine to a cluster"; nixlab grow):
# one box (profile = "single", Kubernetes off) runs a catalog app natively
# (tests/catalog/whoami.nix, through extraCatalog: /var/lib/whoami
# natively, /data in its image) with per-app backups to S3 (an S3 target on
# a machine of its own, as in runtime-switch.nix). Then what pushing
# `nixlab grow`'s change does: the box switches to the lab with profile =
# "cluster", Kubernetes on and a second machine (tworker, installed by
# add-node: here it boots with that lab from the start). Checks that:
# - natively, without Kubernetes, the app's takeover says where its data
#   lives (the handover marker): what lets it come along later
# - the box becomes the cluster's first master in place: k3s starts on it,
#   founding the cluster with etcd (not SQLite), and the new machine joins
#   it; MetalLB, on by the cluster's defaults, hands out addresses from
#   metallbPool
# - the app moves onto Kubernetes with its data: the box's retire step
#   hands it over, the pod's takeover restores it before the app starts, and
#   the box keeps its copy, stamped
# Longhorn (also on by the cluster's defaults) is off here: per-app backups
# carry the data the same way onto either storage class, and Longhorn on
# its own is vm-longhorn's.
#
# The cluster system is the booted one extended (alsoSystem): its NixOS
# modules are the box's, so the app's own native module (on the box only
# while it runs there: mk-nixlab.nix modulesFor) is turned off in it, as a
# real node's build of the new lab leaves it out.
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
  soloMaster,
  s3,
  takeoverDone,
}:

let
  inherit (pkgs) lib;
  common = {
    backups = {
      target = "s3://homelab-backup@us-east-1/apps";
      s3Endpoint = "http://192.168.1.1:9000";
      apps.enable = true;
    };
    apps.whoami.enable = true;
  };
  labs = {
    # One box, no Kubernetes: the app natively (its default there).
    one = mkVmLab {
      extraCatalog = ../catalog;
      overrides =
        allLayersOff
        // common
        // {
          profile = "single";
          kubernetes.enable = false;
        };
      replace.nodes.tmaster = soloMaster "192.168.1.2";
    };
    # What nixlab grow makes of it: profile = "cluster" (MetalLB on by its
    # default: not in the layers turned off), Kubernetes on, and tworker.
    # The app on Kubernetes (its default there).
    cluster = mkVmLab {
      extraCatalog = ../catalog;
      overrides =
        removeAttrs allLayersOff [ "metallb" ]
        // common
        // {
          nodes = {
            tmaster.address = "192.168.1.2";
            tworker.address = "192.168.1.3";
          };
        };
    };
  };
  # VolSync (the handover's restic) and the snapshot controller, MetalLB,
  # whoami, and alpine for reading the volume: on both machines (the
  # scheduler may put the app, and its takeover, on either).
  preloaded =
    let
      pick = group: names: map (n: images.${group}.${n}) names;
    in
    pick "vm-app-backups" [
      "volsync"
      "snapshot-controller"
      "alpine"
    ]
    ++ pick "vm-native-app" [
      "whoami"
      "controller"
      "speaker"
      "frr"
      "frr-k8s"
    ];
  inherit (s3) mc;
  marker = "root/homelab-backup/apps/volsync/whoami-whoami.handover";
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
  dataDir = "/var/lib/private/whoami";
in
mkVmTest {
  name = "nixlab-grow";
  node =
    { ... }:
    {
      imports = [
        (vmNode labs.one "tmaster" {
          memory = 4096;
          cores = 4;
          diskSize = 8192;
          persist = 8192;
          images = preloaded;
          # k3s runs here once it's a cluster (vmNode's default follows the
          # booted system's k3s, off here).
          unsafeCache = true;
        })
        (alsoSystem {
          option = "size";
          value = "one";
          lab = labs.one;
          to = {
            value = "cluster";
            lab = labs.cluster;
          };
          etc = "cluster";
          extraModules = [ { systemd.services.whoami.enable = lib.mkForce false; } ];
        })
      ];
      # Preloaded images keep only their tag (no internet to resolve digests).
      modules.k8s.stripImageDigests = true;
      system.switch.enable = true;
    };

  extraNodes = {
    # The machine nixlab grow adds, installed with the cluster's lab.
    tworker = {
      imports = [
        (vmNode labs.cluster "tworker" {
          cores = 2;
          persist = 6144;
          images = preloaded;
        })
      ];
      _module.args = labs.cluster.specialArgsFor "tworker";
      modules.k8s.stripImageDigests = true;
    };
    # The S3 target (s3.nix), up and set up before tmaster boots.
    s3 = s3.node;
  };
  startFirst = s3.ready;

  subtests = [
    {
      name = "one machine, no Kubernetes: the app runs natively, with data of its own";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        {
          desc = "no k3s here";
          fail = "systemctl is-active --quiet k3s.service";
        }
        {
          waitForUnit = "whoami.service";
          timeout = 600;
        }
        {
          desc = "its takeover found nothing to take, and said where its data lives (without Kubernetes too)";
          on = "s3";
          waitUntil = "${mc} ls ${marker}/snapshots/ | grep -c . >/dev/null";
          timeout = 300;
        }
        { succeed = "echo from-one-box > ${dataDir}/hello"; }
      ];
    }
    {
      name = "profile = \"cluster\", Kubernetes on, a second machine: the box becomes the first master in place";
      steps = [
        {
          desc = "the box switches to the cluster's system (its retire step hands the app's data over)";
          succeed = "/etc/nixlab-test-cluster/bin/switch-to-configuration test";
          timeout = 1800;
        }
        {
          waitForUnit = "k3s.service";
          timeout = 600;
        }
        {
          desc = "it founded the cluster with etcd (--cluster-init), not SQLite";
          waitUntil = "test -d /var/lib/rancher/k3s/server/db/etcd";
          timeout = 300;
        }
        {
          on = "tworker";
          desc = "the new machine joins it (k3s restarted: it waited for the box)";
          succeed = "systemctl restart k3s.service";
          timeout = 600;
        }
        {
          desc = "both nodes are Ready";
          waitUntil = "[ \"$(${k} get nodes --no-headers | grep -cw Ready)\" = 2 ]";
          timeout = 900;
        }
        {
          desc = "the box is a control-plane node with etcd";
          succeed = "${k} get node tmaster -o jsonpath='{.metadata.labels}' | grep -c 'node-role.kubernetes.io/etcd' >/dev/null";
        }
        {
          desc = "MetalLB is on (the cluster's default), with metallbPool";
          waitUntil = "${k} -n metallb-system get ipaddresspool pool";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n metallb-system rollout status deploy/metallb-controller --timeout=10s";
          timeout = 600;
        }
        { succeed = "${k} -n default create service loadbalancer grow-probe --tcp=80:80"; }
        {
          desc = "and hands out its addresses";
          waitUntil = "${k} -n default get service grow-probe -o jsonpath='{.status.loadBalancer.ingress[0].ip}' | grep -c '^192\\.168\\.1\\.' >/dev/null";
          timeout = 600;
        }
      ];
    }
    {
      name = "the app moves onto Kubernetes, with its data";
      steps = [
        {
          desc = "the takeover Job restores it (failing fast if it fails)";
          succeed = takeoverDone "whoami";
          timeout = 1900;
        }
        {
          desc = "then the app's workload starts";
          waitUntil = "${k} -n whoami rollout status deploy/whoami --timeout=10s";
          timeout = 600;
        }
        {
          desc = "the native side is gone";
          fail = "systemctl is-active --quiet whoami.service";
        }
        {
          desc = "the file written on the one box";
          succeed = "[ \"$(${onVolume "reader" "cat /data/hello"})\" = from-one-box ]";
          timeout = 400;
        }
        {
          desc = "the box's retire handed it over";
          succeed = "journalctl -u nixlab-handover-retire-whoami --no-pager | grep -c 'handed over to kubernetes' >/dev/null";
        }
        {
          desc = "and kept its copy, stamped";
          succeed = "cat /persist${dataDir}/.nixlab-retired >&2; grep -c native /persist${dataDir}/.nixlab-retired >/dev/null";
        }
      ];
    }
    (allPodsReady { })
  ];

  onFailure = [
    "journalctl -u nixlab-handover-whoami -u nixlab-handover-retire-whoami -u whoami --no-pager | tail -60"
    "${k} get nodes -o wide; ${k} get pods -A -o wide"
    "${k} -n whoami get all,pvc,jobs -o wide 2>&1; ${k} -n whoami describe pods | tail -60"
    "${k} -n whoami logs -l nixlab.dev/handover=take-over --all-containers --tail=60 2>&1"
    "cat /run/nixlab/handover/whoami.* 2>&1; find /persist/var/lib/private -maxdepth 3 2>&1 | head -20"
    "journalctl -u k3s --no-pager | tail -40"
    {
      on = "tworker";
      cmd = "journalctl -u k3s --no-pager | tail -40";
    }
  ];
}
