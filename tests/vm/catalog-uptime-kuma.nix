# NixOS VM test of the catalog's Uptime Kuma on both runtimes, and the
# runtime switch between them with its data (lib/handover.nix): natively
# from its NixOS module (/var/lib/uptime-kuma), on Kubernetes from its
# official image (/app/data, as an unprivileged user), on a one-node lab
# with per-app backups to S3 (MinIO on a second machine, as in
# catalog-vaultwarden.nix). Each switch is what deploying the edited
# vars.nix does: the node switches to its new system, whose k3s manifests
# are the new render (no GitOps). Checks that:
# - natively its admin account is made at its first start, on localhost
#   only, and the generated password signs in (its setup page is closed); a
#   monitor is added through its API, a file written next to its data
# - runtime = "kubernetes" (the default with k3s): the node's retire step
#   hands the data over, the pod's takeover restores it before the app
#   starts, and the image runs as uid 1000 with the same data (the file, the
#   account, the monitor), pinging without holding a capability; its init container
#   makes the account on an empty volume too
# - back to runtime = "native": the retire Job hands it back (changed on
#   Kubernetes), the node's takeover restores it, and Uptime Kuma starts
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
        apps.uptime-kuma = {
          enable = true;
        }
        // lib.optionalAttrs (runtime == "native") { inherit runtime; };
      };
    };
  labs = {
    native = labFor "native";
    kubernetes = labFor "kubernetes";
  };
  # VolSync (the handover's restic) and the snapshot controller, Uptime
  # Kuma's image, and alpine for reading the volume.
  images = import ./images.nix { inherit pkgs; };
  preloaded = builtins.attrValues images.vm-catalog-uptime-kuma;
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
  ns = "${k} -n uptime-kuma";
  # A command in the app's container, its output.
  inPod = cmd: "${ns} exec deploy/uptime-kuma -c uptime-kuma -- sh -c ${lib.escapeShellArg cmd}";
  # Its API (socket.io, with its own client): signs in as "admin" with the
  # generated password (KUMA_PASSWORD_FILE), then adds a monitor named
  # KUMA_ADD, or prints its monitors' names. Run from its app directory.
  kumaJs = ''
    const { io } = require("socket.io-client");
    const password = require("fs").readFileSync(process.env.KUMA_PASSWORD_FILE, "utf8").trim();
    const socket = io("http://127.0.0.1:3001", { transports: ["websocket"] });
    const fail = (msg) => {
      console.error(msg);
      process.exit(1);
    };
    setTimeout(() => fail("timed out"), 120000);
    // (A call made before its handlers are there gets no answer: made again.)
    const login = () =>
      socket.timeout(5000).emitWithAck("login", { username: "admin", password, token: "" }).catch(login);
    if (!process.env.KUMA_ADD)
      socket.on("monitorList", (list) => {
        console.log(Object.values(list).map((m) => m.name).join("\n"));
        process.exit(0);
      });
    socket.once("connect", async () => {
      const res = await login();
      if (!res.ok) fail("login: " + res.msg);
      if (!process.env.KUMA_ADD) return;
      const added = await socket.timeout(60000).emitWithAck("add", {
        type: "http",
        name: process.env.KUMA_ADD,
        url: "http://127.0.0.1:3001",
        method: "GET",
        interval: 60,
        retryInterval: 60,
        resendInterval: 0,
        maxretries: 0,
        timeout: 48,
        accepted_statuscodes: ["200-299"],
        notificationIDList: {},
        conditions: [],
        kafkaProducerBrokers: [],
        kafkaProducerSaslOptions: {},
        rabbitmqNodes: [],
      });
      if (!added.ok) fail("add: " + added.msg);
      process.exit(0);
    });
  '';
  nativeKuma =
    vars:
    "cd ${pkgs.uptime-kuma}/lib/node_modules/uptime-kuma && env KUMA_PASSWORD_FILE=/run/secrets/nixlab-uptime-kuma-admin-account-password ${vars} ${pkgs.nodejs}/bin/node -e ${lib.escapeShellArg kumaJs}";
  podKuma =
    vars:
    "${ns} exec deploy/uptime-kuma -c uptime-kuma -- env KUMA_PASSWORD_FILE=/nixlab/secrets/admin-account/password ${vars} node -e ${lib.escapeShellArg kumaJs}";
  # Its admin step's pod on an empty volume: the init container alone, as
  # the Deployment has it, with an emptyDir for its data.
  freshPod = lib.escapeShellArg ''
    {apiVersion: "v1", kind: "Pod", metadata: {name: "fresh", namespace: "uptime-kuma"},
     spec: (.spec.template.spec
       | .restartPolicy = "Never"
       | .containers = [.initContainers[] | select(.name == "admin")]
       | del(.initContainers)
       | .volumes |= map(if .name == "uptime-kuma-app-data" then {name, emptyDir: {}} else . end))}
  '';
  # A command in a pod with the app's volume at /data, its output.
  onVolume =
    name: cmd:
    let
      overrides = builtins.toJSON {
        spec = {
          containers = [
            {
              inherit name;
              image = images.vm-catalog-uptime-kuma.alpine.ref;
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
              persistentVolumeClaim.claimName = "uptime-kuma-app-data";
            }
          ];
        };
      };
    in
    ''
      ${ns} delete pod ${name} --ignore-not-found --wait >/dev/null
      ${ns} run ${name} --image=${images.vm-catalog-uptime-kuma.alpine.ref} --restart=Never --overrides=${lib.escapeShellArg overrides} >/dev/null
      phase=""
      for _ in $(seq 150); do
        phase=$(${ns} get pod ${name} -o jsonpath='{.status.phase}')
        case "$phase" in Succeeded | Failed) break ;; esac
        sleep 2
      done
      if [ "$phase" != Succeeded ]; then
        echo "pod ${name}: $phase" >&2
        ${ns} describe pod ${name} >&2 || true
      fi
      ${ns} logs ${name}'';
  marker = "root/homelab-backup/apps/volsync/uptime-kuma-uptime-kuma.handover";
  dir = "/var/lib/uptime-kuma";
  # (Reading all of its input: grep -q stopping early would fail the pipe.)
  made = ''grep -F 'uptime-kuma admin: made the account "admin"' >/dev/null'';
