# A node switches by itself when a catalog image it needs is missing
# (modules/nixos/base/auto-upgrade/gate.nix imageUpgrade): which nodes get
# it, and the trigger with the gate's targeted run behind it, in the sandbox
# against a stand-in kubectl, systemctl and nixos-rebuild.
{
  expect,
  is,
  labs,
  lib,
  mkTestLab,
  pkgs,
  testLib,
}:

let
  esc = lib.escapeShellArg;
  cfgOf = lab: name: lab.nixosConfigurations.${name}.config;

  # A stand-in kubectl. Its answers come from $HOME/k: pods.json (this
  # node's pods), nodes.json (none: the nodes can't be read), me.json (this
  # node). Annotations go to $HOME/k/log.
  kubectl = pkgs.writeShellScriptBin "kubectl" ''
    k=$HOME/k
    if [ "$1" = --kubeconfig ]; then echo "$2 $3 $4 $5" >> "$k/kubeconfigs"; shift 2; fi
    case "$*" in
      "annotate --overwrite node "*) echo "annotate $4 ''${5#nixlab.dev/upgrade=}" >> "$k/log" ;;
      "get pods -A --field-selector spec.nodeName=tworker -o json") cat "$k/pods.json" ;;
      "get nodes -o json") cat "$k/nodes.json" ;;
      "get node tworker -o json") cat "$k/me.json" ;;
      *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
    esac
  '';
  # main is at the commit in $HOME/k/main.
  nix = pkgs.writeShellScriptBin "nix" ''printf '{"revision": "%s"}\n' "$(cat "$HOME/k/main")"'';
  nixos-rebuild = pkgs.writeShellScriptBin "nixos-rebuild" ''
    echo "rebuild $*" >> "$HOME/k/log"
    [ ! -e "$HOME/k/rebuild-fails" ]
  '';
  shutdown = pkgs.writeShellScriptBin "shutdown" ''echo "shutdown $*" >> "$HOME/k/log"'';
  # nixos-upgrade's state is in $HOME/k/active (inactive if none); starting
  # it runs the gate's upgrade and report as the unit would, unless
  # $HOME/k/joined exists (the clock's run was already going: it ends
  # without reading the flag).
  systemctl = pkgs.writeShellScriptBin "systemctl" ''
    k=$HOME/k
    case "$*" in
      "show -P ActiveState nixos-upgrade.service") cat "$k/active" 2>/dev/null || echo inactive ;;
      "start nixos-upgrade.service")
        echo "start" >> "$k/log"
        [ ! -e "$k/joined" ] || exit 0
        if nixlab-upgrade; then r=success; else r=exit-code; fi
        SERVICE_RESULT=$r nixlab-upgrade-report
        [ $r = success ] ;;
      *) echo "unexpected: systemctl $*" >&2; exit 1 ;;
    esac
  '';

  # tworker (after tmaster), with stand-ins; paths relative to the test's
  # directory.
  gate = import ../../modules/nixos/base/auto-upgrade/gate.nix {
    inherit
      pkgs
      lib
      kubectl
      nix
      nixos-rebuild
      shutdown
      systemctl
      ;
    hostname = "tworker";
    repo = "git+https://git.example.com/lab";
    configName = "worker1";
    earlier = [ "tmaster" ];
    rebootWindow = {
      lower = "00:00";
      upper = "23:59";
    };
    waitSeconds = 3;
    pollSeconds = 1;
    metrics = true;
    writeMetrics = ''printf 'nixlab_upgrade_success %s\n' "$1" > metrics/upgrade.prom'';
    runDir = "run";
    metricsDir = "metrics";
    stateDir = "state";
    booted = "booted";
    built = "built";
  };

  node =
    {
      name,
      upgrade ? null,
    }:
    {
      metadata = {
        inherit name;
        annotations = lib.optionalAttrs (upgrade != null) { "nixlab.dev/upgrade" = upgrade; };
      };
      spec = { };
      status.conditions = [
        {
          type = "Ready";
          status = "True";
        }
      ];
    };
  json = file: value: "printf '%s' ${esc (builtins.toJSON value)} > $HOME/k/${file}\n";
  nodes = list: json "nodes.json" { items = map node list; };
  # A pod whose (init) container waits with this reason for this image.
  waiting =
    {
      name ? "app-1",
      image,
      reason,
      init ? false,
    }:
    {
      metadata = {
        namespace = "app";
        inherit name;
      };
      status.${if init then "initContainerStatuses" else "containerStatuses"} = [
        {
          name = "app";
          inherit image;
          state.waiting.reason = reason;
        }
      ];
    };
  running = {
    metadata = {
      namespace = "web";
      name = "web-1";
    };
    status.containerStatuses = [
      {
        name = "web";
        image = "docker.io/nixlab-catalog/forgejo:old";
        state.running.startedAt = "2026-12-01T00:00:00Z";
      }
    ];
  };
  pods = list: json "pods.json" { items = list; };
  missing = waiting {
    image = "docker.io/nixlab-catalog/forgejo:abc123";
    reason = "ErrImageNeverPull";
  };

  # A fresh start: main at c1; this node's last nightly run started at 100
  # (done r0); the master upgraded at 200; booted and built are the same
  # system unless reboot = true.
  fresh =
    {
      reboot ? false,
    }:
    ''
      rm -rf "$HOME/k" run metrics state booted built; mkdir -p "$HOME/k" metrics booted built
      for f in initrd kernel kernel-modules; do
        ln -s /old/$f booted/$f
        ln -s /${if reboot then "new" else "old"}/$f built/$f
      done
      echo c1 > "$HOME/k/main"
      ${json "me.json" (node {
        name = "tworker";
        upgrade = "done r0 100";
      })}
      ${nodes [
        {
          name = "tmaster";
          upgrade = "done r0 200";
        }
      ]}
      ${pods [
        running
        missing
      ]}
    '';
  log = "$HOME/k/log";
  # The wait after the last failure is over (it failed long ago).
  waitOver = "sed -i 's/ [0-9]*$/ 0/' state/image-upgrade";
  started = "[ \"$(grep -c '^start' ${log} 2>/dev/null)\" = ";
  inputs = [
    pkgs.coreutils
    gate.imageUpgrade
    gate.upgrade
    gate.report
    systemctl
  ];

  # `no <command>`: fails when the command succeeds (unlike `! <command>`,
  # which set -e lets through).
  setup = "no() { ! \"$@\"; }";

  noSwitch = cfg: !(cfg.systemd.timers ? nixlab-image-upgrade);
