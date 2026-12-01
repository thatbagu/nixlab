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
{
  pkgs,
  lib,
  mkTestLab,
  testLib,
  multinodeOverrides,
}:

let
  images = import ./images.nix { inherit pkgs; };
  lab = mkTestLab {
    secretsFile = ./secrets.yaml;
    overrides = multinodeOverrides;
  };
  k = "k3s kubectl";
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
    services.k3s.images = [
      pkgs.k3s.passthru.airgap-images
    ]
    ++ builtins.attrValues images.vm-multinode;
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