in
testLib.mkVmTest {
  name = "nixlab-catalog-uptime-kuma";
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
        ];

        # The same machine with Uptime Kuma on Kubernetes (the second
        # build): that lab's render and settings; its NixOS module (imported
        # natively) off.
        environment.etc."nixlab-test-kubernetes" = lib.mkIf (config.nixlabTest.runtime == "native") {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.runtime = "kubernetes";
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.kubernetes.specialArgsFor "tmaster");
                  services.uptime-kuma.enable = lib.mkForce false;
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
      name = "natively, Uptime Kuma runs from its NixOS module";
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
          waitForUnit = "uptime-kuma.service";
          timeout = 900;
        }
        {
          waitUntil = "curl -fsS -o /dev/null http://127.0.0.1:3001/";
          timeout = 300;
        }
        {
          desc = "its admin account was made at its first start, with Uptime Kuma on localhost only";
          succeed = "journalctl -u uptime-kuma --no-pager | ${made} && journalctl -u uptime-kuma --no-pager | grep -E 'Listening on: +http://127\\.0\\.0\\.1:3001' >/dev/null && test -e ${dir}/.nixlab-admin";
        }
        {
          desc = "the generated password signs in (its setup page is closed); a wrong one doesn't";
          succeed = nativeKuma "KUMA_ADD=from-native";
          timeout = 180;
        }
        { fail = nativeKuma "KUMA_PASSWORD_FILE=/dev/null"; }
        {
          desc = "its takeover found nothing to take, and said where its data lives";
          on = "s3";
          waitUntil = "${mc} ls ${marker}/snapshots/ | grep -c . >/dev/null";
          timeout = 300;
        }
        {
          desc = "a file next to its data";
          succeed = "test -s ${dir}/kuma.db && echo from-native > ${dir}/hello";
        }
      ];
    }
    {
      name = "on Kubernetes (its image): the data goes along";
      steps = [
        {
          desc = "the node switches to the system with Uptime Kuma on Kubernetes (its retire step hands the data over)";
          succeed = "/etc/nixlab-test-kubernetes/bin/switch-to-configuration test";
          timeout = 900;
        }
        {
          desc = "the pod's takeover restores it before the app starts";
          waitUntil = "${ns} rollout status deploy/uptime-kuma --timeout=10s";
          timeout = 1800;
        }
        {
          desc = "the native side is gone";
          fail = "systemctl is-active uptime-kuma.service";
        }
        {
          desc = "it answers, as uid 1000";
          waitUntil = inPod "curl -fsS -o /dev/null http://127.0.0.1:3001/";
          timeout = 300;
        }
        { succeed = "[ \"$(${inPod "id -u"})\" = 1000 ]"; }
        {
          desc = "its account came along (its init container found it done), and its monitor";
          succeed = "${podKuma ""} | grep -x from-native >/dev/null && ! ${ns} logs deploy/uptime-kuma -c admin | grep 'first start' >/dev/null";
          timeout = 180;
        }
        {
          desc = "with the file, and it can write its data (the restored files are its user's)";
          succeed = "[ \"$(${inPod "cat /app/data/hello"})\" = from-native ] && ${inPod "echo from-kubernetes > /app/data/hello"}";
        }
        {
          desc = "it pings without holding a capability (ICMP sockets for its group)";
          succeed = "${inPod "grep -qE '^CapEff:[[:space:]]+0+$' /proc/1/status"} && ${inPod "ping -c 1 -W 5 127.0.0.1"}";
        }
        {
          succeed = podKuma "KUMA_ADD=from-kubernetes";
          timeout = 180;
        }
        {
          desc = "on an empty volume its init container makes the account, from its image, as uid 1000";
          succeed = "${ns} get deploy uptime-kuma -o json | jq ${freshPod} | ${ns} apply -f -";
        }
        {
          waitUntil = "[ \"$(${ns} get pod fresh -o jsonpath='{.status.phase}')\" = Succeeded ]";
          timeout = 600;
        }
        { succeed = "${ns} logs fresh | ${made} && ${ns} delete pod fresh --wait"; }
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
          waitForUnit = "uptime-kuma.service";
          timeout = 900;
        }
        {
          waitUntil = "curl -fsS -o /dev/null http://127.0.0.1:3001/";
          timeout = 300;
        }
        {
          desc = "with the file as it was on Kubernetes, the account and both monitors (its NixOS package may be older than its image: Uptime Kuma starts on the newer database)";
          succeed = "[ \"$(cat ${dir}/hello)\" = from-kubernetes ] && out=$(${nativeKuma ""}) && grep -x from-native <<< \"$out\" >/dev/null && grep -x from-kubernetes <<< \"$out\" >/dev/null";
          timeout = 180;
        }
        {
          desc = "the takeover says it restored the handover";
          succeed = "grep -c restored /run/nixlab/handover/uptime-kuma.takeover >/dev/null";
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
    "journalctl -u nixlab-handover-uptime-kuma -u nixlab-handover-retire-uptime-kuma -u uptime-kuma --no-pager | tail -80"
    "${ns} get all,pvc,jobs -o wide 2>&1; ${ns} describe pods | tail -80"
    "${ns} logs -l nixlab.dev/handover=retire --tail=60 2>&1; ${ns} logs deploy/uptime-kuma --all-containers --tail=60 2>&1; ${ns} logs fresh 2>&1 | tail -40"
  ];
}
