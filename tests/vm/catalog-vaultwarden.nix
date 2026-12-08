# NixOS VM test of the catalog's Vaultwarden on both runtimes, and the
# runtime switch between them with its data (modules/apps/handover): natively
# from its NixOS module (/var/lib/vaultwarden), on Kubernetes from its
# official image (/data, as an unprivileged user), on a one-node lab with
# per-app backups to S3 (MinIO on a second machine, as in
# runtime-switch.nix). Each switch is what deploying the edited vars.nix
# does: the node switches to its new system, whose k3s manifests are the
# new render (no GitOps). Checks that:
# - natively it answers, its admin page is disabled (no admin token), and a
#   file is written next to its own data (its database, its key)
# - runtime = "kubernetes" (the default with k3s): the node's retire step
#   hands the data over, the pod's takeover restores it before the app
#   starts, and the image runs as uid 1000 with the same data (the file,
#   and the same key: Vaultwarden kept its own, not a new one), the admin
#   page disabled there too
# - back to runtime = "native": the retire Job hands it back (changed on
#   Kubernetes), the node's takeover restores it, and Vaultwarden starts
#   with it
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
  allLayersOff,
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
        apps.vaultwarden = {
          enable = true;
          # (VPN-only by default: this lab has no VPN.)
          exposure = "lan";
        }
        // lib.optionalAttrs (runtime == "native") { inherit runtime; };
      };
    };
  labs = {
    native = labFor "native";
    kubernetes = labFor "kubernetes";
  };
  # VolSync (the handover's restic) and the snapshot controller,
  # Vaultwarden's image, and alpine for reading the volume.
  images = import ./images.nix { inherit pkgs; };
  preloaded = builtins.attrValues images.vm-catalog-vaultwarden;
  mc = "${pkgs.minio-client}/bin/mc --config-dir /root/.mc";
  # The cluster's key: everything but deleting, restic's lock files aside
  # (as app-backups.nix).
  writerPolicy = pkgs.writeText "writer.json" (
    builtins.toJSON {
      Version = "2012-10-17";
      Statement = [
        {
          Effect = "Allow";
          Action = [
            "s3:ListBucket"
            "s3:GetBucketLocation"
          ];
          Resource = [ "arn:aws:s3:::homelab-backup" ];
        }
        {
          Effect = "Allow";
          Action = [
            "s3:GetObject"
            "s3:PutObject"
          ];
          Resource = [ "arn:aws:s3:::homelab-backup/*" ];
        }
        {
          Effect = "Allow";
          Action = [ "s3:DeleteObject" ];
          Resource = [ "arn:aws:s3:::homelab-backup/*/locks/*" ];
        }
      ];
    }
  );
  k = "k3s kubectl";
  # A command in the app's container, its output.
  inPod =
    cmd:
    "${k} -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- sh -c ${lib.escapeShellArg cmd}";
  # A command in a pod with the app's volume at /data, its output.
  onVolume =
    name: cmd:
    let
      overrides = builtins.toJSON {
        spec = {
          containers = [
            {
              inherit name;
              image = images.vm-catalog-vaultwarden.alpine.ref;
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
              persistentVolumeClaim.claimName = "vaultwarden-data";
            }
          ];
        };
      };
    in
    ''
      ${k} -n vaultwarden delete pod ${name} --ignore-not-found --wait >/dev/null
      ${k} -n vaultwarden run ${name} --image=${images.vm-catalog-vaultwarden.alpine.ref} --restart=Never --overrides=${lib.escapeShellArg overrides} >/dev/null
      phase=""
      for _ in $(seq 150); do
        phase=$(${k} -n vaultwarden get pod ${name} -o jsonpath='{.status.phase}')
        case "$phase" in Succeeded | Failed) break ;; esac
        sleep 2
      done
      if [ "$phase" != Succeeded ]; then
        echo "pod ${name}: $phase" >&2
        ${k} -n vaultwarden describe pod ${name} >&2 || true
      fi
      ${k} -n vaultwarden logs ${name}'';
  marker = "root/homelab-backup/apps/volsync/vaultwarden-vaultwarden.handover";
  # Its admin page, without an admin token: disabled.
  adminClosed = ''grep -q "admin panel is disabled"'';
  dir = "/var/lib/vaultwarden";
