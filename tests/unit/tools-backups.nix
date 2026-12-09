# nixlab backup and nixlab restore, from your machine: what each runs, and
# where (--dry-run), for an app on Kubernetes with two volumes and a
# database dump, a native NixOS-module app, and a native one with a dump.
{
  baseVars,
  lib,
  mkTools,
  pkgs,
  testLib,
}:

let
  data = pkgs.writeText "apps.json" (
    builtins.toJSON {
      native = {
        kuma = {
          name = "kuma";
          node = "tmaster";
          module = true;
          unit = "uptime-kuma.service";
        };
        nc = {
          name = "nc";
          node = "tmaster";
          module = true;
          unit = "phpfpm-nc.service";
          nativeDirs."/dumps" = "/var/lib/private/dumps";
        };
      };
      kubernetes.notes = {
        namespace = "notes";
        volumes = [
          {
            path = "/data";
            claim = "notes-data";
          }
          {
            path = "/dumps";
            claim = "notes-dumps";
          }
        ];
      };
      workloads.notes = {
        namespace = "notes";
        kind = "deploy";
        name = "notes";
        container = "notes";
      };
      catalog =
        let
          dbRestore = {
            dumps = "/dumps";
            request = "/dumps/restore";
            native = {
              stop = [ "phpfpm-nc.service" ];
              start = [
                "nc-setup.service"
                "phpfpm-nc.service"
              ];
            };
          };
        in
        {
          notes = { inherit dbRestore; };
          nc = { inherit dbRestore; };
        };
    }
  );
  inherit
    (mkTools {
      vars = lib.recursiveUpdate baseVars { nodes.tmaster.address = "192.168.1.10"; };
    })
    backup
    restore
    ;
  # The node's commands, each recording how it was called in
  # $HOME/node.log ("sudo " before the command sudo ran); the node has no
  # backup unit for nc.
  nodeCommands = pkgs.symlinkJoin {
    name = "fake-node";
    paths =
      map
        (
          c:
          pkgs.writeShellScriptBin c ''
            { printf '%s' ${c}; printf ' [%s]' "$@"; echo; } >> "$HOME/node.log"
            [ "$*" != "cat nixlab-backup-nc.service" ] || exit 1
          ''
        )
        [
          "kubectl"
          "systemctl"
          "nixlab-backup-now"
          "nixlab-restore"
          "nixlab-restore-app"
        ]
      ++ [
        (pkgs.writeShellScriptBin "sudo" ''printf 'sudo ' >> "$HOME/node.log"; exec "$@"'')
      ];
  };
  # Runs what it's sent on that node (with bash, as a login shell bash).
  runningSsh = pkgs.writeShellScriptBin "fake-ssh" ''
    exec env -i HOME="$HOME" PATH="${nodeCommands}/bin:$PATH" ${pkgs.bash}/bin/bash -c "''${*: -1}"
  '';
