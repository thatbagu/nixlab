{
  pkgs,
  lib,
  nixlab,
  config,
  options,
  username,
  hostname,
  userVars,
  derived,
  nodeVars,
  ...
}:

with lib;
let
  cfg = config.modules.k3s;
  vars = userVars;
  # Opt-in (vars.nix lan.restrictClusterPorts): the template's lan.subnet is
  # only an example, and a wrong one would cut the nodes apart.
  lanOnly = vars.lan.restrictClusterPorts;
  # The pod network and load balancer (k8s/backends/network/).
  network = (import ../../k8s/backends/network { inherit lib; }).selected derived;

  # The control plane: every master runs k3s' server and etcd. The first one
  # (the one with clusterInit = true, else the first by hostname) starts the
  # cluster; every other node, master or worker, joins through it: by its
  # address when set (no mDNS or router DNS needed), else its hostname. After
  # joining, k3s knows every server, so the primary master being down later
  # doesn't stop the others. Turning workers into masters: clusterInit on the
  # existing master, or a worker sorted before it would found a new cluster.
  masters = nixlab.nodes.masters vars;
  primaryMaster = nixlab.nodes.primaryMaster vars;
  isPrimaryMaster = hostname == primaryMaster.hostname;
  joinAddress = primaryMaster.address or primaryMaster.hostname;
  multiMaster = length masters > 1;
  # The ports the cluster's own nodes (and kubectl) use.
  clusterTcp =
    optionals (cfg.master && multiMaster) [
      2379 # etcd clients (the other servers)
      2380 # etcd peers
    ]
    ++ [
      6443 # Kubernetes API (agents -> server, kubectl)
      10250 # kubelet (API server, metrics-server)
    ]
    ++ network.firewall.tcp; # the network stack's (k8s/backends/network/)
  clusterUdp = network.firewall.udp;
  # This node's fixed address, if it has one. k3s then uses it for the API,
  # etcd and pod networking, instead of guessing from the default route (on a
  # machine with several network interfaces, that guess can be one the other
  # nodes can't reach).
  nodeAddress = nodeVars.address or null;

  kubeletShutdown = pkgs.writeText "kubelet-graceful-shutdown.conf" (
    builtins.toJSON {
      apiVersion = "kubelet.config.k8s.io/v1beta1";
      kind = "KubeletConfiguration";
      shutdownGracePeriod = "60s";
      shutdownGracePeriodCriticalPods = "20s";
    }
  );
  # The containerd runtime NixOS images run with (lib/oci.nix: a writable
  # cgroup of the container's own, for systemd), on every node: a runtime
  # nothing uses until a pod asks for it (its RuntimeClass), so it's there
  # before an app is first allowed one, without a k3s restart then.
  containerdRuntime = pkgs.writeText "nixlab-systemd.toml" nixlab.oci.containerdRuntime;
