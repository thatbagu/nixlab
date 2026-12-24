# NixOS VM test of the runtime switch for an app from a Helm chart, the same
# handover as an image's (modules/apps/handover): a test-only entry
# (tests/catalog/notes.nix, through extraCatalog) whose chart mounts the
# claim nixlab makes (notes-data, given through persistence.existingClaim)
# in a directory of it (subPath app/), and whose data is converted on the
# way (tests/catalog/handover/notes.nix: notes.txt carried compressed). A
# one-node lab with per-app backups to S3 (s3.nix), without GitOps: each
# switch is what deploying the edited vars.nix does. Checks that:
# - natively, the app runs with its file
# - runtime = "kubernetes": the node's retire step hands it over (the
#   conversion's dump), the takeover Job restores it into the claim's app/
#   (and loads the dump) BEFORE the chart's workload exists, which then
#   has the file
# - back to native: the retire Job hands the claim's app/ back (dumped in
#   its own container), the node's takeover restores it and loads it
# - its hooks (apps.notes.handover.hooks, all four): each runs once per
#   switch, where it should (natively in the handover's units, on
#   Kubernetes in containers of their own), leaving a line in a log (the
#   node's /var/lib/nixlab-hook-test.log, the claim's hooks.log beside its
#   app/), in order, both ways
{
  pkgs,
  images,
  k,
  alsoSystem,
  mkVmLab,
  mkVmTest,
  vmNode,
  allLayersOff,
  s3,
  takeoverDone,
}:

