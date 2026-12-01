# NixOS VM test of a master and a worker on a real network, the firewall
# limiting the cluster's ports to the LAN (lan.restrictClusterPorts). Checks
# that:
# - the worker joins the master by its address
# - pods on different nodes reach each other (flannel's VXLAN through the
#   firewall), and a Service whose pod runs on the other node answers
# - a pod on the worker resolves cluster names (CoreDNS runs on the master)
# - the master reaches the worker's kubelet (logs, exec)
# - the firewall reloads with k3s running, again and again, after an older
#   nixlab's NodePort rule, and when the filter table is rewritten the way
#   k3s' network policy controller does (save, a moment later restore all
#   of it) at different moments of a reload
# - nightly upgrades go one node at a time for real (modules/nixos/base/
#   auto-upgrade/gate.nix), with stand-ins for the build and the reboot: the
#   worker waits for the master, then builds the master's commit; before its
#   reboot it drains itself (cordoned, its pods evicted), and is uncordoned
#   once back; a master whose upgrade fails holds the worker
{
  pkgs,
  lib,
  mkTestLab,
  testLib,
  overrides,
}:

let
  images = (import ./images.nix { inherit pkgs; }).vm-multinode;
  lab = mkTestLab {
    secretsFile = ./secrets.yaml;
    inherit overrides;
  };
  k = "k3s kubectl";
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
    imports = lab.modulesFor name;
    _module.args = lab.specialArgsFor name;
    virtualisation = {
      memorySize = 2048;
      cores = 2;
      diskSize = 4096;
      emptyDiskImages = [ 6144 ];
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
    modules.autoUpgrade.testOverrides = stubs;
    systemd.tmpfiles.rules = [ "L+ /run/test-built - - - - /run/booted-system" ];
  };
  # A pod pinned to a node (preloaded images keep only their tag).
  pod =
    name: node: image: args:
    ''${k} run ${name} --image=${image} --restart=Never --overrides='{"spec":{"nodeName":"${node}"}}' ${args}'';
  ipOf = name: "$(${k} get pod ${name} -o jsonpath='{.status.podIP}')";
  # The firewall is up and whole: its chains in place, not left dropping
  # everything (a reload's guard), one NodePort jump per protocol.
  jumps = proto: "$(iptables -w -t mangle -S FORWARD | grep -c -- '${proto}.*-j nixlab-nodeports$')";
  firewallWhole = lib.concatStringsSep " && " [
    "iptables -w -S nixos-fw-accept >/dev/null"
    "iptables -w -C INPUT -j nixos-fw"
    "! iptables -w -C INPUT -j nixos-drop 2>/dev/null"
    "[ ${jumps "-p tcp "} = 1 ]"
    "[ ${jumps "-p udp "} = 1 ]"
    "[ ${jumps ""} = 2 ]"
  ];
  reloads = "for i in 1 2 3 4 5; do systemctl reload firewall && ${firewallWhole} || exit 1; done";
  # A reload, and what kube-router's full sync does to the filter table
  # (iptables-save, then iptables-restore of all of it) landing in it: the
  # copy taken just before the reload (what failed on hardware: the restore
  # brings back the old chains and their jump) or during it, restored at
  # different moments. A reload takes a few seconds here.
  collision = save: restore: ''
    systemctl reload firewall & r=$!
    sleep ${save}; iptables-save -t filter > /run/filter-copy
    sleep ${restore}; iptables-restore -w -T filter < /run/filter-copy
    wait $r && ${firewallWhole} || { echo "a rewrite after ${save}s, restored ${restore}s later, broke the firewall"; exit 1; }
  '';
  collisions = lib.concatStrings (
    [
      # The copy from just before the reload.
      ''
        iptables-save -t filter > /run/filter-copy
        systemctl reload firewall & r=$!
        sleep 1; iptables-restore -w -T filter < /run/filter-copy
        wait $r && ${firewallWhole} || { echo "a copy from before the reload, restored during it, broke the firewall"; exit 1; }
      ''
    ]
    ++ map (t: collision t "0.2") [
      "0.1"
      "0.8"
      "1.6"
      "2.4"
      "3.2"
      "4.5"
    ]
  );
in
testLib.mkVmTest {
  name = "nixlab-multinode";
  nodeName = "tmaster";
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
          succeed = "iptables -S nixos-fw | grep -c -- '-s 192.168.1.0/24 -p udp -m multiport --dports 8472' >/dev/null";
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
          succeed = pod "client" "tworker" (import ./image-ref.nix "vm-multinode" "alpine") "-- sleep 3600";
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
          waitUntil = "${k} exec client -- wget -qO- -T 3 http://web.default.svc.cluster.local/ | grep -c 'Hostname: web' >/dev/null";
          timeout = 120;
        }
        {
          desc = "the master reaches the worker's kubelet (logs, exec)";
          succeed = "${k} logs client >/dev/null && [ \"$(${k} exec client -- hostname)\" = client ]";
        }
      ];
    }
    {
      name = "the firewall reloads with k3s running";
      steps = [
        {
          on = "tworker";
          desc = "an older nixlab's NodePort rule (without --ctdir) is replaced on reload";
          succeed = "iptables -w -t mangle -I FORWARD -p tcp -m conntrack --ctstate DNAT --ctorigdstport 30000:32767 -j nixlab-nodeports && systemctl reload firewall && ${firewallWhole}";
        }
        {
          on = "tworker";
          desc = "five reloads in a row, each leaving the firewall whole";
          succeed = reloads;
        }
        {
          on = "tworker";
          desc = "k3s' network policy controller's whole-table rewrites (save, restore a moment later) land during reloads: each still leaves the firewall whole";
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
    "iptables -S nixos-fw"
    {
      on = "tworker";
      cmd = "journalctl -u firewall --no-pager | tail -30; iptables -S INPUT; iptables -t mangle -S FORWARD";
    }
    "${k} get nodes -o custom-columns=N:.metadata.name,PUBLIC:.metadata.annotations.flannel\\.alpha\\.coreos\\.com/public-ip,BACKEND:.metadata.annotations.flannel\\.alpha\\.coreos\\.com/backend-data"
    {
      on = "tworker";
      cmd = "ip -4 -o addr; ip route; ip -d link show flannel.1 | grep -o 'vxlan.*'";
    }
  ];
}
