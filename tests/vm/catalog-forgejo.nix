# NixOS VM test of the catalog's Forgejo on both runtimes, and the runtime
# switch between them with its data (lib/handover.nix): natively from its
# NixOS module (/var/lib/forgejo), on Kubernetes from its official Helm
# chart (/data, as an unprivileged user, SQLite on both sides), on a
# one-node lab with per-app backups to S3 (an S3 target on a second machine:
# s3.nix). Each switch is what deploying the edited vars.nix does: the node
# switches to its new system, whose k3s manifests are the new render (no
# GitOps). Checks that:
# - natively the install page is never open (INSTALL_LOCK), the "nixlab"
#   admin account is made with a generated password that signs in; a file
#   written next to its data
# - runtime = "kubernetes" (the default with k3s): the node's retire step
#   hands the data over, the pod's takeover restores it before the app
#   starts, and the chart runs as uid 1000 with the same data (the file,
#   the account), with no capability held; its own sidecar makes the
#   account again on an empty volume too
# - back to runtime = "native": the retire Job hands it back (changed on
#   Kubernetes), the node's takeover restores it, and Forgejo starts with it
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
  allLayersOff,
  s3,
}:

let
  inherit (pkgs) lib;
  labFor =
    runtime:
    mkVmLab {
      overrides = allLayersOff // {
        nodes.tmaster.address = "192.168.1.2";
        backups = {
          target = "s3://homelab-backup@us-east-1/apps";
          s3Endpoint = "http://192.168.1.1:9000";
          apps.enable = true;
        };
        apps.forgejo = {
          enable = true;
        }
        // lib.optionalAttrs (runtime == "native") { inherit runtime; };
      };
    };
  labs = {
    native = labFor "native";
    kubernetes = labFor "kubernetes";
  };
  # VolSync (the handover's restic) and the snapshot controller, and
  # Forgejo's image (the chart's, pinned the same way: pins/default.nix).
  images = import ./images.nix { inherit pkgs; };
  preloaded = builtins.attrValues images.vm-catalog-forgejo;
  inherit (s3) mc;
  k = "k3s kubectl";
  ns = "${k} -n forgejo";
  # A command in the main container, its output.
  inPod = cmd: "${ns} exec deploy/forgejo -c forgejo -- sh -c ${lib.escapeShellArg cmd}";
  # A command in the sidecar (the only one with the admin-account Secret
  # mounted, and the same image, so the same curl and forgejo binary).
  inOps = cmd: "${ns} exec deploy/forgejo -c ops -- sh -c ${lib.escapeShellArg cmd}";
  api = "http://127.0.0.1:3000/api/v1";
  # Signs in as "nixlab" with the given password: 0 if it worked, 1 (curl
  # -f) if it didn't.
  login = passwordExpr: ''curl -fsS -u "nixlab:${passwordExpr}" -o /dev/null ${api}/user'';
  wrongLogin = ''! curl -fsS -u "nixlab:wrong" -o /dev/null ${api}/user'';
  marker = "root/homelab-backup/apps/volsync/forgejo-forgejo.handover";
  dir = "/var/lib/forgejo";
  # Exactly one admin, "nixlab": the chart's own bootstrap (gitea_admin,
  # with no password) is off, and nothing else makes one.
  oneAdmin =
    adminList:
    "n=$(${adminList} | tail -n +2 | grep -c .); [ \"$n\" = 1 ] && ${adminList} | tail -n +2 | awk '{print $2}' | grep -qx nixlab";
  adminListNative = "su -s ${pkgs.runtimeShell} forgejo -c 'FORGEJO_WORK_DIR=${dir} FORGEJO_CUSTOM=${dir}/custom HOME=${dir} forgejo admin user list --admin' ";
  adminListPod = inPod "forgejo admin user list --admin";