in
{
  options.modules.k3s = {
    enable = mkEnableOption "k3s";
    master = mkOption {
      type = types.bool;
      default = false;
    };
    disable = mkOption {
      type = types.listOf types.str;
      # MetalLB and Longhorn replace k3s' own load balancer and storage when
      # they're on (vars.nix); k3s' own Traefik is never used (nixlab deploys its own, or none).
      default =
        let
          inherit (derived) layers;
        in
        network.k3sDisable layers ++ [ "traefik" ] ++ optional layers.longhorn "local-storage";
      description = "Bundled k3s components to turn off on the server.";
    };
  };

  config = mkIf cfg.enable {
    # sshd is on for every node (base/configuration.nix, keys only).
    assertions = [
      {
        assertion = config.services.openssh.enable;
        message = "nixlab: ${hostname} runs k3s, so it needs sshd (services.openssh.enable): the tools reach the nodes over SSH (nix run .#upgrade, reinstall, rekey, status). Don't turn it off in overrides.nixos.";
      }
    ];
    environment.systemPackages =
      with pkgs;
      [
        k3s
        cifs-utils
        nfs-utils
      ]
      # etcdctl, for nixlab remove-node's check that a master left etcd.
      ++ optional (cfg.master && multiMaster) etcd;
    # The VPN pod needs the WireGuard kernel module; NixOS has no /lib/modules
    # for the container to load it from, so the node loads it.
    boot.kernelModules = optional derived.layers.vpn "wireguard";

    # Joining by name needs the LAN's DNS, which can be Pi-hole, inside the
    # cluster: a node whose k3s is down can't resolve it (seen on hardware).
    warnings =
      optional (multiMaster && cfg.master && !(nodeVars ? address))
        "nodes.${hostname}: with several masters, give each its fixed address (nodes.<name>.address); nodes join through them, and by name that needs the LAN's DNS, which can be Pi-hole, inside the cluster.";

    # A master about to found a cluster (no etcd data yet) while another
    # master already answers would split it in two: refuse, and say why.
    # Each one by every name it may have: the LAN's DNS can be Pi-hole, in
    # the very cluster this node isn't part of yet (mDNS's .local isn't).
    systemd.services.k3s = {
      # containerd reads its config when k3s starts: a new runtime takes a
      # restart (once; the pods keep running: KillMode=process).
      restartTriggers = [ containerdRuntime ];
      # Skipped (ExecCondition), not failed: a failed start would loop
      # through k3s' restarts and hang the deploy instead of ending it.
      serviceConfig.ExecCondition = mkIf (cfg.master && isPrimaryMaster && multiMaster) (
        pkgs.writeShellScript "k3s-founder-guard" ''
          if [ ! -d /var/lib/rancher/k3s/server/db/etcd ]; then
            for _ in 1 2 3; do
              for a in ${
                concatMapStringsSep " " (
                  n:
                  concatMapStringsSep " " escapeShellArg (
                    optional (n ? address) n.address
                    ++ [
                      n.hostname
                      "${n.hostname}.local"
                    ]
                  )
                ) (filter (n: n.hostname != hostname) masters)
              }; do
                if ${pkgs.curl}/bin/curl -sk -m 3 -o /dev/null "https://$a:6443/ping"; then
                  echo "Another master ($a) already runs a cluster: this node would start a second, empty one." >&2
                  echo "Set clusterInit = true on the master that has the cluster (vars.nix nodes.<name>), then deploy again." >&2
                  exit 1
                fi
              done
              sleep 2
            done
          fi
        ''
      );
      # k3s starting without its state (a reinstall, a role switched in place,
      # another cluster): the old cluster's pod network leftovers would give
      # the first pods addresses from its subnet, which nothing routes.
      preStart = ''
        # (agent/containerd: k3s makes it; agent/ itself exists anyway, from
        # the kubelet drop-in's tmpfiles rule below.)
        if [ ! -d /var/lib/rancher/k3s/agent/containerd ]; then
          rm -rf /run/flannel /var/lib/cni
        fi
      ''
      + optionalString (nodeAddress != null) ''
        # Pod traffic between nodes on the interface with the node's address,
        # not the default route's (a second network: Wi-Fi, a VPN, a VM's NAT).
        iface=$(${pkgs.iproute2}/bin/ip -o -4 addr show | ${pkgs.gawk}/bin/awk -v a=${escapeShellArg nodeAddress} '{ split($4, p, "/"); if (p[1] == a) { print $2; exit } }')
        mkdir -p /etc/rancher/k3s/config.yaml.d
        if [ -n "$iface" ]; then
          echo "flannel-iface: $iface" > /etc/rancher/k3s/config.yaml.d/50-nixlab-flannel.yaml
        else
          rm -f /etc/rancher/k3s/config.yaml.d/50-nixlab-flannel.yaml
        fi
      '';
    };

    # k3s.stableNodePasswords: a worker presents the k3s token as its node
    # password, so the server still accepts it after a reinstall.
    systemd.services.k3s-node-password = mkIf (!cfg.master && derived.k3s.stableNodePasswords) {
      description = "Pre-seed the k3s node password from k3s_token";
      before = [ "k3s.service" ];
      wantedBy = [ "k3s.service" ];
      serviceConfig.Type = "oneshot";
      script = ''
        mkdir -p /etc/rancher/node
        cp ${config.sops.secrets.k3s_token.path} /etc/rancher/node/password
        chmod 0600 /etc/rancher/node/password
      '';
    };
    systemd.tmpfiles.rules = [
      "L+ /usr/local/bin - - - - /run/current-system/sw/bin/"
      # Graceful node shutdown: the kubelet stops pods (critical ones last)
      # before the node goes down, e.g. on a UPS power-off or a nightly
      # reboot (logind lets it delay the shutdown that long, below). Only a
      # kubelet config setting: a file in k3s' kubelet drop-in directory.
      "d /var/lib/rancher/k3s/agent/etc/kubelet.conf.d 0755 root root -"
      "L+ /var/lib/rancher/k3s/agent/etc/kubelet.conf.d/50-nixlab-graceful-shutdown.conf - - - - ${kubeletShutdown}"
      # k3s' containerd imports these (config-v3.toml.d/*.toml).
      "d /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d 0755 root root -"
      "L+ /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d/50-nixlab-systemd.toml - - - - ${containerdRuntime}"
    ];
    # Firewall: only what the cluster needs from the LAN. etcd (2379/2380)
    # opens only between several masters. With lan.restrictClusterPorts, the
    # cluster's own ports answer only lan.subnet: flannel's VXLAN is
    # unauthenticated (anyone reaching it could inject packets into the pod
    # network), and nothing else needs the others. NodePorts are DNATed to
    # pods in PREROUTING, so they go through FORWARD, not the input rules:
    # a FORWARD rule (below) keeps those to lan.subnet and the pod network.
    # (Cilium handles them in eBPF, before iptables: there nixlab's own
    # LoadBalancer Services have no NodePorts instead, nixidy.nix.)
    networking.firewall = {
      allowedTCPPorts = [
        22
      ] # ssh (keys only)
      ++ optionals (!lanOnly) clusterTcp;
      allowedUDPPorts = optionals (!lanOnly) clusterUdp;
      allowedTCPPortRanges = optionals (!lanOnly) [
        {
          from = 30000;
          to = 32767;
        }
      ]; # NodePorts / health checks
      allowedUDPPortRanges = optionals (!lanOnly) [
        {
          from = 30000;
          to = 32767;
        }
      ];
      # The NodePort rules are removed first on every firewall start (they
      # aren't in the NixOS firewall's chains), so turning the setting off
      # takes them away. Every jump to the chain goes, whatever its exact
      # spec (an older nixlab's included), and every line can run again on
      # what a failed run left behind.
      extraCommands = ''
        iptables -w -t mangle -S FORWARD \
          | sed -n 's/^-A \(.* -j nixlab-nodeports\)$/-D \1/p' \
          | while read -r rule; do iptables -w -t mangle $rule || true; done
        iptables -w -t mangle -F nixlab-nodeports 2>/dev/null || true
        iptables -w -t mangle -X nixlab-nodeports 2>/dev/null || true
      ''
      + optionalString lanOnly ''
        iptables -w -A nixos-fw -s ${vars.lan.subnet} -p tcp -m multiport --dports ${
          concatMapStringsSep "," toString clusterTcp
        },30000:32767 -j nixos-fw-accept
        iptables -w -A nixos-fw -s ${vars.lan.subnet} -p udp -m multiport --dports ${
          concatMapStringsSep "," toString clusterUdp
        },30000:32767 -j nixos-fw-accept
        # NodePorts: from lan.subnet (nodes masquerade pods' traffic to other
        # nodes as their own) and the pod network (k3s' servicelb forwards
        # to them from its pods); from anywhere else, dropped. In the mangle
        # table, which comes before every filter rule (kube-router's network
        # policy chains accept pod traffic in filter's FORWARD first).
        iptables -w -t mangle -N nixlab-nodeports 2>/dev/null || iptables -w -t mangle -F nixlab-nodeports
        iptables -w -t mangle -A nixlab-nodeports -s ${vars.lan.subnet} -j RETURN
        iptables -w -t mangle -A nixlab-nodeports -s ${derived.gateway.podCidr} -j RETURN
        iptables -w -t mangle -A nixlab-nodeports -j DROP
        ${concatMapStrings
          (p: ''
            iptables -w -t mangle -I FORWARD -p ${p} -m conntrack --ctstate DNAT --ctdir ORIGINAL --ctorigdstport 30000:32767 -j nixlab-nodeports
          '')
          [
            "tcp"
            "udp"
          ]
        }
      '';
      inherit (network.firewall) trustedInterfaces;
      # Strict reverse-path filtering drops asymmetric overlay/LB traffic.
      checkReversePath = network.firewall.checkReversePath or "loose";
    };

    # k3s' network policy controller (kube-router) rewrites the whole filter
    # table: it saves it, works out its own chains, then restores all of it
    # (iptables-restore without --noflush). Whatever the NixOS firewall
    # changed in between is undone: a reload that runs then fails ("Chain
    # 'nixos-fw-accept' does not exist", "Chain already exists") and leaves
    # the firewall stopped, or "succeeds" with rules missing, or on top of
    # the restored copy (two jumps to nixos-fw: every later reload fails, its
    # script deletes only one). No lock covers that window (the xtables lock
    # is per command, and iptables-nft ignores it). So the firewall's chains
    # are also built in a network namespace of their own, where nothing
    # else writes, as a reference; each run starts from what the script can
    # handle (a restored copy's extra jumps gone), and runs again when it
    # fails or its chains differ from the reference, right away or a moment
    # later (k3s running), up to 3 times. A config that is broken fails all
    # three, as visibly as before; each failed attempt says why.
    systemd.services.firewall.serviceConfig =
      let
        fw = config.networking.firewall;
        # The NixOS firewall's own scripts, from its definition (they aren't
        # exposed otherwise).
        upstream =
          (findFirst (d: hasSuffix "/firewall-iptables.nix" d.file)
            (throw "modules/nixos/cluster/k3s.nix: NixOS' firewall service definition not found")
            options.systemd.services.definitionsWithLocations
          ).value.firewall.serviceConfig;
        script = cmd: head (splitString " " (removePrefix "@" cmd));
        # (The IPv4 chains only: k3s' controller restores the IPv6 table only
        # on a dual-stack cluster, which nixlab doesn't set up.)
        retry = pkgs.writeShellScript "nixlab-firewall-retry" ''
          # $1: the NixOS firewall script to run (start or reload); $2: its
          # start script. (iptables: on the service's PATH.)
          run=$1
          start=$2
          # Without k3s (booting, or another network stack's node): no other
          # writer, NixOS' script as it is.
          case $(systemctl is-active k3s.service) in
            active | activating | reloading) ;;
            *) exec "$run" ;;
          esac
          PATH=$PATH:${
            makeBinPath [
              pkgs.util-linux
              pkgs.diffutils
            ]
          }
          chains() {
            iptables -w -S INPUT | grep -x -- "-A INPUT -j nixos-\(fw\|drop\)"
            for c in nixos-fw nixos-fw-accept nixos-fw-log-refuse nixos-fw-refuse; do
              iptables -w -S "$c" 2>&1
            done
          }
          export -f chains
          # Built once, after the first run (no reload waits for it).
          reference() {
            [ -n "''${ref+set}" ] && return 0
            ref=$(unshare --net ${pkgs.runtimeShell} -c '"$0" >/dev/null 2>&1 && chains' "$start") \
              || { ref=""; echo "nixlab: the firewall's start script fails on its own too" >&2; }
            return 0
          }
          # A restored copy's jumps the script can't undo: to nixos-drop (a
          # reload's guard, dropping everything), and a second to nixos-fw.
          normalize() {
            while iptables -w -D INPUT -j nixos-drop 2>/dev/null; do :; done
            while [ "$(iptables -w -S INPUT | grep -cx -- "-A INPUT -j nixos-fw")" -gt 1 ]; do
              iptables -w -D INPUT -j nixos-fw || break
            done
          }
          # Prints how the chains differ from the reference, if they do.
          whole() {
            [ -n "$ref" ] || { echo "no reference"; return 1; }
            diff <(echo "$ref") <(chains) | grep "^[<>]" | head -n 5 | tr "\n" " " | grep . && return 1
            return 0
          }
          for attempt in 1 2 3; do
            normalize
            if ! "$run"; then
              why="$run failed (its error is above)"
            elif reference && ! why=$(whole); then
              why="not as built: $why"
            else
              # A restore from a copy taken during the run lands a moment
              # later: look again once it would have.
              sleep 2
              if why=$(whole); then exit 0; fi
              why="changed right after: $why"
            fi
            echo "nixlab: firewall attempt $attempt: $why (another iptables writer, k3s' network policy controller, can undo it mid-run)" >&2
            sleep 1
          done
          echo "nixlab: the firewall failed 3 times" >&2
          exit 1
        '';
        start = script upstream.ExecStart;
      in
      mkIf (fw.enable && fw.backend == "iptables") {
        ExecStart = mkForce "@${retry} firewall-start ${start} ${start}";
        ExecReload = mkForce "@${retry} firewall-reload ${script upstream.ExecReload} ${start}";
      };

    services = {
      openiscsi = {
        enable = true;
        name = "iqn.2016-04.com.open-iscsi:${hostname}";
      };
      logind.settings.Login.InhibitDelayMaxSec = 90;
      k3s = {
        enable = true;
        role = if cfg.master then "server" else "agent";
        tokenFile = config.sops.secrets.k3s_token.path;
        extraFlags = toString (
          # One machine (profile = "single"): SQLite, much lighter than etcd.
          (
            if cfg.master then
              optional (isPrimaryMaster && !derived.single) "--cluster-init"
              ++ [
                # Admin kubeconfig: root + wheel only (0644 would make it
                # cluster-admin for any local user or process).
                "--write-kubeconfig-mode=0640"
                "--write-kubeconfig-group=wheel"
              ]
              ++ map (c: "--disable=${c}") cfg.disable
              # The network stack's (k8s/backends/network/): Cilium turns off
              # flannel, kube-proxy and k3s' network policy controller.
              ++ network.k3sFlags
            else
              [ ]
          )
          # node-role=master|worker: apps can prefer workers (nixlab.webApp
          # does), keeping the master free for the control plane.
          ++ [ "--node-label=node-role=${if cfg.master then "master" else "worker"}" ]
          ++ optionals (cfg.master && derived.k3s.leaderElection != null) (
            concatMap
              (c: [
                "--${c}-arg=leader-elect-lease-duration=${derived.k3s.leaderElection.leaseDuration}"
                "--${c}-arg=leader-elect-renew-deadline=${derived.k3s.leaderElection.renewDeadline}"
              ])
              [
                "kube-controller-manager"
                "kube-scheduler"
                "kube-cloud-controller-manager"
              ]
          )
          ++ optionals cfg.master (
            map
              (
                t:
                "--kube-apiserver-arg=default-${t}-toleration-seconds=${toString derived.k3s.deadNodeTolerationSeconds}"
              )
              [
                "not-ready"
                "unreachable"
              ]
          )
          ++ [ "--node-label=node.longhorn.io/create-default-disk=true" ]
          ++ optional (nodeAddress != null) "--node-ip=${nodeAddress}"
        );
      }
      // (optionalAttrs (!isPrimaryMaster) {
        serverAddr = "https://${joinAddress}:6443";
      });
    };
  };
}
