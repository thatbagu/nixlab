# NixOS VM test of a master and a worker on a real network, the firewall
# limiting the cluster's ports to the LAN (lan.restrictClusterPorts). Checks
# that:
# - the worker joins the master by its address
# - pods on different nodes reach each other (flannel's VXLAN through the
#   firewall), and a Service whose pod runs on the other node answers
# - a pod on the worker resolves cluster names (CoreDNS runs on the master)
# - the master reaches the worker's kubelet (logs, exec)
# - the firewall is nftables, in tables of its own: it reloads with k3s
#   running, again and again, and stays whole when the filter table is
#   rewritten the way k3s' network policy controller does (save, a moment
#   later restore all of it) during a reload
# - nightly upgrades go one node at a time for real (modules/nixos/base/
#   auto-upgrade/gate.nix), with stand-ins for the build and the reboot: the
#   worker waits for the master, then builds the master's commit; before its
#   reboot it drains itself (cordoned, its pods evicted), and is uncordoned
#   once back; a master whose upgrade fails holds the worker
{
  pkgs,
  images,
  k,
  lib,
  mkVmLab,
  mkVmTest,
  vmNode,
  multinodeOverrides,
}:

let
  # net (nixlab.net, at its real call sites): tests/ aren't scanned by
  # no-cross-imports, so this is the direct import.
  net = import ../../lib/network/net.nix { inherit lib; };
  lab = mkVmLab {
    overrides = multinodeOverrides;
  };
  # Stand-ins for the upgrade's build and reboot (gate.nix's commands):
  # main is at commit 0123abc; the build installs a new kernel when
  # /run/test-new-kernel exists, and fails when /run/test-fail does;
  # "rebooting" records whether the node was cordoned at that moment, and
  # leaves it as if it had booted the new system.
  stubs = {
    nix = pkgs.writeShellScriptBin "nix" ''echo '{"revision": "0123abc"}' '';
    nixos-rebuild = pkgs.writeShellScriptBin "nixos-rebuild" ''
      echo "$*" >> /run/test-rebuild.log
      [ ! -e /run/test-fail ] || exit 1
      rm -rf /run/test-built
      if [ "$1" = boot ] && [ -e /run/test-new-kernel ]; then
        mkdir /run/test-built
        for f in initrd kernel kernel-modules; do ln -s /new-$f /run/test-built/$f; done
      else
        ln -s /run/booted-system /run/test-built
      fi
    '';
    shutdown = pkgs.writeShellScriptBin "shutdown" ''
      c=$(${pkgs.kubectl}/bin/kubectl --kubeconfig /var/lib/rancher/k3s/agent/kubelet.kubeconfig \
        get node "$(cat /proc/sys/kernel/hostname)" -o jsonpath='{.spec.unschedulable}')
      echo "unschedulable=$c args=$*" >> /run/test-shutdown.log
      rm -rf /run/test-built; ln -s /run/booted-system /run/test-built
    '';
    built = "/run/test-built";
    rebootWindow = {
      lower = "00:00";
      upper = "23:59";
    };
    pollSeconds = 2;
    waitSeconds = 900;
    drainSeconds = 300;
  };
  # A node's upgrade record (nixlab.dev/upgrade), as the master sees it.
  upgradeOf =
    node:
    "${k} get node ${node} -o jsonpath='{.metadata.annotations}' | grep -o '\"nixlab.dev/upgrade\":\"[^\"]*'";
  machine = name: {
    imports = [
      (vmNode lab name {
        cores = 2;
        diskSize = 4096;
        persist = 6144;
        images = builtins.attrValues images.vm-multinode;
      })
    ];
    _module.args = lab.specialArgsFor name;
    modules.autoUpgrade.testOverrides = stubs;
    systemd.tmpfiles.rules = [ "L+ /run/test-built - - - - /run/booted-system" ];
  };
  # A pod pinned to a node (preloaded images keep only their tag).
  pod =
    name: node: image: args:
    ''${k} run ${name} --image=${image} --restart=Never --overrides='{"spec":{"nodeName":"${node}"}}' ${args}'';
  ipOf = name: "$(${k} get pod ${name} -o jsonpath='{.status.podIP}')";
  # The firewall is nftables, whole: its table (inet nixos-fw) with the
  # cluster's ports for the LAN only, nixlab's NodePort guard, and nothing
  # of it in iptables (where k3s' network policy controller rewrites the
  # whole filter table).
  firewallWhole = lib.concatStringsSep " && " [
    "nft list chain inet nixos-fw input-allow | grep 'ip saddr 192.168.1.0/24 udp dport {' | grep -c '8472.*30000-32767' >/dev/null"
    "nft list chain ip nixlab-nodeports forward | grep -c 'drop' >/dev/null"
    "! iptables -w -S | grep -q 'nixos-fw\\|nixlab-'"
  ];
  # What kube-router's full sync does to the filter table (iptables-save,
  # then iptables-restore of all of it), during firewall reloads and right
  # after: the firewall's tables aren't in it, so they stay whole.
  collisions =
    lib.concatMapStrings
      (t: ''
        systemctl reload nftables & r=$!
        sleep ${t}; iptables-save -t filter > /run/filter-copy
        sleep 0.2; iptables-restore -w -T filter < /run/filter-copy
        wait $r && ${firewallWhole} || { echo "a filter rewrite ${t}s into a reload broke the firewall"; exit 1; }
      '')
      [
        "0"
        "0.1"
        "0.5"
        "1"
      ];