let
  inherit (pkgs) lib;
  # net (nixlab.net, at its real call sites): tests/ aren't scanned by
  # no-cross-imports, so this is the direct import.
  net = import ../../lib/network/net.nix { inherit lib; };
  # Where its hooks leave their lines: natively a file on the node, on
  # Kubernetes one in the claim, beside its data (its subPath, app/).
  nodeLog = "/var/lib/nixlab-hook-test.log";
  claimLog = "hooks.log";
  # retire.running's own, separate from the other four's (nodeLog): it
  # fires on every stop of notes.service (a switch, but also a plain
  # restart), which would otherwise throw off nodeLog's line-by-line
  # checks below.
  runningLog = "/var/lib/nixlab-hook-running.log";
  # The test app's own overrides (the image its hooks run in: its
  # conversion's), and its switches (its Kubernetes form: from the render).
  notesOverrides = import ../catalog/handover/notes.nix { };
  switches = import ../../modules/apps/handover/validate.nix { inherit lib; };
  form = labs.kubernetes.nixidyEnv.config.nixlab.handovers.notes.kubeForm;
  toKube = switches.pairOf "kubernetes" form;
  toNative = switches.pairOf "native" form;
  labFor =
    runtime:
    mkVmLab {
      extraCatalog = ../catalog;
      overrides = allLayersOff // {
        nodes.tmaster.address = "192.168.1.2";
        backups = {
          target = "s3://homelab-backup@us-east-1/apps";
          s3Endpoint = "http://192.168.1.1:9000";
          apps.enable = true;
        };
        apps.notes = {
          enable = true;
          inherit runtime;
          # Each hook a line in its side's log: its name, side and switch.
          # retire.running can't use the claim (it has no volumes: the
          # pod's still up there), so it proves the app was still serving
          # a different way: it asks the app itself (over localhost
          # natively, its Service on Kubernetes) and notes whether whoami
          # answered, in the node's log natively, or (no claim to write to)
          # its own stdout - the Job's pod logs - on Kubernetes.
          handover.hooks =
            let
              log = hook: ''
                case $SIDE in
                  native) log=${nodeLog} ;;
                  *) log=$(dirname "$VOLUME_DATA")/${claimLog} ;;
                esac
                echo "${hook} $SIDE $FROM->$TO" >> "$log"
              '';
            in
            {
              retire.before = log "retire.before";
              retire.after = log "retire.after";
              takeover.before = log "takeover.before";
              takeover.after = log "takeover.after";
              retire.running = ''
                case $SIDE in
                  native) url=http://127.0.0.1:8081/ ;;
                  *) url=${
                    net.serviceUrl {
                      name = "notes";
                      namespace = "notes";
                    }
                  }/ ;;
                esac
                up=no
                # On Kubernetes: a brand-new pod's address can take a few
                # seconds for the network policy controller to let through
                # (nixlab-isolation-notes allows same-namespace traffic,
                # but a just-created pod's IP isn't in its ipset yet) -
                # give it real time to catch up, not just a couple of
                # tries.
                i=0
                while [ "$i" -lt 30 ]; do
                  if wget -qO- "$url" 2>/dev/null | grep -q Hostname; then up=yes; break; fi
                  i=$((i + 1))
                  sleep 2
                done
                line="retire.running $SIDE $FROM->$TO up=$up"
                case $SIDE in
                  native) echo "$line" >> ${runningLog} ;;
                  *) echo "$line" ;;
                esac
              '';
              packages = pkgs: [
                pkgs.wget
                pkgs.gnugrep
              ];
              # (The VM tests' preloaded alpine.)
              inherit (notesOverrides.convert) image;
            };
        };
      };
    };
  labs = {
    kubernetes = labFor "kubernetes";
    native = labFor "native";
  };
  nativeModules = map (a: a.nixos) (
    lib.filter (a: a.node == "tmaster" && a.nixos != null) (
      lib.attrValues labs.native.nixidyEnv.config.nixlab.nativeApps
    )
  );
  # VolSync (the handover's image) and the snapshot controller, alpine (the
  # conversion's image, and for reading the claim), whoami (the chart's).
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
  # A command in a pod with the app's claim at /claim, its output.
  onClaim =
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
                  mountPath = "/claim";
                }
              ];
            }
          ];
          volumes = [
            {
              name = "data";
              persistentVolumeClaim.claimName = "notes-data";
            }
          ];
        };
      };
    in
    ''
      ${k} -n notes delete pod ${name} --ignore-not-found --wait >/dev/null
      ${k} -n notes run ${name} --image=${images.vm-app-backups.alpine.ref} --restart=Never --overrides=${lib.escapeShellArg overrides} >/dev/null
      phase=""
      for _ in $(seq 150); do
        phase=$(${k} -n notes get pod ${name} -o jsonpath='{.status.phase}')
        case "$phase" in Succeeded | Failed) break ;; esac
        sleep 2
      done
      if [ "$phase" != Succeeded ]; then
        echo "pod ${name}: $phase" >&2
        ${k} -n notes describe pod ${name} >&2 || true
      fi
      ${k} -n notes logs ${name}'';
