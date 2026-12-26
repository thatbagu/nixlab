# NixOS VM test of moving a native app between two native nodes (no
# Kubernetes at all: the same shape as tests/labs' no-kubernetes-multi lab,
# with per-app backups added), through the same declarative handover as a
# runtime switch (modules/apps/handover, modules/nixos/native/apps
# handover.nix): data written on one node, the app's `node` changed and
# both machines switched (the way tests/vm/handover-resume.nix flips one
# machine's system), the way an operator actually does it. Checks that:
# - the node it leaves hands its data over (a final snapshot, the marker)
#   once the app has stopped there, and stops running it
# - the node it reaches restores it before starting the app: the same
#   file is there, not a fresh one
# - it never starts empty while the handover is pending (script.nix's own
#   rule, exercised end to end here; the edge cases - both nodes at once,
#   the old node offline - are unit-tested, tests/unit/handover.nix
#   handover-scripts, since they need killing a node mid-test to do
#   properly)
{
  pkgs,
  images,
  mkVmLab,
  mkVmTest,
  vmNode,
  alsoSystem,
  s3,
}:

let
  inherit (pkgs) lib;
  whoamiImage = images.vm-native-app.whoami;
  appOn =
    node:
    {
      nixlab,
      ...
    }:
    nixlab.app {
      name = "mover";
      host = null; # no route needed: only its data matters here
      port = 8080;
      image = whoamiImage.ref;
      env.WHOAMI_PORT_NUMBER = 8080;
      volumes.data = {
        size = "1Gi";
        native = "/data";
      };
      runtime = "native";
      inherit node;
    };
  overridesOf =
    extra:
    {
      kubernetes.enable = false;
      cloudflare.enable = false;
      dns.enable = false;
      nodes = {
        tmaster.address = "192.168.1.2";
        tworker.address = "192.168.1.3";
      };
      backups = {
        target = "s3://homelab-backup@us-east-1/apps";
        s3Endpoint = "http://192.168.1.1:9000";
        apps.enable = true;
      };
    }
    // extra;
  # Before: mover on tmaster. After: moved to tworker (apps.mover.node
  # changed and pushed - what an operator actually does).
  lab = mkVmLab {
    overrides = overridesOf { };
    extraAppModules = [ (appOn "tmaster") ];
  };
  movedLab = mkVmLab {
    overrides = overridesOf { };
    extraAppModules = [ (appOn "tworker") ];
  };
  dataDir = "/var/lib/nixlab/mover/data";
  # Whether mover is assigned to `name` in `l` - a plain Nix value, from
  # `l`'s own (already built) render, not the VM test's own `config`:
  # reading alsoSystem's own option (config.nixlabTest.*) from the same
  # module that also gives it (through `imports`, two levels up: the
  # test framework's own `nodes.<name>` submodule) is an infinite
  # recursion (`nodes.<name>._module.freeformType` needs this module's
  # own `config` to know its options, which needs `imports`, which
  # can't need `config` back).
  moverOn = l: name: l.nixidyEnv.config.nixlab.nativeApps.mover.node == name;
  machine =
    name:
    {
      imports = [
        (vmNode lab name {
          cores = 2;
          persist = 1024;
        })
        (alsoSystem {
          option = "node";
          value = "before";
          inherit lab;
          to = {
            value = "after";
            lab = movedLab;
          };
          etc = "moved";
          inherit name;
          # Preloaded on the switched-to (moved) system only where
          # mover is actually assigned there (its own module gives
          # `image`; mentioning `containers.mover` at all where it
          # isn't - even its `imageFile` alone, under mkIf - still
          # makes oci-containers' submodule require `image`, which
          # would then be undefined).
          extraModules = lib.optional (moverOn movedLab name) {
            virtualisation.oci-containers.containers.mover.imageFile = whoamiImage;
          };
        })
      ];
      system.switch.enable = true;
    }
    // lib.optionalAttrs (moverOn lab name) {
      virtualisation.oci-containers.containers.mover.imageFile = whoamiImage;
    };
in
mkVmTest {
  name = "nixlab-native-move";
  node = machine "tmaster";
  extraNodes = {
    tworker = machine "tworker";
    s3 = s3.node;
  };
  startFirst = s3.ready;

  subtests = [
    {
      name = "mover runs on tmaster, with data of its own";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        {
          on = "tworker";
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        {
          waitForUnit = "podman-mover.service";
          timeout = 300;
        }
        {
          desc = "its takeover found nothing to take, and said where its data lives (the handover marker, first written)";
          on = "s3";
          waitUntil = "${s3.mc} ls root/homelab-backup/apps/volsync/mover-mover.handover/snapshots/ | grep -c . >/dev/null";
          timeout = 300;
        }
        {
          desc = "data of its own, on tmaster";
          succeed = "echo hello > ${dataDir}/hello.txt";
        }
        {
          on = "tworker";
          desc = "nothing runs it there yet";
          fail = "systemctl is-active podman-mover.service";
        }
      ];
    }
    {
      name = "moving it to tworker (apps.mover.node changed, both machines switched): its data follows, and tmaster stops running it";
      steps = [
        {
          desc = "the switch on tmaster: its retire step hands the data over once it's stopped there";
          succeed = "systemd-run --unit=nixlab-test-switch --quiet /etc/nixlab-test-moved/bin/switch-to-configuration test";
        }
        {
          on = "tworker";
          desc = "the switch on tworker: its takeover waits for tmaster's retire, then restores";
          succeed = "systemd-run --unit=nixlab-test-switch --quiet /etc/nixlab-test-moved/bin/switch-to-configuration test";
        }
        {
          desc = "tmaster no longer runs it (the switch removed its unit)";
          waitUntil = "! systemctl is-active --quiet podman-mover.service";
          timeout = 120;
        }
        {
          on = "tworker";
          desc = "tworker's takeover restored the handover, and started the app";
          waitUntil = "systemctl is-active podman-mover.service";
          timeout = 300;
        }
        {
          on = "tworker";
          desc = "the same file, not a fresh one";
          succeed = "[ \"$(cat ${dataDir}/hello.txt)\" = hello ]";
        }
        {
          on = "tworker";
          desc = "the takeover says so (nixlab status reads the same file)";
          succeed = "grep -q '^mover takeover restored' /run/nixlab/handover/mover.takeover";
        }
        {
          desc = "tmaster's retire says so too, and kept nothing it didn't have to (keepOldData is the default: the old data is stamped, still there)";
          succeed = "grep -q '^mover retire retired' /run/nixlab/handover/mover.retire && [ -e ${dataDir}/.nixlab-retired ]";
        }
      ];
    }
  ];

  onFailure = [
    "systemctl status podman-mover nixlab-handover-mover nixlab-handover-retire-mover --no-pager | tail -40"
    "journalctl -u nixlab-handover-mover -u nixlab-handover-retire-mover -u podman-mover --no-pager | tail -80"
    {
      on = "tworker";
      cmd = "systemctl status podman-mover nixlab-handover-mover --no-pager | tail -40; journalctl -u nixlab-handover-mover -u podman-mover --no-pager | tail -80";
    }
  ];
}
