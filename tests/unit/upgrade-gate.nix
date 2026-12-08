# The nightly upgrade, one node at a time for real
# (modules/nixos/base/auto-upgrade/gate.nix): which nodes get the gate, and
# the gate, the drain before a reboot and the uncordon after it, run in the
# sandbox against a stand-in kubectl.
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  mkTools,
  object,
  pkgs,
  testLib,
}:

let
  esc = lib.escapeShellArg;
  cfgOf = lab: name: lab.nixosConfigurations.${name}.config;
  gateOf = lab: name: (cfgOf lab name).modules.autoUpgrade.gate;

  # A stand-in kubectl. Its answers come from $HOME/k: nodes-<n>.json for
  # the n-th `get nodes` (the last one present keeps answering), pods-<n>.json
  # for the pods once n-1 evictions were made, me.json (this node) and ready.
  # Everything that changes something goes to $HOME/k/log.
  kubectl = pkgs.writeShellScriptBin "kubectl" ''
    k=$HOME/k
    # nth <prefix> <n>: the n-th answer, or the last one there is.
    nth() { n=$2; while [ "$n" -gt 1 ] && [ ! -e "$k/$1-$n.json" ]; do n=$((n - 1)); done; cat "$k/$1-$n.json"; }
    if [ "$1" = --kubeconfig ]; then echo "$2" >> "$k/kubeconfigs"; shift 2; fi
    case "$*" in
      "annotate --overwrite node "*) echo "annotate $4 ''${5#nixlab.dev/upgrade=}" >> "$k/log" ;;
      "get nodes -o json")
        n=$(( $(cat "$k/nodes-n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$k/nodes-n"
        nth nodes "$n" ;;
      "get node "*" -o json") cat "$k/me.json" ;;
      "get node "*" -o jsonpath="*) cat "$k/ready" ;;
      "patch node "*) echo "patch $5" >> "$k/log" ;;
      "get pods "*) nth pods $(( $(grep -c '^evict' "$k/log" 2>/dev/null || true) + 1 )) ;;
      "create --raw "*) cat > /dev/null; echo "evict $3" >> "$k/log"; [ ! -e "$k/evictions-refused" ] ;;
      *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
    esac
  '';
  nix = pkgs.writeShellScriptBin "nix" ''echo '{"revision": "mainrev"}' '';
  nixos-rebuild = pkgs.writeShellScriptBin "nixos-rebuild" ''
    echo "rebuild $*" >> "$HOME/k/log"
    [ ! -e "$HOME/k/rebuild-fails" ]
  '';
  shutdown = pkgs.writeShellScriptBin "shutdown" ''echo "shutdown $*" >> "$HOME/k/log"'';

  # The gate of tworker (after tmaster), with stand-ins and quick timeouts;
  # paths relative to the test's directory.
  gate =
    args:
    import ../../modules/nixos/base/auto-upgrade/gate.nix (
      {
        inherit
          pkgs
          lib
          kubectl
          nix
          nixos-rebuild
          shutdown
          ;
        hostname = "tworker";
        repo = "git+https://git.example.com/lab";
        configName = "worker1";
        earlier = [ "tmaster" ];
        rebootWindow = {
          lower = "00:00";
          upper = "23:59";
        };
        waitSeconds = 4;
        drainSeconds = 3;
        pollSeconds = 1;
        metrics = true;
        writeMetrics = ''printf 'nixlab_upgrade_success %s\n' "$1" > metrics/upgrade.prom'';
        runDir = "run";
        metricsDir = "metrics";
        booted = "booted";
        built = "built";
        pendingFile = "state/pending";
      }
      // args
    );

  node =
    {
      name,
      upgrade ? null,
      ready ? true,
      cordoned ? false,
    }:
    {
      metadata = {
        inherit name;
        annotations = lib.optionalAttrs (upgrade != null) { "nixlab.dev/upgrade" = upgrade; };
      };
      spec = lib.optionalAttrs cordoned { unschedulable = true; };
      status.conditions = [
        {
          type = "Ready";
          status = if ready then "True" else "False";
        }
      ];
    };
  # nodes <n> [ node args ]: the n-th answer to `get nodes`.
  nodes =
    n: list:
    "printf '%s' ${
      esc (builtins.toJSON { items = map node list; })
    } > $HOME/k/nodes-${toString n}.json\n";
  pod = ns: name: owner: {
    metadata = {
      namespace = ns;
      inherit name;
    }
    // lib.optionalAttrs (owner != null) { ownerReferences = [ { kind = owner; } ]; };
    status.phase = "Running";
  };
  pods =
    n: list:
    "printf '%s' ${esc (builtins.toJSON { items = list; })} > $HOME/k/pods-${toString n}.json\n";

  # A fresh start: this node last tried at t=100; booted and built are the
  # same system (no reboot needed), unless reboot = true.
  fresh =
    {
      reboot ? false,
    }:
    ''
      rm -rf "$HOME/k" run metrics booted built state; mkdir -p "$HOME/k" metrics booted built
      for f in initrd kernel kernel-modules; do
        ln -s /old/$f booted/$f
        ln -s /${if reboot then "new" else "old"}/$f built/$f
      done
      printf '%s' ${
        esc (
          builtins.toJSON (node {
            name = "tworker";
            upgrade = "done r0 100";
          })
        )
      } > "$HOME/k/me.json"
      echo True > "$HOME/k/ready"
    '';
  log = "$HOME/k/log";
  # The line number of the first log line matching $1.
  lineOf = re: "$(grep -n -m1 -- ${esc re} ${log} | cut -d: -f1)";
  inputs = [
    pkgs.coreutils
  ];
  # A step fails when grep finds the line, or the command succeeds. (Not
  # `! grep ...`: set -e ignores a negated command, so one that isn't the
  # step's last line never failed it.)
  absent = args: "if grep -q ${args}; then echo ${esc "FAIL: found: grep ${args}"} >&2; exit 1; fi";
  fails = cmd: "if ${cmd}; then echo ${esc "FAIL: succeeded: ${cmd}"} >&2; exit 1; fi";