in
testLib.mkVmTest {
  name = "nixlab-catalog-forgejo";
  nodeName = "tmaster";
  node =
    { config, extendModules, ... }:
    {
      imports = [
        (vmNode labs.native "tmaster" {
          memory = 4096;
          cores = 4;
          diskSize = 8192;
          persist = 8192;
          images = preloaded;
        })
      ];
      options.nixlabTest.runtime = lib.mkOption {
        type = lib.types.str;
        default = "native";
      };
      config = {
        _module.args = lib.mapAttrs (_: lib.mkDefault) (labs.native.specialArgsFor "tmaster");
        # Preloaded images keep only their tag (no internet to resolve digests).
        modules.k8s.stripImageDigests = true;
        system.switch.enable = true;
        environment.systemPackages = [
          pkgs.curl
          pkgs.jq
          # For adminList below: the same binary forgejo.service runs.
          pkgs.forgejo
        ];

        # The same machine with Forgejo on Kubernetes (the second build):
        # that lab's render and settings; its NixOS module (imported
        # natively) off.
        environment.etc."nixlab-test-kubernetes" = lib.mkIf (config.nixlabTest.runtime == "native") {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.runtime = "kubernetes";
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.kubernetes.specialArgsFor "tmaster");
                  services.forgejo.enable = lib.mkForce false;
                }
              ];
            }).config.system.build.toplevel;
        };
      };
    };

  # The S3 target (s3.nix), up and set up before tmaster boots: its
  # takeover at boot writes the handover marker there.
  extraNodes.s3 = s3.node;
  startFirst = s3.ready;

  subtests = [
    {
      name = "natively, Forgejo runs from its NixOS module";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        { succeed = "readlink -f /run/current-system > /tmp/native-system"; }
        {
          waitForUnit = "forgejo.service";
          timeout = 900;
        }
        {
          waitUntil = "curl -fsS -o /dev/null http://127.0.0.1:3000/api/healthz";
          timeout = 300;
        }
        {
          desc = "its install page was never open: INSTALL_LOCK is the NixOS module's own default";
          succeed = "url=$(curl -fsS -o /dev/null -L -w '%{url_effective}' http://127.0.0.1:3000/); case \"$url\" in */install) false;; *) true;; esac";
        }
        {
          desc = "the \"nixlab\" admin account was made (forgejo-admin.service, on every start), with a generated password; a wrong one doesn't sign in";
          # A oneshot, no RemainAfterExit: it's "inactive" again once done
          # (waitForUnit would fail on that), so wait for its Result instead.
          waitUntil = "[ \"$(systemctl show -P Result forgejo-admin.service)\" = success ]";
          timeout = 300;
        }
        {
          waitUntil = login ''"$(cat /run/secrets/nixlab-forgejo-admin-account-password)"'';
          timeout = 180;
        }
        { succeed = wrongLogin; }
        {
          desc = "exactly one admin, \"nixlab\" (no stray account with no password)";
          succeed = oneAdmin adminListNative;
        }
        {
          desc = "its takeover found nothing to take, and said where its data lives";
          on = "s3";
          waitUntil = "${mc} ls ${marker}/snapshots/ | grep -c . >/dev/null";
          timeout = 300;
        }
        {
          desc = "a file next to its data";
          succeed = "echo from-native > ${dir}/hello";
        }
      ];
    }
    {
      name = "on Kubernetes (its chart): the data goes along";
      steps = [
        {
          desc = "the node switches to the system with Forgejo on Kubernetes (its retire step hands the data over)";
          succeed = "/etc/nixlab-test-kubernetes/bin/switch-to-configuration test";
          timeout = 900;
        }
        {
          desc = "the pod's takeover restores it before the app starts";
          waitUntil = "${ns} rollout status deploy/forgejo --timeout=10s";
          timeout = 1800;
        }
        {
          desc = "the native side is gone";
          fail = "systemctl is-active forgejo.service";
        }
        {
          desc = "it answers, as uid 1000";
          waitUntil = inPod "curl -fsS -o /dev/null http://127.0.0.1:3000/api/healthz";
          timeout = 300;
        }
        { succeed = "[ \"$(${inPod "id -u"})\" = 1000 ]"; }
        {
          desc = "with the file, and it can write its data (the restored files are its user's)";
          succeed = "[ \"$(${inPod "cat /data/hello"})\" = from-native ] && ${inPod "echo from-kubernetes > /data/hello"}";
        }
        {
          desc = "it holds no capability";
          succeed = inPod "grep -qE '^CapEff:[[:space:]]+0+$' /proc/1/status";
        }
        {
          desc = "the generated password still signs in: its own sidecar makes the account again";
          # The admin-account Secret is only mounted in the sidecar (the
          # main container never reads it): the login itself still goes
          # to the app's own port, shared with every container in the pod.
          waitUntil = inOps (login ''"$(cat /nixlab/secrets/admin-account/password)"'');
          timeout = 300;
        }
        {
          desc = "exactly one admin, \"nixlab\": the chart's own bootstrap (gitea_admin, no password) is off";
          succeed = oneAdmin adminListPod;
        }
      ];
    }
    {
      name = "and back natively";
      steps = [
        {
          desc = "the node switches back (its takeover waits for the retire Job)";
          succeed = "$(cat /tmp/native-system)/bin/switch-to-configuration test";
          timeout = 1800;
        }
        {
          desc = "the retire Job handed the volume over";
          waitUntil = "[ \"$(${ns} get jobs -l nixlab.dev/handover=retire -o jsonpath='{.items[0].status.succeeded}')\" = 1 ]";
          timeout = 600;
        }
        {
          waitForUnit = "forgejo.service";
          timeout = 900;
        }
        {
          waitUntil = "curl -fsS -o /dev/null http://127.0.0.1:3000/api/healthz";
          timeout = 300;
        }
        {
          desc = "with the file as it was on Kubernetes";
          succeed = "[ \"$(cat ${dir}/hello)\" = from-kubernetes ]";
        }
        {
          desc = "and the account";
          waitUntil = login ''"$(cat /run/secrets/nixlab-forgejo-admin-account-password)"'';
          timeout = 180;
        }
        {
          desc = "the takeover says it restored the handover";
          succeed = "grep -c restored /run/nixlab/handover/forgejo.takeover >/dev/null";
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u nixlab-handover-forgejo -u nixlab-handover-retire-forgejo -u forgejo -u forgejo-admin -u forgejo-mirrors --no-pager | tail -80"
    "${ns} get all,pvc,jobs -o wide 2>&1; ${ns} describe pods | tail -80"
    "${ns} logs -l nixlab.dev/handover=retire --tail=60 2>&1; ${ns} logs deploy/forgejo --all-containers --tail=60 2>&1"
  ];
}
