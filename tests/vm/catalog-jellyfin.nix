# NixOS VM test of the catalog's Jellyfin on both runtimes, and the
# runtime switch between them with its data (lib/handover.nix): natively
# from its NixOS module (/var/lib/jellyfin), on Kubernetes from its
# official image (/config, as an unprivileged user), on a one-node lab
# with per-app backups to S3 (an S3 target on a second machine: s3.nix). Each
# switch is what deploying the edited vars.nix does: the node switches to
# its new system, whose k3s manifests are the new render (no GitOps).
# Checks that:
# - natively its admin account is made at its first start, on localhost
#   only, and the generated password signs in (its setup wizard is
#   closed); a file written next to its data
# - runtime = "kubernetes" (the default with k3s): the node's retire step
#   hands the data over, the pod's takeover restores it before the app
#   starts, and the image runs as uid 1000 with the same data (the file,
#   the account), with no capability held; its init container makes the
#   account on an empty volume too
# - back to runtime = "native": the retire Job hands it back (changed on
#   Kubernetes), the node's takeover restores it, and Jellyfin starts
#   with it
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
        apps.jellyfin = {
          enable = true;
        }
        // lib.optionalAttrs (runtime == "native") { inherit runtime; };
      };
    };
  labs = {
    native = labFor "native";
    kubernetes = labFor "kubernetes";
  };
  # VolSync (the handover's restic) and the snapshot controller, Jellyfin's
  # image, and alpine for reading the volume.
  images = import ./images.nix { inherit pkgs; };
  preloaded = builtins.attrValues images.vm-catalog-jellyfin;
  inherit (s3) mc;
  k = "k3s kubectl";
  ns = "${k} -n jellyfin";
  # A command in the app's container, its output.
  inPod = cmd: "${ns} exec deploy/jellyfin -c jellyfin -- sh -c ${lib.escapeShellArg cmd}";
  # Its own REST API: signs in as "admin" with the given password, the
  # HTTP status only (200 it worked, 401 it didn't).
  auth = "http://127.0.0.1:8096/Users/AuthenticateByName";
  # nixpkgs' own jellyfin (12.x): AuthenticateByName builds its
  # AuthenticationRequest.App straight from the client identity in this
  # header (never the request body - there's no "App" field in the DTO
  # at all), and throws ArgumentNullException before even checking the
  # password if it's missing. The *standard* Authorization header, not
  # the legacy X-Emby-Authorization one: AuthorizationContext only falls
  # back to X-Emby-Authorization when EnableLegacyAuthorization is on,
  # which nixpkgs' default config leaves off, so that header is silently
  # ignored. One place other Jellyfin-API callers (if any) should reuse.
  mediaBrowserAuth = ''-H 'Authorization: MediaBrowser Client="test", Device="test", DeviceId="test", Version="10.11.11"' '';
  login =
    passwordExpr:
    ''code=$(password=${passwordExpr}; body=$(printf '{"Username":"admin","Pw":"%s"}' "$password"); curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' ${mediaBrowserAuth} -d "$body" ${auth}); [ "$code" = 200 ]'';
  wrongLogin = ''code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' ${mediaBrowserAuth} -d '{"Username":"admin","Pw":"wrong"}' ${auth}); [ "$code" = 401 ]'';
  # Its admin step's pod on an empty volume: the init container alone, as
  # the Deployment has it, with an emptyDir for its data.
  freshPod = lib.escapeShellArg ''
    {apiVersion: "v1", kind: "Pod", metadata: {name: "fresh", namespace: "jellyfin"},
     spec: (.spec.template.spec
       | .restartPolicy = "Never"
       | .containers = [.initContainers[] | select(.name == "admin")]
       | del(.initContainers)
       | .volumes |= map(if .name == "jellyfin-var-lib-jellyfin" then {name, emptyDir: {}} else . end))}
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
              image = images.vm-catalog-jellyfin.alpine.ref;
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
              persistentVolumeClaim.claimName = "jellyfin-var-lib-jellyfin";
            }
          ];
        };
      };
    in
    ''
      ${ns} delete pod ${name} --ignore-not-found --wait >/dev/null
      ${ns} run ${name} --image=${images.vm-catalog-jellyfin.alpine.ref} --restart=Never --overrides=${lib.escapeShellArg overrides} >/dev/null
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
  marker = "root/homelab-backup/apps/volsync/jellyfin-jellyfin.handover";
  dir = "/var/lib/jellyfin";
  # (Reading all of its input: grep -q stopping early would fail the pipe.)
  made = ''grep -F 'jellyfin admin: made the account "admin"' >/dev/null'';