in
mkVmTest {
  name = "nixlab-handover-chart";
  node =
    { ... }:
    {
      imports = [
        (vmNode labs.native "tmaster" {
          memory = 4096;
          cores = 4;
          diskSize = 8192;
          persist = 8192;
          images = preloaded;
        })
        # The same machine with apps.notes.runtime = "kubernetes": that
        # lab's render (the chart).
        (alsoSystem {
          option = "runtime";
          value = "native";
          lab = labs.native;
          to = {
            value = "kubernetes";
            lab = labs.kubernetes;
          };
          etc = "kubernetes";
        })
        # The app's NixOS module, running only in the native system.
        (
          { config, ... }:
          {
            imports = nativeModules;
            systemd.services.notes.enable = lib.mkForce (config.nixlabTest.runtime == "native");
          }
        )
      ];
      modules.k8s.stripImageDigests = true;
      system.switch.enable = true;
    };

  extraNodes.s3 = s3.node;
  startFirst = s3.ready;

  subtests = [
    {
      name = "natively, the app keeps its notes";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        { succeed = "readlink -f /run/current-system > /tmp/native-system"; }
        {
          waitForUnit = "notes.service";
          timeout = 600;
        }
        { succeed = "echo from-native > /var/lib/private/notes/notes.txt"; }
      ];
    }
    {
      name = "runtime = \"kubernetes\": the chart gets the data, before it starts";
      steps = [
        {
          desc = "the node switches (its retire step dumps and hands the data over)";
          succeed = "/etc/nixlab-test-kubernetes/bin/switch-to-configuration test";
          timeout = 900;
        }
        {
          desc = "retire.running ran while notes.service was still up there (it answered)";
          succeed = "[ \"$(cat ${runningLog})\" = 'retire.running native ${toKube} up=yes' ]";
        }
        {
          desc = "the takeover Job restored it (failing fast if it fails)";
          succeed = takeoverDone "notes";
          timeout = 1900;
        }
        {
          desc = "then the chart's workload came up";
          waitUntil = "${k} -n notes rollout status deploy/notes --timeout=10s";
          timeout = 900;
        }
        {
          desc = "not before the takeover was done";
          succeed = ''
            done=$(date -d "$(${k} -n notes get jobs -l nixlab.dev/handover=take-over -o jsonpath='{.items[0].status.completionTime}')" +%s)
            made=$(date -d "$(${k} -n notes get deploy notes -o jsonpath='{.metadata.creationTimestamp}')" +%s)
            echo "takeover done $done, workload made $made" >&2
            [ "$made" -ge "$done" ]
          '';
        }
        {
          desc = "the file in the claim's app/ (its subPath), loaded from its conversion's dump";
          succeed = "[ \"$(${onClaim "reader-1" "cat /claim/app/notes.txt; ls -a /claim/app | grep -c nixlab-convert || true"})\" = \"$(printf 'from-native\\n0')\" ]";
          timeout = 400;
        }
        {
          desc = "the chart's container has the claim's app/ at /data";
          succeed = "[ \"$(${k} -n notes get deploy notes -o jsonpath='{.spec.template.spec.containers[0].volumeMounts[0].subPath} {.spec.template.spec.volumes[0].persistentVolumeClaim.claimName}')\" = 'app notes-data' ]";
        }
        {
          desc = "its hooks: retire.before and retire.after on the node, takeover.before on Kubernetes before the app, once each";
          succeed = ''
            [ "$(cat ${nodeLog})" = "$(printf 'retire.before native ${toKube}\nretire.after native ${toKube}')" ]
            [ "$(${onClaim "hooks-1" "head -n 1 /claim/${claimLog}"})" = 'takeover.before kubernetes ${toKube}' ]
          '';
          timeout = 400;
        }
        {
          desc = "and takeover.after, by a Job after the app's workload";
          waitUntil = "[ \"$(${k} -n notes get jobs -l nixlab.dev/handover=after -o jsonpath='{.items[0].status.succeeded}')\" = 1 ]";
          timeout = 600;
        }
        {
          succeed = "[ \"$(${onClaim "hooks-2" "cat /claim/${claimLog}"})\" = \"$(printf 'takeover.before kubernetes ${toKube}\\ntakeover.after kubernetes ${toKube}')\" ]";
          timeout = 400;
        }
        {
          desc = "the node's copy is kept, stamped";
          succeed = "grep -c native /persist/var/lib/private/notes/.nixlab-retired >/dev/null && [ ! -e /persist/var/lib/private/notes/.nixlab-convert ]";
        }
        {
          succeed = onClaim "writer" "echo from-kubernetes > /claim/app/notes.txt";
          timeout = 400;
        }
      ];
    }
    {
      name = "and back to native";
      steps = [
        {
          desc = "the node switches back (the retire Job dumps and hands it over)";
          succeed = "$(cat /tmp/native-system)/bin/switch-to-configuration test";
          timeout = 1800;
        }
        {
          desc = "the retire Job handed the claim's app/ over";
          waitUntil = "[ \"$(${k} -n notes get jobs -l nixlab.dev/handover=retire -o jsonpath='{.items[0].status.succeeded}')\" = 1 ]";
          timeout = 900;
        }
        {
          # retire.running has no claim to write to there (its container
          # mounts none): its own Job's pod logs are the evidence, and its
          # sync wave (ahead of everything else in the app) means it ran
          # (and Argo CD/k3s waited for it) before the chart's workload
          # was pruned, while it could still answer.
          desc = "retire.running ran (its own Job, ahead of the rest) while the chart's pod was still up";
          waitUntil = "[ \"$(${k} -n notes get jobs -l nixlab.dev/handover=running -o jsonpath='{.items[0].status.succeeded}')\" = 1 ]";
          timeout = 900;
        }
        {
          succeed = "${k} -n notes logs -l nixlab.dev/handover=running --tail=20 | grep -qx 'retire.running kubernetes ${toNative} up=yes'";
          timeout = 400;
        }
        {
          waitForUnit = "notes.service";
          timeout = 1800;
        }
        {
          desc = "the app runs natively with the file as it was on Kubernetes, its old one set aside";
          succeed = "[ \"$(cat /var/lib/private/notes/notes.txt)\" = from-kubernetes ] && [ \"$(cat /var/lib/private/notes/.nixlab-retired-*/notes.txt)\" = from-native ] && [ ! -e /var/lib/private/notes/.nixlab-convert ]";
        }
        {
          desc = "its hooks back: retire.before and retire.after in the retire Job, takeover.before on the node before the app";
          succeed = ''
            [ "$(${onClaim "hooks-3" "tail -n 2 /claim/${claimLog}"})" = "$(printf 'retire.before kubernetes ${toNative}\nretire.after kubernetes ${toNative}')" ]
            [ "$(sed -n 3p ${nodeLog})" = 'takeover.before native ${toNative}' ]
          '';
          timeout = 400;
        }
        {
          desc = "and takeover.after, by its unit after the app's";
          waitUntil = "[ \"$(sed -n 4p ${nodeLog})\" = 'takeover.after native ${toNative}' ]";
          timeout = 300;
        }
        {
          desc = "once each: nothing pending, nothing run again";
          succeed = "systemctl restart notes.service; sleep 5; [ \"$(wc -l < ${nodeLog})\" = 4 ] && [ -z \"$(ls -A /var/lib/private/notes | grep nixlab-hook)\" ]";
        }
        {
          # Unlike the other four, retire.running has no pending marker of
          # its own to tell a genuine handover from a plain restart (docs:
          # Hooks and conversions): the restart above stopped (and
          # restarted) its companion unit too, so it ran again - still
          # reporting native->chart (${toKube}): on the side it's on,
          # that's the only direction its own retire step ever goes,
          # whatever actually prompted it to run.
          desc = "retire.running, unlike the others: also ran again, for the restart above";
          succeed = "[ \"$(wc -l < ${runningLog})\" = 2 ] && [ \"$(tail -n 1 ${runningLog})\" = 'retire.running native ${toKube} up=yes' ]";
        }
        {
          desc = "its old takeover Job is gone (a switch back runs a new one)";
          waitUntil = "[ -z \"$(${k} -n notes get jobs -l nixlab.dev/handover=take-over -o name)\" ]";
          timeout = 300;
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u nixlab-handover-notes -u nixlab-handover-retire-notes -u nixlab-handover-after-notes -u nixlab-handover-running-notes -u nixlab-handover-gate-notes -u notes --no-pager | tail -80"
    "cat ${nodeLog}; cat ${runningLog}"
    "${k} -n notes get all,pvc,jobs -o wide 2>&1; ${k} -n notes describe pods | tail -80"
    "${k} -n notes logs -l nixlab.dev/handover --all-containers --tail=80 2>&1"
  ];
}
