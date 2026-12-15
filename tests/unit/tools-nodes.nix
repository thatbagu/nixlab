# The commands that change the lab's machines (remove-node, promote), the
# ones that wake a sleeping node first (status, upgrade, logs), status
# --offline (the routes table) and doctor --fix, in the build sandbox. The
# nodes are a stand-in ssh: it answers kubectl's questions as a cluster
# would (every node Ready, Longhorn with nothing to move) and records every
# command; nixlab upgrade is a stand-in that records which node it upgraded
# and makes it a control-plane node.
{
  labs,
  lib,
  mkTools,
  baseVars,
  pkgs,
  testLib,
  tools,
}:

let
  node = name: master: address: {
    hostname = name;
    inherit master address;
    disk = "/dev/sda";
    tags = [
      "homelab"
      (if master then "master" else "worker")
    ];
  };
  # One master, four workers; w1 wakes with Wake-on-LAN.
  vars = baseVars // {
    nodes = {
      m1 = node "m1" true "192.168.1.10";
      w1 = node "w1" false "192.168.1.11" // {
        wakeOnLan = {
          interface = "eth0";
          mac = "aa:bb:cc:dd:ee:01";
        };
      };
      w2 = node "w2" false "192.168.1.12";
      w3 = node "w3" false "192.168.1.13";
      w4 = node "w4" false "192.168.1.14";
    };
  };
  t = mkTools { inherit vars; };
  # The same lab with Kubernetes but without Longhorn (k3s' local-path).
  noLonghorn = mkTools { vars = lib.recursiveUpdate vars { longhorn.enable = false; }; };
  # Three masters: removing one would leave two.
  threeMasters =
    (mkTools {
      vars = baseVars // {
        nodes = {
          m1 = node "m1" true "192.168.1.10";
          m2 = node "m2" true "192.168.1.20";
          m3 = node "m3" true "192.168.1.30";
          w1 = node "w1" false "192.168.1.11";
        };
      };
    }).remove-node;
  mastersFile = pkgs.writeText "vars.nix" ''
    {
      nodes = {
        m1 = { hostname = "m1"; master = true; disk = "/dev/sda"; tags = [ "homelab" "master" ]; address = "192.168.1.10"; };
        m2 = { hostname = "m2"; master = true; disk = "/dev/sda"; tags = [ "homelab" "master" ]; address = "192.168.1.20"; };
        m3 = { hostname = "m3"; master = true; disk = "/dev/sda"; tags = [ "homelab" "master" ]; address = "192.168.1.30"; };
        w1 = { hostname = "w1"; master = false; disk = "/dev/sda"; tags = [ "homelab" "worker" ]; address = "192.168.1.11"; };
      };
    }
  '';
  # etcd's three members, as etcdctl lists them (k3s' member names).
  members = pkgs.writeText "members" ''
    aaa1,started,m1-0a1b2c3d,https://192.168.1.10:2380,https://192.168.1.10:2379,false
    bbb2,started,m2-4e5f6a7b,https://192.168.1.20:2380,https://192.168.1.20:2379,false
    ccc3,started,m3-8c9d0e1f,https://192.168.1.30:2380,https://192.168.1.30:2379,false
  '';

  # The repository's vars.nix: w1 over several lines, w3 still named by a
  # setting.
  varsFile = pkgs.writeText "vars.nix" ''
    {
      username = "ci";
      nodes = {
        m1 = { hostname = "m1"; master = true; disk = "/dev/sda"; tags = [ "homelab" "master" ]; address = "192.168.1.10"; };
        w1 = {
          hostname = "w1";
          master = false;
          disk = "/dev/sda";
          tags = [ "homelab" "worker" ];
          address = "192.168.1.11";
          wakeOnLan = { interface = "eth0"; mac = "aa:bb:cc:dd:ee:01"; }; # wakes up
        };
        w2 = { hostname = "w2"; master = false; disk = "/dev/sda"; tags = [ "homelab" "worker" ]; address = "192.168.1.12"; };
        w3 = { hostname = "w3"; master = false; disk = "/dev/sda"; tags = [ "homelab" "worker" ]; address = "192.168.1.13"; };
        w4 = { hostname = "w4"; master = false; disk = "/dev/sda"; tags = [ "homelab" "worker" ]; address = "192.168.1.14"; };
      };
      apps.uptime-kuma.node = "w3";
    }
  '';

  # The nodes. $HOME/asleep: addresses that don't answer until the fake
  # wakeonlan ran ($HOME/woken); $HOME/pdb: drains fail; $HOME/cp-<node>:
  # it's a control-plane node. etcd (etcdctl on a master): $HOME/members,
  # "<id>,started,<name>,..." per line; $HOME/k3s-removes: deleting a
  # master's node removes its member (else only etcdctl member remove does);
  # $HOME/stuck: member remove fails.
  ssh = pkgs.writeShellScriptBin "fake-ssh" ''
    cmd="$(${testLib.sshCommand} "''${@: -1}")"; host="''${@: -2:1}"; host=''${host#*@}
    echo "$host $cmd" >> "$HOME/ssh.log"
    if grep -qx "$host" "$HOME/asleep" 2>/dev/null && [ ! -e "$HOME/woken" ]; then exit 255; fi
    case "$cmd" in
      *"systemctl cat nixos-upgrade.service"*) echo nightly ;;
      *"get node "*control-plane*)
        n=''${cmd#*get node }; n=''${n%% *}
        if [ -e "$HOME/cp-$n" ]; then echo true; fi ;;
      *"get node "*Ready*) echo True ;;
      *"get replicas.longhorn.io"*|*"get volumes.longhorn.io"*) echo '{"items":[]}' ;;
      *etcdctl*"member list"*) sed 's/,/, /g' "$HOME/members" ;;
      *etcdctl*"member remove "*)
        [ ! -e "$HOME/stuck" ] || exit 1
        id=''${cmd##*member remove }
        grep -v "^$id," "$HOME/members" > "$HOME/m" || true; mv "$HOME/m" "$HOME/members" ;;
      *"get --raw /readyz"*) echo ok ;;
      *"delete node "*)
        n=''${cmd#*delete node }; n=''${n%% *}
        if [ -e "$HOME/k3s-removes" ] && [ -e "$HOME/members" ]; then grep -v ",$n-" "$HOME/members" > "$HOME/m" || true; mv "$HOME/m" "$HOME/members"; fi ;;
      *" drain "*) if [ -e "$HOME/pdb" ]; then echo "Cannot evict pod as it would violate the pod's disruption budget." >&2; exit 1; fi ;;
    esac
    exit 0
  '';
  upgrade = pkgs.writeShellScriptBin "fake-upgrade" ''
    echo "upgrade $*" >> "$HOME/upgrade.log"
    touch "$HOME/cp-$1"
  '';
  wakeonlan = pkgs.writeShellScriptBin "fake-wakeonlan" ''
    echo "wakeonlan $*" >> "$HOME/wol.log"
    [ -n "''${NO_WAKE:-}" ] || touch "$HOME/woken"
  '';

  # A repository with that vars.nix and the workers' hardware configs,
  # committed and pushed to its remote's main.
  repo = repoWith varsFile;
  repoWith = file: ''
    git init -q --bare -b main remote.git
    mkdir repo && cd repo && git init -q -b main
    touch flake.nix && cp ${file} vars.nix && chmod u+w vars.nix
    for n in m2 m3 w1 w2 w3 w4; do mkdir -p hosts/$n && echo '{ }' > hosts/$n/hardware-configuration.nix; done
    git add -A && git -c user.name=t -c user.email=t@t commit -qm lab
    git remote add origin ../remote.git && git push -q -u origin main 2>/dev/null
    export NIXLAB_SSH=${ssh}/bin/fake-ssh NIXLAB_UPGRADE=${upgrade}/bin/fake-upgrade \
      NIXLAB_WAKEONLAN=${wakeonlan}/bin/fake-wakeonlan NIXLAB_POLL=0 NIXLAB_WAKE_INTERVAL=0
  '';
  inputs = [
    pkgs.git
    pkgs.nix
  ];
  evalVars =
    expr:
    "nix-instantiate --eval --strict -E 'let n = (import ./vars.nix).nodes; in ${expr}' 2>/dev/null";
  # (Steps run under set -e, which skips a failing command that isn't the
  # last of an && list, and any `! command`: one check per line, and
  # `no <command>` for one that must fail.)
  no = ''no() { if "$@"; then return 1; fi; }'';