in
testLib.mkVmTest {
  name = "nixlab-catalog-jellyfin";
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

        # The same machine with Jellyfin on Kubernetes (the second
        # build): that lab's render and settings; its NixOS module
        # (imported natively) off.
        environment.etc."nixlab-test-kubernetes" = lib.mkIf (config.nixlabTest.runtime == "native") {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.runtime = "kubernetes";
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.kubernetes.specialArgsFor "tmaster");
                  services.jellyfin.enable = lib.mkForce false;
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
      name = "natively, Jellyfin runs from its NixOS module";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        { succeed = "readlink -f /run/current-system > /tmp/native-system"; }
        {
          waitForUnit = "jellyfin.service";
          timeout = 900;
        }
        {
          waitUntil = "curl -fsS -o /dev/null http://127.0.0.1:8096/health";
          timeout = 300;
        }
        {
          desc = "its admin account was made at its first start, with Jellyfin on localhost only";
          succeed = "journalctl -u jellyfin --no-pager | ${made} && test -e ${dir}/.nixlab-admin";
        }
        {
          desc = "the generated password signs in (its setup wizard is closed); a wrong one doesn't";
          # Its health path answers before its REST API is fully up
          # (its own user manager, migrations): retried, not just once.
          waitUntil = login ''"$(cat /run/secrets/nixlab-jellyfin-admin-account-password)"'';
          timeout = 180;
        }
        { succeed = wrongLogin; }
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
      name = "on Kubernetes (its image): the data goes along";
      steps = [
        {
          desc = "the node switches to the system with Jellyfin on Kubernetes (its retire step hands the data over)";
          succeed = "/etc/nixlab-test-kubernetes/bin/switch-to-configuration test";
          timeout = 900;
        }
        {
          desc = "the pod's takeover restores it before the app starts";
          waitUntil = "${ns} rollout status deploy/jellyfin --timeout=10s";
          timeout = 1800;
        }
        {
          desc = "the native side is gone";
          fail = "systemctl is-active jellyfin.service";
        }
        {
          desc = "it answers, as uid 1000";
          waitUntil = inPod "curl -fsS -o /dev/null http://127.0.0.1:8096/health";
          timeout = 300;
        }
        { succeed = "[ \"$(${inPod "id -u"})\" = 1000 ]"; }
        {
          desc = "its account came along (its init container found it done)";
          succeed = "! ${ns} logs deploy/jellyfin -c admin | grep 'first start' >/dev/null";
          timeout = 180;
        }
        {
          desc = "with the file, and it can write its data (the restored files are its user's)";
          succeed = "[ \"$(${inPod "cat /config/hello"})\" = from-native ] && ${inPod "echo from-kubernetes > /config/hello"}";
        }
        {
          desc = "it holds no capability";
          succeed = inPod "grep -qE '^CapEff:[[:space:]]+0+$' /proc/1/status";
        }
        {
          desc = "the generated password still signs in";
          waitUntil = inPod (login ''"$(cat /nixlab/secrets/admin-account/password)"'');
          timeout = 180;
        }
        {
          desc = "on an empty volume its init container makes the account, from its image, as uid 1000";
          succeed = "${ns} get deploy jellyfin -o json | jq ${freshPod} | ${ns} apply -f -";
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
          waitForUnit = "jellyfin.service";
          timeout = 900;
        }
        {
          waitUntil = "curl -fsS -o /dev/null http://127.0.0.1:8096/health";
          timeout = 300;
        }
        {
          desc = "with the file as it was on Kubernetes";
          succeed = "[ \"$(cat ${dir}/hello)\" = from-kubernetes ]";
        }
        {
          desc = "and the account";
          waitUntil = login ''"$(cat /run/secrets/nixlab-jellyfin-admin-account-password)"'';
          timeout = 180;
        }
        {
          desc = "the takeover says it restored the handover";
          succeed = "grep -c restored /run/nixlab/handover/jellyfin.takeover >/dev/null";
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
    "journalctl -u nixlab-handover-jellyfin -u nixlab-handover-retire-jellyfin -u jellyfin --no-pager | tail -80"
    "${ns} get all,pvc,jobs -o wide 2>&1; ${ns} describe pods | tail -80"
    "${ns} logs -l nixlab.dev/handover=retire --tail=60 2>&1; ${ns} logs deploy/jellyfin --all-containers --tail=60 2>&1; ${ns} logs fresh 2>&1 | tail -40"
  ];
}