in
testLib.withFishLogin [ "tool-backup-restore-run" ] {
  # nixlab backup and restore for real, against that node: what runs there,
  # each argument as the tool meant it.
  tool-backup-restore-run = testLib.mkSandboxTest {
    name = "backup-restore-run";
    runtimeInputs = [
      backup
      restore
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${data} NIXLAB_SSH=${runningSsh}/bin/fake-ssh";
    steps = [
      {
        desc = "backup: an app on Kubernetes, each of its volumes";
        succeed = ''
          nixlab-backup notes > out 2>&1 || { cat out; exit 1; }
          grep -x 'sudo nixlab-backup-now \[notes/notes-data\]' $HOME/node.log
          grep -x 'sudo nixlab-backup-now \[notes/notes-dumps\]' $HOME/node.log
        '';
      }
      {
        desc = "backup: a native app, its backup unit started";
        succeed = ''
          : > $HOME/node.log
          nixlab-backup kuma > out 2>&1 || { cat out; exit 1; }
          grep -x 'systemctl \[cat\] \[nixlab-backup-kuma.service\]' $HOME/node.log
          grep -x 'sudo systemctl \[start\] \[nixlab-backup-kuma.service\]' $HOME/node.log
        '';
      }
      {
        desc = "backup: a native app without a backup unit: said so, its exit status 3, nothing started";
        succeed = ''
          : > $HOME/node.log
          status=0; nixlab-backup nc > out 2>&1 || status=$?
          [ "$status" = 3 ]
          grep -F 'nc has no backups on tmaster' out
          if grep -F start $HOME/node.log; then exit 1; fi
        '';
      }
      {
        desc = "restore: an app on Kubernetes, each volume, as of a time";
        succeed = ''
          : > $HOME/node.log
          nixlab-restore --yes --as-of 2026-12-01T03:00:00Z notes > out 2>&1 || { cat out; exit 1; }
          grep -x 'sudo nixlab-restore \[notes/notes-data\] \[--yes\] \[--as-of\] \[2026-12-01T03:00:00Z\]' $HOME/node.log
          grep -x 'sudo nixlab-restore \[notes/notes-dumps\] \[--yes\] \[--as-of\] \[2026-12-01T03:00:00Z\]' $HOME/node.log
        '';
      }
      {
        desc = "restore: a native app on its node";
        succeed = ''
          : > $HOME/node.log
          nixlab-restore --yes kuma > out 2>&1 || { cat out; exit 1; }
          grep -x 'sudo nixlab-restore-app \[kuma\]' $HOME/node.log
        '';
      }
      {
        desc = "restore --db on Kubernetes: the request in its dumps (the inner command one argument, its $PATH for the container), then the app restarts";
        succeed = ''
          : > $HOME/node.log
          nixlab-restore --yes --db notes > out 2>&1 || { cat out; exit 1; }
          grep -xF 'sudo kubectl [--kubeconfig] [/etc/rancher/k3s/k3s.yaml] [-n] [notes] [exec] [deploy/notes] [-c] [notes] [--] [/bin/sh] [-c] [PATH=/run/current-system/sw/bin:$PATH; touch /dumps/restore]' $HOME/node.log
          grep -xF 'sudo kubectl [--kubeconfig] [/etc/rancher/k3s/k3s.yaml] [-n] [notes] [rollout] [restart] [deploy/notes]' $HOME/node.log
        '';
      }
    ];
  };

  tool-backup-restore = testLib.mkSandboxTest {
    name = "backup-restore";
    runtimeInputs = [
      backup
      restore
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${data}";
    steps = [
      {
        desc = "backup: an app on Kubernetes, each of its volumes, on a master";
        succeed = "nixlab-backup --dry-run notes > out && grep -F 'over SSH as ci@192.168.1.10:' out && grep -F 'for c in notes-data notes-dumps; do sudo nixlab-backup-now notes/$c || exit; done' out";
      }
      {
        desc = "backup: a native app, its backup unit on its node";
        succeed = "nixlab-backup --dry-run kuma | grep -F 'sudo systemctl start nixlab-backup-kuma.service'";
      }
      {
        desc = "backup --all: every app with data";
        succeed = "nixlab-backup --dry-run --all > out && grep -F 'nixlab-backup-now notes/' out && grep -F 'nixlab-backup-kuma.service' out && grep -F 'nixlab-backup-nc.service' out";
      }
      {
        desc = "restore: an app on Kubernetes, each volume, as of a time";
        succeed = "nixlab-restore --dry-run --as-of 2026-12-01T03:00:00Z notes | grep -F 'sudo nixlab-restore notes/$c --yes --as-of 2026-12-01T03:00:00Z || exit'";
      }
      {
        desc = "restore: a native app on its node";
        succeed = "nixlab-restore --dry-run kuma | grep -F 'sudo nixlab-restore-app kuma'";
      }
      {
        desc = "restore --all needs --as-of; with it, Kubernetes' and every native app";
        succeed = "if nixlab-restore --all --dry-run 2>err; then exit 1; fi; grep -F 'needs --as-of' err && nixlab-restore --all --as-of 2026-12-01T03:00:00Z --dry-run > out && grep -F 'sudo nixlab-restore-all --yes --as-of 2026-12-01T03:00:00Z' out && grep -F 'nixlab-restore-app kuma --as-of' out";
      }
      {
        desc = "restore --db on Kubernetes: the request in its dumps, then the app restarts";
        succeed = "nixlab-restore --dry-run --db notes > out && grep -F 'exec deploy/notes -c notes -- /bin/sh -c' out && grep -F 'touch /dumps/restore' out && grep -F 'rollout restart deploy/notes' out && ! grep -F 'nixlab-restore notes/' out";
      }
      {
        desc = "restore --db --as-of: its dumps restored to then first";
        succeed = "nixlab-restore --dry-run --db --as-of 2026-12-01T03:00:00Z notes | grep -F 'sudo nixlab-restore notes/notes-dumps --yes --as-of 2026-12-01T03:00:00Z'";
      }
      {
        desc = "restore --db natively: its dumps path, the request where its node keeps it, its units";
        succeed = "nixlab-restore --dry-run --db --as-of 2026-12-01T03:00:00Z nc > out && grep -F 'sudo nixlab-restore-app nc --as-of 2026-12-01T03:00:00Z --path /dumps' out && grep -F 'sudo systemctl stop phpfpm-nc.service && sudo touch /var/lib/private/dumps/restore && sudo systemctl start nc-setup.service phpfpm-nc.service' out";
      }
      {
        desc = "--db <namespace>/<name>: a nixlab.database from its newest dump, on a master";
        succeed = "nixlab-restore --dry-run --db myapp/myapp-db | grep -F 'sudo nixlab-restore-db myapp/myapp-db --yes'";
      }
      {
        desc = "--storage-class: an app's every volume, or one, recreated on the class by nixlab-restore on a master";
        succeed = "nixlab-restore --dry-run --storage-class longhorn notes > out && grep -F 'for v in notes/notes-data notes/notes-dumps; do sudo nixlab-restore $v --storage-class longhorn --yes || exit; done' out && nixlab-restore --dry-run --storage-class longhorn notes/notes-data | grep -F 'for v in notes/notes-data; do'";
      }
      {
        desc = "--storage-class: refused for a native app, and with --as-of";
        succeed = "if nixlab-restore --dry-run --storage-class longhorn kuma 2>err; then exit 1; fi; grep -F 'kuma runs natively' err && if nixlab-restore --dry-run --storage-class longhorn --as-of 2026-12-01T00:00:00Z notes 2>err; then exit 1; fi; grep -F 'not with --as-of' err";
      }
      {
        desc = "--db for an app without a dump is refused";
        succeed = "if nixlab-restore --dry-run --db kuma 2>err; then exit 1; fi; grep -F 'kuma has no database dump' err";
      }
      {
        desc = "an unknown app lists the apps with data";
        succeed = "if nixlab-restore --dry-run nope 2>err; then exit 1; fi; grep -F 'No app named \"nope\"' err && grep -x '  notes' err";
      }
      {
        desc = "without --yes, it asks first, and a wrong answer cancels before anything runs";
        succeed = "if echo wrong | NIXLAB_SSH=false nixlab-restore notes > out 2>&1; then exit 1; fi; grep -F 'Cancelled.' out";
      }
    ];
  };
}