in
{
  # Which nodes get it.
  image-switch-wiring =
    let
      worker = cfgOf labs.default "tworker";
      off = mkTestLab { overrides.autoUpgrade.imageSwitch = false; };
    in
    expect "image-switch-wiring" [
      (is (
        worker.systemd.timers.nixlab-image-upgrade.timerConfig.OnUnitInactiveSec == "3min"
        && lib.hasInfix "nixlab-image-upgrade" worker.systemd.services.nixlab-image-upgrade.serviceConfig.ExecStart
        && (cfgOf labs.default "tmaster").systemd.timers ? nixlab-image-upgrade
      ) "every node (nightly, with Kubernetes) checks for a missing catalog image every 3 minutes")
      (is (
        !worker.systemd.services.nixlab-image-upgrade.restartIfChanged
      ) "the switch it starts doesn't stop it while it waits for it")
      (is (
        worker.modules.autoUpgrade.gate.args.catalogRepository
        == (import ../../lib/catalog/oci.nix { inherit lib; }).repository ""
      ) "it looks for the catalog's images (lib/oci.nix repository)")
      (is (lib.any (d: (d.directory or d) == "/var/lib/nixlab")
        worker.environment.persistence."/persist".directories
      ) "the commit it last upgraded for survives a reboot")
      (is (noSwitch (cfgOf off "tworker")) "autoUpgrade.imageSwitch = false turns it off")
      (is (noSwitch (cfgOf labs.continuous "tworker")) "continuous deploys already switch to each commit")
      (is (noSwitch (cfgOf labs.no-kubernetes-multi "tworker")) "without Kubernetes there's no image to wait for")
    ];

  image-switch-trigger = testLib.mkSandboxTest {
    name = "image-switch-trigger";
    runtimeInputs = inputs;
    inherit setup;
    steps = [
      {
        desc = "a pod waiting for a catalog image: targeted upgrade to main, at once, switch only";
        succeed = ''
          ${fresh { }}
          # The master is upgrading: a nightly run would wait for it.
          ${nodes [
            {
              name = "tmaster";
              upgrade = "upgrading r1 300";
            }
          ]}
          nixlab-image-upgrade > out 2>&1
          grep -c 'app/app-1 docker.io/nixlab-catalog/forgejo:abc123' out >/dev/null
          no grep -q web-1 out
          ${started}1 ]
          grep -cx 'rebuild switch --refresh --print-build-logs --flake git+https://git.example.com/lab?ref=main&rev=c1#worker1' ${log} >/dev/null
          no grep -q 'rebuild boot' ${log}
          grep -c 'Targeted: a catalog image' out >/dev/null
          grep -cx upgraded run/outcome >/dev/null
        '';
      }
      {
        desc = "it read its pods with the node's own credentials";
        succeed = "grep -cx '/var/lib/rancher/k3s/agent/kubelet.kubeconfig get pods -A' $HOME/k/kubeconfigs >/dev/null";
      }
      {
        desc = "its record keeps the last nightly run's start (the nightly gate doesn't count it as a step)";
        succeed = ''
          grep -cx 'annotate tworker upgrading c1 100' ${log} >/dev/null
          grep -cx 'annotate tworker done c1 100' ${log} >/dev/null
          no grep -q 'annotate tworker waiting' ${log}
        '';
      }
      {
        desc = "the commit, the metrics; the nightly gate's metrics untouched; no flag left behind";
        succeed = ''
          grep -cx 'c1 0 0' state/image-upgrade >/dev/null
          grep -cx 'nixlab_image_upgrade_failures 0' metrics/image-upgrade.prom >/dev/null
          grep -cx 'nixlab_image_upgrade_triggered_total 1' metrics/image-upgrade.prom >/dev/null
          grep -cx 'nixlab_image_upgrade_last_commit{commit="c1"} 1' metrics/image-upgrade.prom >/dev/null
          grep -c '^nixlab_image_upgrade_last_timestamp_seconds [0-9]' metrics/image-upgrade.prom >/dev/null
          grep -cx 'nixlab_upgrade_success 1' metrics/upgrade.prom >/dev/null
          [ ! -e metrics/upgrade-gate.prom ]
          [ ! -e run/targeted ]
        '';
      }
      {
        desc = "once per commit: the image still missing, main unchanged, it doesn't start again";
        succeed = ''
          nixlab-image-upgrade > out 2>&1
          ${started}1 ]
          grep -c 'Already upgraded for main' out >/dev/null
        '';
      }
      {
        desc = "a new commit on main: once more";
        succeed = ''
          echo c2 > "$HOME/k/main"
          nixlab-image-upgrade > out 2>&1
          ${started}2 ]
          grep -c 'rebuild switch .*rev=c2#worker1' ${log} >/dev/null
          grep -cx 'nixlab_image_upgrade_triggered_total 2' metrics/image-upgrade.prom >/dev/null
        '';
      }
      {
        desc = "a new kernel: still a switch, no drain, no reboot";
        succeed = ''
          ${fresh { reboot = true; }}
          nixlab-image-upgrade > out 2>&1
          grep -c 'rebuild switch .*rev=c1' ${log} >/dev/null
          no grep -q -e '^shutdown' -e '^rebuild boot' -e unschedulable ${log}
        '';
      }
    ];
  };

  image-switch-which = testLib.mkSandboxTest {
    name = "image-switch-which";
    runtimeInputs = inputs;
    inherit setup;
    steps = [
      {
        desc = "other pull errors (another repository), other waiting reasons, running pods: nothing";
        succeed = ''
          ${fresh { }}
          ${pods [
            running
            (waiting {
              image = "docker.io/library/nginx:1";
              reason = "ImagePullBackOff";
            })
            (waiting {
              name = "app-2";
              image = "docker.io/nixlab-catalog-fork/forgejo:1";
              reason = "ErrImagePull";
            })
            (waiting {
              name = "app-3";
              image = "docker.io/nixlab-catalog/forgejo:abc123";
              reason = "CrashLoopBackOff";
            })
            (waiting {
              name = "app-4";
              image = "docker.io/nixlab-catalog/forgejo:abc123";
              reason = "ContainerCreating";
            })
          ]}
          nixlab-image-upgrade > out 2>&1
          [ ! -e ${log} ]
          [ ! -e state/image-upgrade ]
        '';
      }
      {
        desc = "ImagePullBackOff on a catalog image counts too";
        succeed = ''
          ${fresh { }}
          ${pods [
            (waiting {
              image = "docker.io/nixlab-catalog/forgejo:abc123";
              reason = "ImagePullBackOff";
            })
          ]}
          nixlab-image-upgrade > out 2>&1
          ${started}1 ]
        '';
      }
      {
        desc = "an init container's ErrImagePull, the image named without docker.io/: counts too";
        succeed = ''
          ${fresh { }}
          ${pods [
            (waiting {
              image = "nixlab-catalog/nextcloud:abc123";
              reason = "ErrImagePull";
              init = true;
            })
          ]}
          nixlab-image-upgrade > out 2>&1
          ${started}1 ]
        '';
      }
      {
        desc = "while nixos-upgrade runs (the nightly one, waiting or building): nothing, not even a look";
        succeed = ''
          ${fresh { }}
          echo activating > "$HOME/k/active"
          nixlab-image-upgrade > out 2>&1
          [ ! -e ${log} ]
          [ ! -e "$HOME/k/kubeconfigs" ]
          grep -c 'nixos-upgrade is activating' out >/dev/null
        '';
      }
    ];
  };

  image-switch-held = testLib.mkSandboxTest {
    name = "image-switch-held";
    runtimeInputs = inputs;
    inherit setup;
    steps = [
      {
        desc = "an earlier node failed its upgrade: the rollout is held, no build, no record on the node";
        succeed = ''
          ${fresh { }}
          ${nodes [
            {
              name = "tmaster";
              upgrade = "failed r1 300";
            }
          ]}
          nixlab-image-upgrade > out 2>&1
          ${started}1 ]
          grep -c "ROLLOUT HELD: tmaster's upgrade to r1 failed" out >/dev/null
          no grep -q -e '^rebuild' -e '^annotate' ${log}
          grep -cx held run/outcome >/dev/null
          [ ! -e metrics/upgrade-gate.prom ]
        '';
      }
      {
        desc = "and not again for that commit";
        succeed = ''
          nixlab-image-upgrade > out 2>&1
          ${started}1 ]
        '';
      }
      {
        desc = "the nodes can't be read (held or not?): no build, and it tries again next time";
        succeed = ''
          ${fresh { }}
          rm "$HOME/k/nodes.json"
          nixlab-image-upgrade > out 2>&1
          no grep -q '^rebuild' ${log}
          [ ! -e state/image-upgrade ]
          ${nodes [
            {
              name = "tmaster";
              upgrade = "done r0 200";
            }
          ]}
          nixlab-image-upgrade > out 2>&1
          ${started}2 ]
          grep -c 'rebuild switch .*rev=c1' ${log} >/dev/null
        '';
      }
      {
        desc = "a failed build: recorded as failed (the alert), tried again 5 minutes later, not at once";
        succeed = ''
          ${fresh { }}
          touch "$HOME/k/rebuild-fails"
          nixlab-image-upgrade > out 2>&1
          grep -cx 'annotate tworker failed c1 100' ${log} >/dev/null
          grep -cx 'nixlab_upgrade_success 0' metrics/upgrade.prom >/dev/null
          grep -c 'The upgrade failed (1 in a row): trying again in 5 minutes' out >/dev/null
          grep -cx 'nixlab_image_upgrade_failures{image="docker.io/nixlab-catalog/forgejo:abc123"} 1' metrics/image-upgrade.prom >/dev/null
          nixlab-image-upgrade > out 2>&1
          ${started}1 ]
          grep -c 'The last 1 tries failed: trying again' out >/dev/null
        '';
      }
      {
        desc = "a new commit doesn't skip the wait; once it's over, tried again, the wait doubling";
        succeed = ''
          echo c2 > "$HOME/k/main"
          nixlab-image-upgrade > out 2>&1
          ${started}1 ]
          ${waitOver}
          nixlab-image-upgrade > out 2>&1
          ${started}2 ]
          grep -c 'rebuild switch .*rev=c2#worker1' ${log} >/dev/null
          grep -c 'The upgrade failed (2 in a row): trying again in 10 minutes' out >/dev/null
          ${waitOver}
          nixlab-image-upgrade > out 2>&1
          ${started}3 ]
          grep -c 'The upgrade failed (3 in a row): trying again in 20 minutes' out >/dev/null
          grep -cx 'nixlab_image_upgrade_failures{image="docker.io/nixlab-catalog/forgejo:abc123"} 3' metrics/image-upgrade.prom >/dev/null
        '';
      }
      {
        desc = "an hour at most between two tries";
        succeed = ''
          echo "c2 7 $(($(date +%s) - 3000))" > state/image-upgrade
          nixlab-image-upgrade > out 2>&1
          ${started}3 ]
          grep -c 'The last 7 tries failed' out >/dev/null
          echo "c2 7 $(($(date +%s) - 3700))" > state/image-upgrade
          nixlab-image-upgrade > out 2>&1
          ${started}4 ]
          grep -c 'The upgrade failed (8 in a row): trying again in 60 minutes' out >/dev/null
        '';
      }
      {
        desc = "then it works: no failures any more, and not again for that commit";
        succeed = ''
          rm "$HOME/k/rebuild-fails"
          ${waitOver}
          nixlab-image-upgrade > out 2>&1
          ${started}5 ]
          grep -cx 'c2 0 0' state/image-upgrade >/dev/null
          grep -cx 'nixlab_image_upgrade_failures 0' metrics/image-upgrade.prom >/dev/null
          nixlab-image-upgrade > out 2>&1
          ${started}5 ]
          grep -c 'Already upgraded for main' out >/dev/null
        '';
      }
      {
        desc = "the commit alone in its file (written before the retries): done for that commit";
        succeed = ''
          ${fresh { }}
          mkdir -p state; echo c1 > state/image-upgrade
          nixlab-image-upgrade > out 2>&1
          [ ! -e ${log} ]
          grep -c 'Already upgraded for main' out >/dev/null
        '';
      }
      {
        desc = "the clock's run was already going (it joined it): the flag doesn't stay for the next run";
        succeed = ''
          ${fresh { }}
          touch "$HOME/k/joined"
          nixlab-image-upgrade > out 2>&1
          ${started}1 ]
          [ ! -e run/targeted ]
        '';
      }
    ];
  };

  # After a targeted run, the next node's nightly run still waits for this
  # node's own nightly run (the record kept its last start).
  image-switch-next-night =
    let
      next = import ../../modules/nixos/base/auto-upgrade/gate.nix {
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
        configName = "worker2";
        earlier = [ "tmaster" ];
        waitSeconds = 2;
        pollSeconds = 1;
        runDir = "run";
        metricsDir = "metrics";
      };
    in
    testLib.mkSandboxTest {
      name = "image-switch-next-night";
      runtimeInputs = [
        pkgs.coreutils
        next.upgrade
      ];
      inherit setup;
      steps = [
        {
          desc = "an earlier node's targeted upgrade (done c1, its last nightly start) doesn't count as tonight's step";
          succeed = ''
            ${fresh { }}
            # This node (the next one) last tried at 150; the earlier node's
            # targeted run kept its nightly start, 120.
            ${json "me.json" (node {
              name = "tworker";
              upgrade = "done r0 150";
            })}
            ${nodes [
              {
                name = "tmaster";
                upgrade = "done c1 120";
              }
            ]}
            nixlab-upgrade > out 2>&1
            grep -c "Waiting: tmaster hasn't upgraded yet" out >/dev/null
            no grep -q '^rebuild' ${log}
          '';
        }
      ];
    };
}