in
testLib.withFishLogin [ "upgrades-tool" ] {
  # Which nodes get the gate.
  upgrades-gate-wiring =
    let
      worker = gateOf labs.default "tworker";
      master = gateOf labs.default "tmaster";
    in
    expect "upgrades-gate-wiring" [
      (is (
        worker.args.earlier == [ "tmaster" ] && master.args.earlier == [ ]
      ) "the worker waits for the master; the master (first) for nobody")
      (is
        (
          master.args.readKubeconfig == "/etc/rancher/k3s/k3s.yaml"
          && worker.args.readKubeconfig == "/var/lib/rancher/k3s/agent/k3scontroller.kubeconfig"
        )
        "a worker reads the nodes with k3s' controller credentials (kubelet ones may read only its own Node)"
      )
      (is (
        worker.args.drain && worker.args.waitSeconds == 7200 && worker.args.drainSeconds == 900
      ) "a worker drains before a reboot; it waits up to 2 hours, drains for up to 15 minutes")
      (is (lib.hasInfix "nixlab-upgrade" (cfgOf labs.default "tworker").systemd.services.nixos-upgrade.script) "the gate's script replaces nixpkgs' upgrade script")
      (is (
        (cfgOf labs.default "tworker").systemd.services ? nixlab-upgrade-rejoin
      ) "after a reboot, a unit uncordons the node")
      (is (!(gateOf labs.single "tmaster").args.drain) "one node alone doesn't drain (nowhere to go)")
      (is
        (lib.all
          (
            lab:
            lib.all (
              n:
              let
                c = lab.nixosConfigurations.${n}.config;
                u = c.systemd.services.nixlab-upgrade-rejoin or null;
              in
              # Never a unit the boot waits on.
              u == null
              || (
                u.serviceConfig.Type == "simple"
                && u.unitConfig.ConditionPathExists == "/var/lib/nixlab-upgrade/pending"
                && (u.before or [ ]) == [ ]
                && (u.requiredBy or [ ]) == [ ]
                && lib.elem "/var/lib/nixlab-upgrade" (
                  map (
                    d: if builtins.isAttrs d then d.directory else d
                  ) c.environment.persistence."/persist".directories
                )
              )
            ) (lib.attrNames lab.nixosConfigurations)
          )
          (
            with labs;
            [
              default
              single
              single-vm
              multinode-vm
              minimal
              nas
              native-nas
              no-kubernetes
              no-kubernetes-multi
              longhorn-vm
              ha
            ]
          )
        )
        "the boot-time uncordon never holds up the boot (every lab shape): started, not awaited; skipped unless a drain is pending"
      )
      (is (
        let
          c = cfgOf labs.no-kubernetes-multi "tworker";
        in
        !(lib.hasInfix "nixlab-upgrade" c.systemd.services.nixos-upgrade.script)
        && !(c.systemd.services ? nixlab-upgrade-rejoin)
      ) "without Kubernetes, the upgrade stays nixpkgs' (by the clock)")
      (is (
        !((cfgOf labs.continuous "tworker").systemd.services ? nixlab-upgrade-rejoin)
      ) "continuous deploys (comin) have no gate")
      (is (lib.hasInfix "node-drain-policy: \"block-if-contains-last-replica\""
        (object labs.default "longhorn" "ConfigMap" "longhorn-default-setting").data."default-setting.yaml"
      ) "Longhorn blocks a drain while the node holds a volume's last replica")
    ];

  # The first node: no wait, main's newest commit.
  upgrades-gate-first = testLib.mkSandboxTest {
    name = "upgrades-gate-first";
    runtimeInputs = inputs ++ [
      (gate { earlier = [ ]; }).upgrade
      (gate { earlier = [ ]; }).report
    ];
    steps = [
      {
        desc = "the first node upgrades to main's newest commit at once";
        succeed = ''
          ${fresh { }}
          nixlab-upgrade
          grep -c 'rebuild boot --refresh --print-build-logs --flake git+https://git.example.com/lab?ref=main&rev=mainrev#worker1' ${log} >/dev/null
          grep -c 'rebuild switch .*rev=mainrev#worker1' ${log} >/dev/null
          ${absent "'get nodes' \"$HOME/k/kubeconfigs\" 2>/dev/null"}
          grep -c '^annotate tworker upgrading mainrev [0-9]' ${log} >/dev/null
        '';
      }
      {
        desc = "its result goes on its Node object, and in the metrics";
        succeed = ''
          SERVICE_RESULT=success nixlab-upgrade-report
          grep -c '^annotate tworker done mainrev [0-9]' ${log} >/dev/null
          grep -cx 'nixlab_upgrade_success 1' metrics/upgrade.prom >/dev/null
        '';
      }
      {
        desc = "a failed upgrade is recorded as failed";
        succeed = ''
          ${fresh { }}
          touch "$HOME/k/rebuild-fails"
          ${fails "nixlab-upgrade"}
          SERVICE_RESULT=exit-code nixlab-upgrade-report
          grep -c '^annotate tworker failed mainrev [0-9]' ${log} >/dev/null
          grep -cx 'nixlab_upgrade_success 0' metrics/upgrade.prom >/dev/null
        '';
      }
    ];
  };

  # A later node waits for the one before it, then follows its commit.
  upgrades-gate-wait =
    let
      g = gate { };
    in
    testLib.mkSandboxTest {
      name = "upgrades-gate-wait";
      runtimeInputs = inputs ++ [ g.upgrade ];
      steps = [
        {
          desc = "it waits while the master upgrades, then builds the master's commit";
          succeed = ''
            ${fresh { }}
            ${nodes 1 [
              {
                name = "tmaster";
                upgrade = "upgrading r1 200";
              }
            ]}
            ${nodes 2 [
              {
                name = "tmaster";
                upgrade = "rebooting r1 200";
                ready = false;
                cordoned = true;
              }
            ]}
            ${nodes 3 [
              {
                name = "tmaster";
                upgrade = "done r1 200";
                cordoned = true;
              }
            ]}
            ${nodes 4 [
              {
                name = "tmaster";
                upgrade = "done r1 200";
              }
            ]}
            nixlab-upgrade > out 2>&1
            grep -c 'Waiting: tmaster is upgrading' out >/dev/null
            grep -c 'Waiting: tmaster is rebooting' out >/dev/null
            grep -c 'Waiting: tmaster is cordoned' out >/dev/null
            [ "$(cat "$HOME/k/nodes-n")" = 4 ]
            grep -c 'rebuild boot .*rev=r1#worker1' ${log} >/dev/null
            ${absent "mainrev ${log}"}
            [ ${lineOf "^annotate tworker waiting"} -lt ${lineOf "^rebuild"} ]
            grep -cx 'upgraded' run/outcome >/dev/null
            grep -cx 'nixlab_upgrade_waiting 0' metrics/upgrade-gate.prom >/dev/null
          '';
        }
        {
          desc = "the master's success from before this node's last try doesn't count";
          succeed = ''
            ${fresh { }}
            ${nodes 1 [
              {
                name = "tmaster";
                upgrade = "done r0 50";
              }
            ]}
            ${nodes 3 [
              {
                name = "tmaster";
                upgrade = "done r1 300";
              }
            ]}
            nixlab-upgrade > out 2>&1
            grep -c "Waiting: tmaster hasn't upgraded yet" out >/dev/null
            grep -c 'rev=r1#worker1' ${log} >/dev/null
          '';
        }
      ];
    };

  # An earlier node failed: the rollout stops here.
  upgrades-gate-held =
    let
      g = gate { };
    in
    testLib.mkSandboxTest {
      name = "upgrades-gate-held";
      runtimeInputs = inputs ++ [
        g.upgrade
        g.report
      ];
      steps = [
        {
          desc = "a failed master holds the worker: no build, held on its Node and in the metrics";
          succeed = ''
            ${fresh { }}
            echo 'nixlab_upgrade_success 1' > metrics/upgrade.prom
            ${nodes 1 [
              {
                name = "tmaster";
                upgrade = "failed r1 200";
              }
            ]}
            nixlab-upgrade > out 2>&1
            grep -c "ROLLOUT HELD: tmaster's upgrade to r1 failed" out >/dev/null
            ${absent "'^rebuild' ${log}"}
            grep -c '^annotate tworker held' ${log} >/dev/null
            grep -cx 'held' run/outcome >/dev/null
            grep -cx 'nixlab_upgrade_held 1' metrics/upgrade-gate.prom >/dev/null
            grep -cx 'nixlab_upgrade_skipped_runs 1' metrics/upgrade-gate.prom >/dev/null
          '';
        }
        {
          desc = "the report leaves a held run alone (not done, not failed; the last upgrade's metrics stay)";
          succeed = ''
            SERVICE_RESULT=success nixlab-upgrade-report
            ${absent "'^annotate tworker done' ${log}"}
            grep -cx 'nixlab_upgrade_success 1' metrics/upgrade.prom >/dev/null
          '';
        }
        {
          desc = "a held earlier node holds the next ones too";
          succeed = ''
            ${fresh { }}
            ${nodes 1 [
              {
                name = "tmaster";
                upgrade = "held - 200";
              }
            ]}
            nixlab-upgrade > out 2>&1
            grep -c 'ROLLOUT HELD: tmaster is held too' out >/dev/null
            ${absent "'^rebuild' ${log}"}
          '';
        }
        {
          desc = "nixlab upgrade --force goes ahead anyway, to main";
          succeed = ''
            ${fresh { }}
            ${nodes 1 [
              {
                name = "tmaster";
                upgrade = "failed r1 200";
              }
            ]}
            mkdir -p run && touch run/force
            nixlab-upgrade > out 2>&1
            grep -c 'rev=mainrev#worker1' ${log} >/dev/null
            [ ! -e run/force ]
          '';
        }
      ];
    };

  # Waiting too long skips the night.
  upgrades-gate-timeout =
    let
      g = gate { };
    in
    testLib.mkSandboxTest {
      name = "upgrades-gate-timeout";
      runtimeInputs = inputs ++ [ g.upgrade ];
      steps = [
        {
          desc = "a master that never comes back Ready: the worker gives up, skips, and counts it";
          succeed = ''
            ${fresh { }}
            printf 'nixlab_upgrade_waiting 0\nnixlab_upgrade_held 0\nnixlab_upgrade_skipped_runs 2\n' > metrics/upgrade-gate.prom
            ${nodes 1 [
              {
                name = "tmaster";
                upgrade = "done r1 200";
                ready = false;
              }
            ]}
            nixlab-upgrade > out 2>&1
            grep -c "Skipping tonight: still waiting after 4s (tmaster isn't Ready)" out >/dev/null
            ${absent "'^rebuild' ${log}"}
            grep -c '^annotate tworker skipped' ${log} >/dev/null
            grep -cx 'nixlab_upgrade_skipped_runs 3' metrics/upgrade-gate.prom >/dev/null
          '';
        }
        {
          desc = "an earlier node that skipped this rollout: the next skips at once";
          succeed = ''
            ${fresh { }}
            ${nodes 1 [
              {
                name = "tmaster";
                upgrade = "skipped - 200";
              }
            ]}
            nixlab-upgrade > out 2>&1
            grep -c 'Skipping tonight: tmaster skipped this rollout' out >/dev/null
            [ "$(cat "$HOME/k/nodes-n")" = 1 ]
          '';
        }
        {
          desc = "a successful upgrade resets the count";
          succeed = ''
            ${fresh { }}
            printf 'nixlab_upgrade_skipped_runs 2\n' > metrics/upgrade-gate.prom
            ${nodes 1 [
              {
                name = "tmaster";
                upgrade = "done r1 200";
              }
            ]}
            nixlab-upgrade > out 2>&1
            grep -cx 'nixlab_upgrade_skipped_runs 0' metrics/upgrade-gate.prom >/dev/null
          '';
        }
      ];
    };

  # A reboot: drain first, uncordon once back.
  upgrades-drain =
    let
      g = gate { };
      ready = [
        {
          name = "tmaster";
          upgrade = "done r1 200";
        }
      ];
      onNode = [
        (pod "kube-system" "svclb-x" "DaemonSet")
        (pod "web" "web-1" "ReplicaSet")
        (
          pod "db" "dump-1" "Job"
          // {
            status.phase = "Succeeded";
          }
        )
      ];
    in
    testLib.mkSandboxTest {
      name = "upgrades-drain";
      runtimeInputs = inputs ++ [
        g.upgrade
        g.report
        g.rejoin
      ];
      steps = [
        {
          desc = "a new kernel: cordon, evict the pods (not DaemonSets', not finished ones), then reboot";
          succeed = ''
            ${fresh { reboot = true; }}
            ${nodes 1 ready}
            ${pods 1 onNode}
            ${pods 2 [ (lib.head onNode) ]}
            nixlab-upgrade > out 2>&1
            grep -c 'rebuild boot .*rev=r1' ${log} >/dev/null
            ${absent "'rebuild switch' ${log}"}
            grep -cx 'evict /api/v1/namespaces/web/pods/web-1/eviction' ${log} >/dev/null
            [ "$(grep -c '^evict' ${log})" = 1 ]
            [ ${lineOf "^annotate tworker draining"} -lt ${lineOf "unschedulable\":true"} ]
            [ ${lineOf "unschedulable\":true"} -lt ${lineOf "^evict"} ]
            [ ${lineOf "^evict"} -lt ${lineOf "^annotate tworker rebooting r1"} ]
            [ ${lineOf "^annotate tworker rebooting r1"} -lt ${lineOf "^shutdown -r +1"} ]
            grep -cx rebooting run/outcome >/dev/null
            [ -e state/pending ]
          '';
        }
        {
          desc = "the report keeps it rebooting (not done before it's back)";
          succeed = ''
            SERVICE_RESULT=success nixlab-upgrade-report
            ${absent "'^annotate tworker done' ${log}"}
          '';
        }
        {
          desc = "back after the reboot, on the new system: uncordoned, done";
          succeed = ''
            printf '%s' ${
              esc (
                builtins.toJSON (node {
                  name = "tworker";
                  upgrade = "rebooting r1 200";
                  cordoned = true;
                })
              )
            } > "$HOME/k/me.json"
            rm -rf booted && ln -s built booted
            nixlab-upgrade-rejoin
            [ ${lineOf "^patch .*unschedulable\":false"} -gt 0 ]
            grep -cx 'annotate tworker done r1 200' ${log} >/dev/null
            [ ! -e state/pending ]
          '';
        }
        {
          desc = "back on another system than the upgrade's: uncordoned, but failed";
          succeed = ''
            ${fresh { reboot = true; }}
            printf '%s' ${
              esc (
                builtins.toJSON (node {
                  name = "tworker";
                  upgrade = "rebooting r1 200";
                  cordoned = true;
                })
              )
            } > "$HOME/k/me.json"
            mkdir -p state && touch state/pending
            nixlab-upgrade-rejoin 2> err
            grep -c 'unschedulable":false' ${log} >/dev/null
            grep -cx 'annotate tworker failed r1 200' ${log} >/dev/null
          '';
        }
        {
          desc = "a node with no drain pending is left alone at boot, without asking the cluster";
          succeed = ''
            ${fresh { }}
            printf '%s' ${
              esc (
                builtins.toJSON (node {
                  name = "tworker";
                  upgrade = "rebooting r1 200";
                  cordoned = true;
                })
              )
            } > "$HOME/k/me.json"
            nixlab-upgrade-rejoin
            [ ! -e ${log} ]
            [ ! -e "$HOME/k/kubeconfigs" ]
          '';
        }
        {
          desc = "pods that don't leave in time: uncordon, no reboot, counted as skipped";
          succeed = ''
            ${fresh { reboot = true; }}
            ${nodes 1 ready}
            ${pods 1 onNode}
            touch "$HOME/k/evictions-refused"
            nixlab-upgrade > out 2>&1
            grep -c 'DRAIN BLOCKED' out >/dev/null
            grep -c 'web web-1' out >/dev/null
            ${absent "'^shutdown' ${log}"}
            [ ${lineOf "unschedulable\":true"} -lt ${lineOf "unschedulable\":false"} ]
            grep -cx staged run/outcome >/dev/null
            grep -cx 'nixlab_upgrade_skipped_runs 1' metrics/upgrade-gate.prom >/dev/null
            [ ! -e state/pending ]
          '';
        }
      ];
    };

  upgrades-no-drain = testLib.mkSandboxTest {
    name = "upgrades-no-drain";
    runtimeInputs = inputs ++ [
      (gate {
        earlier = [ ];
        drain = false;
      }).upgrade
    ];
    steps = [
      {
        desc = "one node alone: a new kernel reboots it without draining";
        succeed = ''
          ${fresh { reboot = true; }}
          nixlab-upgrade > out 2>&1
          ${absent "-e unschedulable -e '^evict' ${log}"}
          grep -c '^shutdown -r +1' ${log} >/dev/null
        '';
      }
      {
        desc = "outside the reboot window: no reboot, the new system waits for the next boot";
        succeed = ''
          ${fresh { reboot = true; }}
          ${
            lib.getExe
              (gate {
                earlier = [ ];
                rebootWindow = {
                  lower = "23:59";
                  upper = "00:00";
                };
              }).upgrade
          } > out 2>&1
          grep -cx staged run/outcome >/dev/null
          ${absent "'^shutdown' ${log}"}
        '';
      }
    ];
  };

  # The reboot window (autoUpgrade.rebootWindow), at a given time of day:
  # strictly between lower and upper, across midnight when lower > upper
  # (as nixpkgs' script does it).
  upgrades-window =
    let
      at =
        window:
        pkgs.writeText "in-window" ''
          ${(gate { rebootWindow = window; }).inWindow}
          date() { echo "$NOW"; }
          inside() { NOW=$1 in_window; }
          outside() { ! inside "$1"; }
        '';
    in
    testLib.mkSandboxTest {
      name = "upgrades-window";
      steps = [
        {
          desc = "03:00 to 06:00: inside between them, not at either end nor outside";
          succeed = ''
            . ${
              at {
                lower = "03:00";
                upper = "06:00";
              }
            }
            inside 03:01; inside 04:30; inside 05:59
            outside 03:00; outside 06:00; outside 02:59; outside 06:01; outside 23:30; outside 00:00
          '';
        }
        {
          desc = "23:00 to 02:00 (across midnight): inside before and after midnight, not during the day";
          succeed = ''
            . ${
              at {
                lower = "23:00";
                upper = "02:00";
              }
            }
            inside 23:01; inside 23:59; inside 00:00; inside 01:59
            outside 23:00; outside 02:00; outside 02:01; outside 12:00; outside 22:59
          '';
        }
      ];
    };

  # nixlab upgrade: --force (and one node alone) skips the nodes' gate; a
  # node that didn't upgrade (held) says so.
  upgrades-tool = testLib.mkSandboxTest {
    name = "upgrades-tool";
    runtimeInputs = [
      (mkTools { vars = baseVars; }).upgrade
    ];
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      # Every node upgrades nightly, is Ready, and held.
      cat > fake-ssh <<'EOF'
      #!/bin/sh
      for a; do last=$a; done
      last=$(${testLib.sshCommand} "$last")
      echo "$last" >> "$HOME/ssh.log"
      case $last in
        *"systemctl cat nixos-upgrade.service"*) echo nightly ;;
        *Ready*) echo True ;;
        *"-p Result"*) echo success ;;
        *outcome*) echo held ;;
      esac
      EOF
      chmod +x fake-ssh
      export NIXLAB_SSH=$PWD/fake-ssh
    '';
    steps = [
      {
        desc = "a plain run leaves the gate on, and says which node didn't upgrade";
        succeed = ''
          : > $HOME/ssh.log
          nixlab-upgrade > out 2>&1
          ${absent "upgrade-force $HOME/ssh.log"}
          grep -c "tworker didn't upgrade (held): journalctl -u nixos-upgrade on it says why; --force upgrades it anyway." out >/dev/null
        '';
      }
      {
        desc = "--force skips every node's gate, before starting it";
        succeed = ''
          : > $HOME/ssh.log
          nixlab-upgrade --force > out 2>&1
          [ "$(grep -c 'touch /run/nixlab-upgrade/force' $HOME/ssh.log)" = 2 ]
          [ "$(grep -n -m1 'touch /run/nixlab-upgrade/force' $HOME/ssh.log | cut -d: -f1)" -lt "$(grep -n -m1 'systemctl start nixos-upgrade' $HOME/ssh.log | cut -d: -f1)" ]
        '';
      }
      {
        desc = "one node alone skips its gate too";
        succeed = ''
          : > $HOME/ssh.log
          nixlab-upgrade tworker > out 2>&1
          grep -c 'Upgrading tworker alone' out >/dev/null
          [ "$(grep -c 'touch /run/nixlab-upgrade/force' $HOME/ssh.log)" = 1 ]
        '';
      }
    ];
  };
}
