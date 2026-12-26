# nixlab grow (tools/nodes/grow.nix), for real in the build sandbox against
# a copy of the template made one machine without Kubernetes (as nixlab
# start's "simple" makes it), each tool built from its own lab: it refuses
# what a push can't carry (an app's data without per-app backups) changing
# nothing, its dry run is the plan, and otherwise it turns vars.nix into a
# cluster's, commits that, and hands the new machine to add-node (a
# stand-in recording its call). A cluster already: it points at add-node.
{
  lib,
  pkgs,
  mkTools,
  mkTestLab,
  testLabArgs,
  soloMaster,
  testLib,
}:

let
  # One box (profile = "single", no Kubernetes) with the catalog's whoami
  # natively, or a cluster; its tools as mkFlake builds them.
  growOf =
    {
      single ? true,
      backups ? true,
    }:
    let
      args = {
        extraCatalog = ../catalog;
        overrides = {
          apps.whoami.enable = true;
        }
        // lib.optionalAttrs single {
          profile = "single";
          kubernetes.enable = false;
        }
        // lib.optionalAttrs backups {
          backups = {
            target = "s3://homelab-backup@auto/apps";
            s3Endpoint = "https://s3.example";
            apps.enable = true;
          };
        };
      }
      // lib.optionalAttrs single { replace.nodes.tmaster = soloMaster "192.168.1.10"; };
      lab = mkTestLab args;
    in
    "${
      (mkTools {
        inherit (testLabArgs args) vars extraCatalog;
        inherit (lab) catalogApps;
        appsData = import ../../lib/build/apps-data.nix {
          inherit lib;
          inherit (lab.nixidyEnv) config;
        };
      }).grow
    }/bin/nixlab-grow";
  grow = growOf { };
  noBackups = growOf { backups = false; };
  cluster = growOf { single = false; };
  # Records its call.
  addNode = pkgs.writeShellScript "fake-add-node" ''echo "add-node $*" > "$HOME/add-node.log"'';
  eval = expr: "nix-instantiate --eval -E '(import ./vars.nix).${expr}' 2>/dev/null";
in
{
  tool-grow = testLib.mkSandboxTest {
    name = "grow";
    runtimeInputs = with pkgs; [
      git
      nix
    ];
    setup = ''
      cp -r ${../../template} repo && chmod -R u+w repo && cd repo
      sed -i 's|^  profile = "cluster";|  profile = "single";\n  kubernetes.enable = false;  # apps run natively|' vars.nix
      git init -q -b main && git config user.email t@t && git config user.name t
      git add -A && git commit -qm init
      export NIXLAB_ADD_NODE=${addNode}
    '';
    steps = [
      {
        desc = "without per-app backups it refuses, naming the app whose data would stay behind, and changes nothing";
        succeed = ''
          if ${noBackups} w1 root@192.168.1.31 --yes >out.txt 2>&1; then exit 1; fi
          grep -c 'whoami' out.txt >/dev/null && grep -c 'backups.apps.enable' out.txt >/dev/null
          git diff --quiet && [ ! -e "$HOME/add-node.log" ]
        '';
      }
      {
        desc = "--dry-run: the plan, the app moving with its data, nothing changed";
        succeed = ''
          ${grow} w1 root@192.168.1.31 --dry-run > plan.txt
          grep -c 'profile = "cluster"' plan.txt >/dev/null
          grep -c 'nixlab add-node w1 root@192.168.1.31' plan.txt >/dev/null
          grep -c 'whoami: each one moves onto Kubernetes' plan.txt >/dev/null
          git diff --quiet && [ ! -e "$HOME/add-node.log" ]
        '';
      }
      {
        desc = "it makes vars.nix a cluster's (Kubernetes on), commits that, then adds the machine";
        succeed = ''
          ${grow} w1 root@192.168.1.31 --master --yes > out.txt
          [ "$(${eval "profile"})" = '"cluster"' ]
          [ "$(${eval "kubernetes.enable"})" = true ]
          [ "$(git log -1 --format=%s)" = 'lab: grow into a cluster (profile = "cluster")' ]
          git diff --quiet HEAD -- vars.nix
          grep -qx 'add-node w1 root@192.168.1.31 --master --yes' "$HOME/add-node.log"
        '';
      }
      {
        desc = "a name already in the lab is refused";
        succeed = "if ${grow} tmaster root@192.168.1.32 --dry-run >/dev/null 2>&1; then exit 1; fi";
      }
      {
        desc = "a cluster already: it points at add-node";
        succeed = ''
          if ${cluster} w2 root@192.168.1.32 --dry-run >/dev/null 2>err.txt; then exit 1; fi
          grep -c 'nixlab add-node' err.txt >/dev/null
        '';
      }
    ];
  };
}