in
mkVmTest {
  name = "nixlab-multinode";
  node = machine "tmaster";
  extraNodes.tworker = machine "tworker";

  subtests = [
    {
      name = "the worker joins the master by its address";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          on = "tworker";
          waitForUnit = "k3s.service";
        }
        {
          desc = "both nodes are Ready";
          waitUntil = "[ \"$(${k} get nodes --no-headers | grep -cw Ready)\" = 2 ]";
          timeout = 900;
        }
        {
          on = "tworker";
          desc = "the worker's k3s points at the master's address";
          succeed = "systemctl cat k3s | grep -c 'https://192.168.1.1:6443' >/dev/null";
        }
        {
          desc = "the cluster's ports answer only the LAN (lan.restrictClusterPorts)";
          succeed = "nft list chain inet nixos-fw input-allow | grep -c 'ip saddr 192.168.1.0/24 udp dport' >/dev/null";
        }
      ];
    }
    {
      name = "pods on different nodes reach each other";
      steps = [
        # Pods need the namespace's service account, created just after start.
        {
          waitUntil = "${k} -n default get serviceaccount default";
          timeout = 300;
        }
        { succeed = pod "web" "tmaster" "docker.io/traefik/whoami:v1.11.0" "--port=80"; }
        { succeed = "${k} expose pod web --port=80"; }
        {
          succeed = pod "client" "tworker" images.vm-multinode.alpine.ref "-- sleep 3600";
        }
        {
          waitUntil = "${k} wait --for=condition=Ready pod/web pod/client --timeout=10s";
          timeout = 600;
        }
        {
          desc = "pod to pod across nodes (VXLAN through the firewall)";
          waitUntil = "${k} exec client -- wget -qO- -T 3 http://${ipOf "web"}/ | grep -c 'Hostname: web' >/dev/null";
          timeout = 120;
        }
        {
          desc = "a Service whose pod runs on the other node, by its cluster name (CoreDNS on the master)";
          waitUntil = "${k} exec client -- wget -qO- -T 3 ${
            net.serviceUrl {
              name = "web";
              namespace = "default";
            }
          }/ | grep -c 'Hostname: web' >/dev/null";
          timeout = 120;
        }
        {
          desc = "the master reaches the worker's kubelet (logs, exec)";
          succeed = "${k} logs client >/dev/null && [ \"$(${k} exec client -- hostname)\" = client ]";
        }
      ];
    }
    {
      name = "the firewall is nftables, untouched by k3s' iptables rewrites";
      steps = [
        {
          on = "tworker";
          desc = "the firewall's tables are whole, and none of it is in iptables";
          succeed = firewallWhole;
        }
        {
          on = "tworker";
          desc = "five reloads in a row with k3s running";
          succeed = "for i in 1 2 3 4 5; do systemctl reload nftables && ${firewallWhole} || exit 1; done";
        }
        {
          on = "tworker";
          desc = "k3s' network policy controller's whole-table rewrites land during reloads: the firewall stays whole";
          succeed = collisions;
        }
      ];
    }
    {
      name = "nightly upgrades go one node at a time";
      steps = [
        {
          desc = "the clock doesn't start an upgrade during the test";
          succeed = "systemctl stop nixos-upgrade.timer";
        }
        {
          on = "tworker";
          succeed = "systemctl stop nixos-upgrade.timer && touch /run/test-new-kernel";
        }
        {
          on = "tworker";
          desc = "the worker's upgrade starts first";
          succeed = "systemctl start --no-block nixos-upgrade.service";
        }
        {
          desc = "it waits for the master (its record says so)";
          waitUntil = "${upgradeOf "tworker"} | grep -c '\"waiting ' >/dev/null";
          timeout = 120;
        }
        {
          on = "tworker";
          desc = "still waiting a while later, nothing built";
          succeed = "sleep 10; [ \"$(systemctl is-active nixos-upgrade.service)\" = activating ] && [ ! -e /run/test-rebuild.log ]";
        }
        {
          desc = "the master upgrades (no new kernel: no reboot) to main's commit";
          succeed = "systemctl start nixos-upgrade.service && grep -c 'rev=0123abc#tmaster' /run/test-rebuild.log >/dev/null && ${upgradeOf "tmaster"} | grep -c '\"done 0123abc ' >/dev/null";
        }
        {
          on = "tworker";
          desc = "then the worker builds the master's commit, and gets to its reboot";
          waitUntil = "[ -e /run/test-shutdown.log ]";
          timeout = 600;
        }
        {
          on = "tworker";
          desc = "it built the master's commit";
          succeed = "grep -c 'boot --refresh --print-build-logs --flake .*rev=0123abc#tworker' /run/test-rebuild.log >/dev/null";
        }
        {
          on = "tworker";
          desc = "it was cordoned when it rebooted";
          succeed = "grep -cx 'unschedulable=true args=-r +1' /run/test-shutdown.log >/dev/null";
        }
        {
          desc = "its pod was evicted before the reboot, and it's recorded as rebooting";
          succeed = "! ${k} get pod client 2>/dev/null && ${upgradeOf "tworker"} | grep -c '\"rebooting 0123abc ' >/dev/null";
        }
        {
          on = "tworker";
          desc = "back from the (pretend) reboot: the boot-time unit runs";
          succeed = "systemctl restart nixlab-upgrade-rejoin.service";
        }
        {
          desc = "the worker is uncordoned, and its upgrade done";
          waitUntil = "u=$(${k} get node tworker -o jsonpath='{.spec.unschedulable}') && { [ -z \"$u\" ] || [ \"$u\" = false ]; } && ${upgradeOf "tworker"} | grep -c '\"done 0123abc ' >/dev/null";
          timeout = 120;
        }
        {
          desc = "a master whose upgrade fails is recorded as failed";
          succeed = "touch /run/test-fail && if systemctl start nixos-upgrade.service; then exit 1; fi && ${upgradeOf "tmaster"} | grep -c '\"failed 0123abc ' >/dev/null";
        }
        {
          on = "tworker";
          desc = "and holds the worker: it doesn't build, and says why";
          succeed = "n=$(wc -l < /run/test-rebuild.log); systemctl start nixos-upgrade.service && [ \"$(cat /run/nixlab-upgrade/outcome)\" = held ] && [ \"$(wc -l < /run/test-rebuild.log)\" = \"$n\" ] && journalctl -u nixos-upgrade | grep -c 'ROLLOUT HELD: tmaster' >/dev/null";
        }
        {
          desc = "the worker's record says held";
          succeed = "${upgradeOf "tworker"} | grep -c '\"held ' >/dev/null";
        }
      ];
    }
  ];

  onFailure = [
    "${k} get nodes -o wide; ${k} get pods -A -o wide"
    {
      on = "tworker";
      cmd = "journalctl -u k3s --no-pager | tail -30";
    }
    "nft list ruleset"
    {
      on = "tworker";
      cmd = "journalctl -u nftables --no-pager | tail -30; nft list ruleset; iptables -S";
    }
    "${k} get nodes -o custom-columns=N:.metadata.name,PUBLIC:.metadata.annotations.flannel\\.alpha\\.coreos\\.com/public-ip,BACKEND:.metadata.annotations.flannel\\.alpha\\.coreos\\.com/backend-data"
    {
      on = "tworker";
      cmd = "ip -4 -o addr; ip route; ip -d link show flannel.1 | grep -o 'vxlan.*'";
    }
  ];
}