in
testLib.withFishLogin [ "tool-remove-node" "tool-remove-masters" "tool-auto-wake" ] {
  tool-remove-node = testLib.mkSandboxTest {
    name = "remove-node";
    runtimeInputs = [ t.remove-node ] ++ inputs;
    setup = no + "\n" + repo;
    steps = [
      {
        desc = "--dry-run lists the steps and changes nothing";
        succeed = ''
          nixlab-remove-node w1 --dry-run > out
          grep -F 'cordon w1, move its Longhorn replicas to the other nodes, drain it and wait for Longhorn' out
          grep -F 'remove w1 from vars.nix and hosts/w1/' out
          git diff --quiet
          no test -e $HOME/ssh.log
        '';
      }
      {
        desc = "refused: an unknown node, the last master, a node a setting still names (with the line)";
        succeed = ''
          no nixlab-remove-node nope --dry-run 2>err
          grep -F "nope isn't a node in vars.nix" err
          no nixlab-remove-node m1 --dry-run 2>err
          grep -F 'That removes the last master' err
          no nixlab-remove-node w3 --dry-run 2>err
          grep -F 'These settings still name w3' err
          grep -F 'vars.nix:17:   apps.uptime-kuma.node = "w3";' err
        '';
      }
      {
        desc = "refused: a master that would leave an even number of them, explained; two at once isn't";
        succeed = ''
          no ${threeMasters}/bin/nixlab-remove-node m2 --dry-run 2>err
          grep -F 'That leaves 2 masters' err
          grep -F 'etcd' err
          grep -F 'Remove two masters (nixlab remove-node <a> <b>: one after the other' err
          ${threeMasters}/bin/nixlab-remove-node m2 m3 --dry-run 2>err || true
          no grep -F 'masters' err
        '';
      }
      {
        desc = "without a terminal or --yes: refused, nothing changed";
        succeed = ''
          no nixlab-remove-node w1 2>err </dev/null
          grep -F 'Add --yes' err
          git diff --quiet
          no test -e $HOME/ssh.log
        '';
      }
      {
        desc = "a drain that fails (a PodDisruptionBudget): it stops, cordoned, nothing deleted or edited";
        succeed = ''
          touch $HOME/pdb
          no nixlab-remove-node w4 --yes > out 2>&1
          rm $HOME/pdb
          grep -F "Couldn't drain w4" out
          grep -F 'It stays cordoned' out
          grep -F '192.168.1.10 KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl cordon w4' $HOME/ssh.log
          no grep -F 'delete node w4' $HOME/ssh.log
          git diff --quiet
        '';
      }
      {
        desc = "a worker: cordoned, its Longhorn replicas moved, drained, k3s stopped, deleted from the cluster and Longhorn";
        succeed = ''
          : > $HOME/ssh.log
          nixlab-remove-node w1 --yes > out 2>&1 || { cat out; exit 1; }
          k='192.168.1.10 KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl'
          grep -n . $HOME/ssh.log > log
          line() { grep -F "$1" log | head -1 | cut -d: -f1; }
          [ "$(line "$k cordon w1")" -lt "$(line 'evictionRequested')" ]
          [ "$(line 'evictionRequested')" -lt "$(line "$k drain w1 --ignore-daemonsets --delete-emptydir-data")" ]
          [ "$(line "$k drain w1")" -lt "$(line '192.168.1.11 sudo systemctl mask --runtime --now k3s.service')" ]
          [ "$(line '192.168.1.11 sudo systemctl mask')" -lt "$(line "$k delete node w1")" ]
          grep -F "$k -n longhorn-system delete nodes.longhorn.io w1" log
        '';
      }
      {
        desc = "...then out of vars.nix (its lines only: it still evaluates) and hosts/, committed and pushed";
        succeed = ''
          [ "$(${evalVars "builtins.attrNames n"})" = '[ "m1" "w2" "w3" "w4" ]' ]
          no grep -q 'w1' vars.nix
          no test -e hosts/w1
          [ "$(git log -1 --format=%s)" = "nodes: remove w1" ]
          [ "$(git show --format= --name-only HEAD | sort | tr '\n' ' ')" = "hosts/w1/hardware-configuration.nix vars.nix " ]
          [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ]
          git diff --quiet HEAD
          grep -F 'still runs NixOS (k3s stopped until the next boot)' out
        '';
      }
      {
        desc = "--poweroff powers it off over SSH";
        succeed = ''
          nixlab-remove-node w2 --yes --poweroff > out 2>&1 || { cat out; exit 1; }
          grep -F '192.168.1.12 sudo systemctl poweroff' $HOME/ssh.log
          [ "$(git log -1 --format=%s)" = "nodes: remove w2" ]
        '';
      }
    ];
  };

  # Masters leave one at a time, each out of etcd (checked; etcdctl member
  # remove when deleting the node didn't do it) and the API healthy before
  # the next. Only the end state needs an odd number of masters.
  tool-remove-masters = testLib.mkSandboxTest {
    name = "remove-masters";
    runtimeInputs = [ threeMasters ] ++ inputs;
    setup = ''
      ${no}
      ${repoWith mastersFile}
      git tag lab
      export NIXLAB_ETCD_TIMEOUT=0
      # The lab as it was, with etcd's three members.
      reset() {
        git reset -q --hard lab && git push -q -f origin HEAD:main 2>/dev/null
        cp ${members} $HOME/members && chmod u+w $HOME/members
        rm -f $HOME/k3s-removes $HOME/stuck; : > $HOME/ssh.log
      }
      line() { grep -nF "$1" $HOME/ssh.log | head -1 | cut -d: -f1; }
    '';
    steps = [
      {
        desc = "one master of three: refused (two left); two: the end state, one, is fine";
        succeed = ''
          reset
          no nixlab-remove-node m2 --dry-run 2>err
          grep -F 'That leaves 2 masters' err
          nixlab-remove-node m2 m3 --dry-run
        '';
      }
      {
        desc = "k3s didn't remove the member: etcdctl member remove does, said so; membership 3 -> 2 -> 1";
        succeed = ''
          reset
          nixlab-remove-node m2 m3 --yes > out 2>&1 || { cat out; exit 1; }
          grep -F "etcd: kubectl delete node didn't remove m2's member (bbb2): removing it with etcdctl member remove" out
          grep -F "etcd: m2's member is gone (3 -> 2 members)" out
          grep -F "etcd: m3's member is gone (2 -> 1 members)" out
          [ "$(cut -d, -f1 $HOME/members)" = aaa1 ]
          grep -F 'server-client.crt' $HOME/ssh.log
        '';
      }
      {
        desc = "...one at a time: m2 out of etcd, stopped and the API healthy before m3 is drained";
        succeed = ''
          [ "$(line 'kubectl delete node m2')" -lt "$(line 'member remove bbb2')" ]
          [ "$(line 'member remove bbb2')" -lt "$(line '192.168.1.20 sudo systemctl mask')" ]
          [ "$(line '192.168.1.20 sudo systemctl mask')" -lt "$(line 'get --raw /readyz')" ]
          [ "$(line 'get --raw /readyz')" -lt "$(line 'kubectl drain m3')" ]
          [ "$(line 'kubectl drain m3')" -lt "$(line 'member remove ccc3')" ]
          [ "$(nix-instantiate --eval --strict -E 'builtins.attrNames (import ./vars.nix).nodes' 2>/dev/null)" = '[ "m1" "w1" ]' ]
          [ "$(git log -1 --format=%s)" = "nodes: remove m2 m3" ]
        '';
      }
      {
        desc = "k3s removed the member itself: checked, no etcdctl member remove";
        succeed = ''
          reset
          touch $HOME/k3s-removes
          nixlab-remove-node m2 m3 --yes > out 2>&1 || { cat out; exit 1; }
          grep -F "etcd: m2's member is gone (3 -> 2 members)" out
          no grep -F "didn't remove" out
          no grep -F 'member remove' $HOME/ssh.log
          [ "$(cut -d, -f1 $HOME/members)" = aaa1 ]
        '';
      }
      {
        desc = "the member can't be removed: it stops there, m3 untouched, vars.nix unchanged";
        succeed = ''
          reset
          touch $HOME/stuck
          no nixlab-remove-node m2 m3 --yes > out 2>&1
          grep -F "Couldn't remove m2's etcd member (bbb2)" out
          no grep -F 'drain m3' $HOME/ssh.log
          no grep -F '192.168.1.20 sudo systemctl mask' $HOME/ssh.log
          git diff --quiet HEAD
          [ "$(git rev-parse HEAD)" = "$(git rev-parse lab)" ]
        '';
      }
    ];
  };

  tool-promote = testLib.mkSandboxTest {
    name = "promote";
    runtimeInputs = [ t.promote ] ++ inputs;
    setup = no + "\n" + repo;
    steps = [
      {
        desc = "refused: one worker alone (two masters), explained";
        succeed = ''
          no nixlab-promote w1 --dry-run 2>err
          grep -F 'That makes 2 masters' err
          grep -F 'etcd' err
          grep -F 'Promote two workers at once' err
        '';
      }
      {
        desc = "--dry-run for two lists the steps and changes nothing";
        succeed = ''
          nixlab-promote w1 w2 --dry-run > out
          grep -F 'master = true on w1 w2, clusterInit = true on m1' out
          grep -F 'upgrade the masters (m1)' out
          git diff --quiet
          no test -e $HOME/ssh.log
          no test -e $HOME/upgrade.log
        '';
      }
      {
        desc = "two workers: vars.nix changed (master, the tag, clusterInit on m1), committed and pushed";
        succeed = ''
          nixlab-promote w1 w2 --yes > out 2>&1 || { cat out; exit 1; }
          [ "$(${evalVars "[ n.w1.master n.w2.master n.w3.master n.m1.clusterInit n.w1.tags ]"})" = '[ true true false true [ "homelab" "master" ] ]' ]
          [ "$(git log -1 --format=%s)" = "nodes: promote w1 w2 to master" ]
          [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ]
        '';
      }
      {
        desc = "...then the master upgraded first, and each worker drained, deleted, upgraded, and Longhorn restarted on it";
        succeed = ''
          [ "$(tr '\n' ' ' < $HOME/upgrade.log)" = "upgrade m1 upgrade w1 upgrade w2 " ]
          k='192.168.1.10 KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl'
          grep -n . $HOME/ssh.log > log
          line() { grep -F "$1" log | head -1 | cut -d: -f1; }
          [ "$(line "$k drain w1")" -lt "$(line "$k delete node w1")" ]
          [ "$(line "$k delete node w1")" -lt "$(line "$k drain w2")" ]
          grep -F "$k -n longhorn-system delete pod --field-selector spec.nodeName=w1" log
          grep -F 'w2 is a master.' out
          grep -F 'Done: w1 w2 are master(s): 3 masters.' out
        '';
      }
      {
        desc = "run again: nothing to change, both are in the control plane already";
        succeed = ''
          nixlab-promote w1 w2 --yes > out 2>&1 || { cat out; exit 1; }
          grep -F 'w1 is in the control plane already' out
          [ "$(git log -1 --format=%s)" = "nodes: promote w1 w2 to master" ]
        '';
      }
    ];
  };

  # A node with wakeOnLan that doesn't answer: woken, waited for, then the
  # command goes on.
  tool-auto-wake = testLib.mkSandboxTest {
    name = "auto-wake";
    # (t.upgrade: the let's upgrade is the stand-in.)
    runtimeInputs = [
      t.status
      t.upgrade
      t.logs
    ];
    setup = ''
      ${no}
      mkdir repo && cd repo && touch flake.nix vars.nix
      echo 192.168.1.11 > $HOME/asleep
      export NIXLAB_SSH=${ssh}/bin/fake-ssh NIXLAB_WAKEONLAN=${wakeonlan}/bin/fake-wakeonlan NIXLAB_WAKE_INTERVAL=0
    '';
    steps = [
      {
        desc = "status: waking w1, then it's reachable in the table";
        succeed = ''
          nixlab-status > out 2>&1 || true
          grep -F "waking w1: it doesn't answer over SSH at 192.168.1.11" out
          grep -F 'w1 is awake.' out
          grep -x 'wakeonlan aa:bb:cc:dd:ee:01' $HOME/wol.log
          grep -E '^w1 +192.168.1.11 +yes ' out
        '';
      }
      {
        desc = "a node without wakeOnLan isn't woken";
        succeed = "[ \"$(wc -l < $HOME/wol.log)\" = 1 ]";
      }
      {
        desc = "upgrade wakes it before upgrading it";
        succeed = ''
          rm $HOME/woken $HOME/wol.log
          nixlab-upgrade w1 > out 2>&1 || { cat out; exit 1; }
          grep -F 'waking w1' out
          grep -F 'w1 is awake.' out
          grep -F '192.168.1.11 sudo systemctl start nixos-upgrade.service' $HOME/ssh.log
        '';
      }
      {
        desc = "logs wakes it before reading its journal";
        succeed = ''
          rm $HOME/woken $HOME/wol.log
          nixlab-logs w1 > out 2>&1 || { cat out; exit 1; }
          grep -F 'w1 is awake.' out
          grep -x 'wakeonlan aa:bb:cc:dd:ee:01' $HOME/wol.log
        '';
      }
      {
        desc = "a node that doesn't wake: said so, after the timeout (status goes on)";
        succeed = ''
          rm $HOME/woken
          NO_WAKE=1 NIXLAB_WAKE_TIMEOUT=0 nixlab-status > out 2>&1 || true
          grep -F "w1 didn't wake up within 0s" out
          grep -E '^w1 +192.168.1.11 +NO' out
        '';
      }
    ];
  };

  # status --offline prints what routes prints (routes: and a note).
  tool-status-offline =
    let
      data = pkgs.writeText "apps.json" (
        builtins.toJSON (
          import ../../lib/build/apps-data.nix {
            inherit lib;
            inherit (labs.native-apps.nixidyEnv) config;
            # As mkFlake hands it (the routes table doesn't read it).
            catalog = labs.native-apps.catalogApps;
          }
        )
      );
    in
    testLib.mkSandboxTest {
      name = "status-offline";
      runtimeInputs = [
        tools.status
        tools.routes
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${data} NIXLAB_SSH=false";
      steps = [
        {
          desc = "the same table as routes, without SSH";
          succeed = ''
            nixlab-status --offline > a
            nixlab-routes > b 2>err
            grep -E '^whoami.yourdomain.example.com +lan +whoami +node tmaster' a
            cmp a b
            grep -F 'nixlab routes is nixlab status --offline now' err
          '';
        }
        {
          desc = "--routes is the same; --json as routes --json";
          succeed = ''
            nixlab-status --routes | cmp - a
            [ "$(nixlab-status --offline --json)" = "$(nixlab-routes --json 2>/dev/null)" ]
          '';
        }
      ];
    };

  # doctor --fix: what it can fix itself, fixed and committed; a rename it
  # can't make unambiguously, reported and left alone.
  tool-doctor-fix = testLib.mkSandboxTest {
    name = "doctor-fix";
    runtimeInputs = [
      tools.init
      tools.doctor
      pkgs.sops
    ]
    ++ inputs;
    setup = ''
      ${no}
      git init -q --bare -b main remote.git
      cp -r ${../../template} repo && chmod -R u+w repo && cd repo
      git init -q -b main && git add -A
      printf 'pw-test-1\npw-test-1\n' | nixlab-init >/dev/null
      # (The sandbox has no /usr/bin/env, for the leak guard.)
      sed -i "1s|.*|#!$(command -v bash)|" .githooks/pre-commit
      git config --unset core.hooksPath
      # Settings from older releases: two plain renames, and an app that
      # sets both the old and the new name.
      sed -i '$d' vars.nix
      cat >> vars.nix <<'EOF'
        wireguardUsers.zed = { ip = "10.0.100.9"; group = "family"; publicKeySecret = "zed_wg_public_key"; nextcloudUser = "zed@home"; };
        apps.vaultwarden.nixos = { services.vaultwarden.config.SIGNUPS_ALLOWED = false; };
        apps.jellyfin = { nixos = { a = 1; }; native = { b = 2; }; };
      }
      EOF
      # A catalog entry of our own still on native.state/stateMap (one
      # literal volume: doctor --fix can rewrite it), and one doctor --fix
      # can't follow with confidence (several volumes).
      mkdir -p catalog
      cat > catalog/widget.nix <<'EOF'
      { lib, ... }:
      {
        meta = { category = "Testing"; description = "x"; homepage = "y"; health = "/h"; };
        native = {
          port = 8080;
          state = {
            "/var/lib/widget" = "1Gi";
          };
          nixos = app: { services.widget.enable = true; };
        };
        kubernetes = app: { image = "widget:1"; };
        stateMap."/var/lib/widget" = "/data";
      }
      EOF
      cat > catalog/gadget.nix <<'EOF'
      { lib, ... }:
      {
        meta = { category = "Testing"; description = "x"; homepage = "y"; health = "/h"; };
        native = {
          port = 8081;
          state = app: { "/a" = "1Gi"; "/b" = "2Gi"; };
          nixos = app: { services.gadget.enable = true; };
        };
        kubernetes = app: { image = "gadget:1"; };
      }
      EOF
      git add -A && git -c user.name=t -c user.email=t@t commit -qm lab
      git remote add origin ../remote.git && git push -q -u origin main 2>/dev/null
      export NIXLAB_SSH=false
    '';
    steps = [
      {
        desc = "doctor lists them, marking what --fix does";
        succeed = ''
          no nixlab-doctor > out 2>&1
          grep -F "the leak guard isn't on" out
          grep -F 'fix: git config core.hooksPath .githooks (nixlab doctor --fix does it)' out
          grep -F 'nextcloudUser was renamed to ssoUser (v0.34): zed' out
          grep -F 'apps.vaultwarden.nixos was renamed to apps.vaultwarden.native' out
          grep -F 'apps.jellyfin.nixos was renamed to apps.jellyfin.native, and apps.jellyfin sets both' out
          grep -F 'catalog/widget.nix still has native.state, stateMap or noBackup' out
          grep -F 'fix: rewrite it as volumes.<name>' out
          grep -F 'catalog/gadget.nix still has native.state, stateMap or noBackup' out
          grep -F "its native.state isn't one literal volume" out
          git diff --quiet
        '';
      }
      {
        desc = "--fix: the leak guard on, the renames rewritten (vars.nix still evaluates, same values)";
        succeed = ''
          nixlab-doctor --fix > out 2>&1 || true
          [ "$(git config core.hooksPath)" = .githooks ]
          grep -F 'turned the leak guard on' out
          grep -F 'rewrote vars.nix: apps.vaultwarden.nixos was renamed' out
          [ "$(nix-instantiate --eval --strict -E 'let v = import ./vars.nix; in [ v.wireguardUsers.zed.ssoUser (v.wireguardUsers.zed ? nextcloudUser) v.apps.vaultwarden.native.services.vaultwarden.config.SIGNUPS_ALLOWED (v.apps.vaultwarden ? nixos) ]' 2>/dev/null)" = '[ "zed@home" false false false ]' ]
        '';
      }
      {
        desc = "...the ambiguous one reported, not rewritten";
        succeed = ''
          grep -F 'apps.jellyfin sets both' out
          grep -F 'fix: merge apps.jellyfin.nixos into apps.jellyfin.native' out
          grep -F 'apps.jellyfin = { nixos = { a = 1; }; native = { b = 2; }; };' vars.nix
        '';
      }
      {
        desc = "...catalog/widget.nix rewritten as volumes, catalog/gadget.nix (several volumes) left for us";
        succeed = ''
          grep -F 'rewrote catalog/widget.nix' out
          grep -F 'volumes.var-lib-widget' catalog/widget.nix
          ! grep -qE 'stateMap|noBackup|\bstate\b' catalog/widget.nix
          grep -F 'state = app: { "/a" = "1Gi"; "/b" = "2Gi"; };' catalog/gadget.nix
        '';
      }
      {
        desc = "...and what it changed committed and pushed";
        succeed = ''
          git log -1 --format=%s | grep -E '^doctor --fix: .*leak guard.*renamed settings'
          git show --format= --name-only HEAD | grep -x vars.nix
          [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ]
        '';
      }
    ];
  };

  # Without Longhorn, remove-node and promote build (shellcheck: the
  # Longhorn helpers aren't called) and never ask Longhorn.
  tool-nodes-no-longhorn = testLib.mkSandboxTest {
    name = "nodes-no-longhorn";
    runtimeInputs = [
      noLonghorn.remove-node
      noLonghorn.promote
    ]
    ++ inputs;
    setup = no + "\n" + repo;
    steps = [
      {
        desc = "--dry-run: the steps, no Longhorn in them";
        succeed = ''
          nixlab-remove-node w1 --dry-run > out
          grep -F 'cordon w1, drain it' out
          no grep -i longhorn out
          nixlab-promote w1 w2 --dry-run > out
          grep -F 'master = true on w1 w2' out
          no grep -i longhorn out
        '';
      }
      {
        desc = "a worker removed without asking Longhorn";
        succeed = ''
          nixlab-remove-node w2 --yes > out 2>&1 || { cat out; exit 1; }
          grep -F 'kubectl delete node w2' $HOME/ssh.log
          no grep -i longhorn $HOME/ssh.log
          [ "$(git log -1 --format=%s)" = "nodes: remove w2" ]
        '';
      }
    ];
  };
}
