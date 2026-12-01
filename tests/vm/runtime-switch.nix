# NixOS VM test of the declarative runtime switch (lib/handover.nix): a
# catalog app with both sides (tests/catalog/whoami.nix, through
# extraCatalog: its image on Kubernetes with /data, its NixOS module natively
# with /var/lib/whoami, a DynamicUser) on a one-node lab with per-app backups
# to S3 (MinIO on a second machine, as in app-backups.nix). Each switch is
# what deploying the edited vars.nix does: the node switches to its new
# system, whose k3s manifests are the new render (no GitOps). Checks that:
# - on Kubernetes, a file is written into the app's volume
# - runtime = "native": the retire Job hands the volume's data over, the
#   node's takeover restores it before the app starts, and the file is
#   there natively (in the DynamicUser's directory)
# - back to Kubernetes: the node's retire step hands it back (changed
#   natively), the pod's takeover restores it, with the volume's old data
#   set aside (keepOldData), not overwritten
{
  pkgs,
  mkTestLab,
  testLib,
  allLayersOff,
}:

let
  inherit (pkgs) lib;
  labFor =
    runtime:
    mkTestLab {
      secretsFile = ./secrets.yaml;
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
        }
        // lib.optionalAttrs (runtime == "native") { inherit runtime; };
      };
    };
  labs = {
    kubernetes = labFor "kubernetes";
    native = labFor "native";
  };
  # The app's NixOS module, on the native system.
  nativeModules = map (a: a.nixos) (
    lib.filter (a: a.node == "tmaster" && a.nixos != null) (
      lib.attrValues labs.native.nixidyEnv.config.nixlab.nativeApps
    )
  );
  # Only what this lab runs: VolSync (its image is the handover's too) and
  # the snapshot controller, whoami, and alpine for reading the volume.
  images =
    let
      groups = builtins.fromJSON (builtins.readFile ./images.json);
      pick = group: names: map (n: pkgs.dockerTools.pullImage groups.${group}.${n}) names;
    in
    pick "vm-app-backups" [
      "volsync"
      "snapshot-controller"
      "alpine"
    ]
    ++ pick "vm-native-app" [ "whoami" ];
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
  # A command in a pod with the app's volume at /data, its output.
  onVolume =
    name: cmd:
    let
      overrides = builtins.toJSON {
        spec = {
          containers = [
            {
              inherit name;
              image = "docker.io/library/alpine:3.22";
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
      ${k} -n whoami run ${name} --image=docker.io/library/alpine:3.22 --restart=Never --overrides=${lib.escapeShellArg overrides} >/dev/null
      phase=""
      for _ in $(seq 150); do
        phase=$(${k} -n whoami get pod ${name} -o jsonpath='{.status.phase}')
        case "$phase" in Succeeded | Failed) break ;; esac
        sleep 2
      done
      # (Why, when it didn't run: on stderr, which the test's log shows.)
      if [ "$phase" != Succeeded ]; then
        echo "pod ${name}: $phase" >&2
        ${k} -n whoami describe pod ${name} >&2 || true
        ${k} -n whoami get events --sort-by=.lastTimestamp >&2 || true
      fi
      ${k} -n whoami logs ${name}'';
  marker = "root/homelab-backup/apps/volsync/whoami-whoami.handover";
in
testLib.mkVmTest {
  name = "nixlab-runtime-switch";
  nodeName = "tmaster";
  node =
    { config, extendModules, ... }:
    {
      imports = labs.kubernetes.modulesFor "tmaster";
      options.nixlabTest.runtime = lib.mkOption {
        type = lib.types.str;
        default = "kubernetes";
      };
      config = {
        _module.args = lib.mapAttrs (_: lib.mkDefault) (labs.kubernetes.specialArgsFor "tmaster");
        virtualisation = {
          memorySize = 4096;
          cores = 4;
          diskSize = 8192;
          emptyDiskImages = [ 8192 ];
          fileSystems."/persist" = {
            device = "/dev/vdb";
            fsType = "ext4";
            autoFormat = true;
            neededForBoot = true;
          };
        };
        system.activationScripts = {
          vmTestAgeKey.text = ''
            install -D -m 0400 ${./age-key.txt} /persist/etc/sops-nix/keys.txt
          '';
          setupSecrets.deps = [ "vmTestAgeKey" ];
          setupSecretsForUsers.deps = [ "vmTestAgeKey" ];
        };
        services.k3s.images = [ pkgs.k3s.passthru.airgap-images ] ++ images;
        # Preloaded images keep only their tag (no internet to resolve digests).
        modules.k8s.stripImageDigests = true;
        system.switch.enable = true;

        # The same machine with apps.whoami.runtime = "native" (the second
        # build): that lab's render and settings, and the app's NixOS module.
        environment.etc."nixlab-test-native" = lib.mkIf (config.nixlabTest.runtime == "kubernetes") {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.runtime = "native";
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.native.specialArgsFor "tmaster");
                }
              ]
              ++ nativeModules;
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
      name = "on Kubernetes, the app writes to its volume";
      steps = [
        {
          on = "s3";
          waitForUnit = "minio-setup.service";
        }
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        { succeed = "readlink -f /run/current-system > /tmp/kubernetes-system"; }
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
          succeed = onVolume "writer" "echo from-kubernetes > /data/hello";
          timeout = 400;
        }
        {
          succeed = "[ \"$(${onVolume "reader-1" "cat /data/hello"})\" = from-kubernetes ]";
          timeout = 400;
        }
      ];
    }
    {
      name = "runtime = \"native\": the data goes along";
      steps = [
        {
          desc = "the node switches to its native system (its takeover waits for the retire Job)";
          succeed = "/etc/nixlab-test-native/bin/switch-to-configuration test";
          timeout = 1800;
        }
        {
          desc = "the retire Job handed the volume over";
          waitUntil = "[ \"$(${k} -n whoami get jobs -l nixlab.dev/handover=retire -o jsonpath='{.items[0].status.succeeded}')\" = 1 ]";
          timeout = 600;
        }
        {
          desc = "the app runs natively, with the file, in its DynamicUser directory";
          succeed = "systemctl is-active whoami.service && [ \"$(cat /var/lib/private/whoami/hello)\" = from-kubernetes ]";
        }
        {
          desc = "the takeover says it restored the handover";
          succeed = "grep -c restored /run/nixlab/handover/whoami.takeover >/dev/null";
        }
        {
          desc = "the volume is kept, stamped as handed over";
          succeed = "s=$(${onVolume "reader-2" "cat /data/.nixlab-retired"}); echo \"stamp: $s\" >&2; case $s in *-kubernetes) ;; *) false ;; esac";
          timeout = 400;
        }
        { succeed = "echo from-native > /var/lib/private/whoami/hello"; }
      ];
    }
    {
      name = "and back to Kubernetes";
      steps = [
        {
          desc = "the node switches back (its retire step hands the data over)";
          succeed = "$(cat /tmp/kubernetes-system)/bin/switch-to-configuration test";
          timeout = 900;
        }
        {
          desc = "the pod's takeover restores it before the app starts";
          waitUntil = "${k} -n whoami rollout status deploy/whoami --timeout=10s";
          timeout = 1800;
        }
        {
          desc = "the file as it was natively";
          succeed = "[ \"$(${onVolume "reader-3" "cat /data/hello"})\" = from-native ]";
          timeout = 400;
        }
        {
          desc = "the volume's old data set aside, not overwritten (keepOldData)";
          succeed = "[ \"$(${onVolume "reader-4" "cat /data/.nixlab-retired-*/hello"})\" = from-kubernetes ]";
          timeout = 400;
        }
        {
          desc = "the node's copy is kept too, stamped";
          succeed = "grep -c native /persist/var/lib/private/whoami/.nixlab-retired >/dev/null";
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u nixlab-handover-whoami -u nixlab-handover-retire-whoami -u whoami --no-pager | tail -60"
    "${k} -n whoami get all,pvc,jobs -o wide 2>&1; ${k} -n whoami describe pods | tail -60"
    "${k} -n whoami logs -l nixlab.dev/handover=retire --tail=60 2>&1; ${k} -n whoami logs deploy/whoami -c nixlab-handover --tail=60 2>&1"
  ];
}