in
testLib.mkVmTest {
  name = "nixlab-catalog-vaultwarden";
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
        environment.systemPackages = [ pkgs.curl ];

        # The same machine with Vaultwarden on Kubernetes (the second
        # build): that lab's render and settings; its NixOS module (imported
        # natively) off.
        environment.etc."nixlab-test-kubernetes" = lib.mkIf (config.nixlabTest.runtime == "native") {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.runtime = "kubernetes";
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.kubernetes.specialArgsFor "tmaster");
                  services.vaultwarden.enable = lib.mkForce false;
                }
              ];
            }).config.system.build.toplevel;
        };
      };
    };

  extraNodes.s3 = {
    services.minio = {
      enable = true;
      # Marked insecure (known vulnerabilities, upstream gone source-only):
      # fine for a throwaway test machine on the test network.
      package = pkgs.minio.overrideAttrs (o: {
        meta = o.meta // {
          knownVulnerabilities = [ ];
        };
      });
      rootCredentialsFile = pkgs.writeText "minio-root" ''
        MINIO_ROOT_USER=minio-admin
        MINIO_ROOT_PASSWORD=minio-admin-secret
      '';
    };
    systemd.services.minio-setup = {
      wantedBy = [ "multi-user.target" ];
      after = [ "minio.service" ];
      requires = [ "minio.service" ];
      path = [ pkgs.getent ];
      environment.MC_CONFIG_DIR = "/var/lib/minio-setup/mc";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        for _ in $(seq 60); do
          ${mc} alias set root http://localhost:9000 minio-admin minio-admin-secret && break
          sleep 1
        done
        ${mc} mb --ignore-existing root/homelab-backup
        ${mc} admin policy create root writer ${writerPolicy}
        ${mc} admin user add root volsync-test volsync-test-secret
        ${mc} admin policy attach root writer --user volsync-test || ${mc} admin user info root volsync-test | grep -q writer
      '';
    };
    networking.firewall.allowedTCPPorts = [ 9000 ];
  };

  subtests = [
    {
      name = "natively, Vaultwarden runs from its NixOS module";
      steps = [
        {
          on = "s3";
          waitForUnit = "minio-setup.service";
        }
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        { succeed = "readlink -f /run/current-system > /tmp/native-system"; }
        {
          waitForUnit = "vaultwarden.service";
          timeout = 600;
        }
        {
          waitUntil = "curl -fsS http://127.0.0.1:8222/alive";
          timeout = 300;
        }
        {
          desc = "its admin page is disabled (no admin token)";
          succeed = "curl -s http://127.0.0.1:8222/admin | ${adminClosed}";
        }
        {
          desc = "its takeover found nothing to take, and said where its data lives";
          on = "s3";
          waitUntil = "${mc} ls ${marker}/snapshots/ | grep -c . >/dev/null";
          timeout = 300;
        }
        {
          desc = "its own data in its state (its key, made at its first start), not elsewhere";
          waitUntil = "test -s ${dir}/rsa_key.pem";
          timeout = 120;
        }
        { fail = "test -e /var/lib/bitwarden_rs/rsa_key.pem"; }
        {
          desc = "a file next to it";
          succeed = "sha256sum < ${dir}/rsa_key.pem > /tmp/key && echo from-native > ${dir}/hello";
        }
      ];
    }
    {
      name = "on Kubernetes (its image): the data goes along";
      steps = [
        {
          desc = "the node switches to the system with Vaultwarden on Kubernetes (its retire step hands the data over)";
          succeed = "/etc/nixlab-test-kubernetes/bin/switch-to-configuration test";
          timeout = 900;
        }
        {
          desc = "the pod's takeover restores it before the app starts";
          waitUntil = "${k} -n vaultwarden rollout status deploy/vaultwarden --timeout=10s";
          timeout = 1800;
        }
        {
          desc = "the native side is gone";
          fail = "systemctl is-active vaultwarden.service";
        }
        {
          desc = "it answers, as uid 1000, with its admin page disabled";
          waitUntil = inPod "curl -fsS http://127.0.0.1:8222/alive";
          timeout = 300;
        }
        { succeed = "[ \"$(${inPod "id -u"})\" = 1000 ]"; }
        { succeed = "${inPod "curl -s http://127.0.0.1:8222/admin"} | ${adminClosed}"; }
        {
          desc = "with the file, and its own key (not a new one)";
          succeed = "[ \"$(${inPod "cat /data/hello"})\" = from-native ] && [ \"$(${inPod "sha256sum < /data/rsa_key.pem"})\" = \"$(cat /tmp/key)\" ]";
        }
        {
          desc = "it can write its data (the restored files are its user's)";
          succeed = inPod "echo from-kubernetes > /data/hello";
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
          waitUntil = "[ \"$(${k} -n vaultwarden get jobs -l nixlab.dev/handover=retire -o jsonpath='{.items[0].status.succeeded}')\" = 1 ]";
          timeout = 600;
        }
        {
          waitForUnit = "vaultwarden.service";
          timeout = 600;
        }
        {
          waitUntil = "curl -fsS http://127.0.0.1:8222/alive";
          timeout = 300;
        }
        {
          desc = "with the file as it was on Kubernetes, and its key";
          succeed = "[ \"$(cat ${dir}/hello)\" = from-kubernetes ] && [ \"$(sha256sum < ${dir}/rsa_key.pem)\" = \"$(cat /tmp/key)\" ]";
        }
        {
          desc = "the takeover says it restored the handover";
          succeed = "grep -c restored /run/nixlab/handover/vaultwarden.takeover >/dev/null";
        }
        {
          desc = "the volume is kept, stamped as handed over";
          succeed = "s=$(${onVolume "reader" "cat /data/.nixlab-retired"}); echo \"stamp: $s\" >&2; case $s in *-kubernetes) ;; *) false ;; esac";
          timeout = 400;
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u nixlab-handover-vaultwarden -u nixlab-handover-retire-vaultwarden -u vaultwarden --no-pager | tail -60"
    "${k} -n vaultwarden get all,pvc,jobs -o wide 2>&1; ${k} -n vaultwarden describe pods | tail -60"
    "${k} -n vaultwarden logs -l nixlab.dev/handover=retire --tail=60 2>&1; ${k} -n vaultwarden logs deploy/vaultwarden --all-containers --tail=60 2>&1"
  ];
}
