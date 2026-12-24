# The cluster's nodes and network: several masters, k3s, the firewall, custom
# addresses and Cilium.
{
  expect,
  hasApp,
  hostRefused,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  pkgs,
  testLib,
}:

{
  # modules/k8s/backends/network/default.nix derives `stacks` from
  # stacks/<stack>/ folders (builtins.readDir), the same pattern
  # core/dns/ derives its `providers` from; network.stack's enum
  # (modules/vars/options.nix) is those same stacks. Read independently
  # here (not the module's own derivation) so a folder added without a
  # stack wired up (or the reverse) fails this, not just silently
  # working.
  stacks =
    let
      networkDir = ../../modules/k8s/backends/network;
      network = import networkDir { inherit lib; };
      stackFolders = lib.attrNames (
        lib.filterAttrs (_: type: type == "directory") (builtins.readDir (networkDir + "/stacks"))
      );
    in
    expect "stacks" [
      (is (
        lib.attrNames network.stacks == lib.sort lib.lessThan stackFolders
      ) "network.stacks' keys are exactly backends/network/stacks/'s folders, lexically sorted")
      (is (lib.all (s: builtins.pathExists (networkDir + "/stacks/${s}/${s}.nix")) (
        lib.attrNames network.stacks
      )) "every stack has its own stacks/<stack>/<stack>.nix contract")
    ];

  # Several masters, and nodes found by address rather than mDNS.
  ha =
    let
      cfg = lab: node: lab.nixosConfigurations.${node}.config;
      flags = lab: node: (cfg lab node).services.k3s.extraFlags;
      k3s = lab: node: (cfg lab node).services.k3s;
      tcp = lab: node: (cfg lab node).networking.firewall.allowedTCPPorts;
    in
    expect "ha" [
      (is (
        lib.hasInfix "--cluster-init" (flags labs.ha "tmaster") && (k3s labs.ha "tmaster").serverAddr == ""
      ) "the first master starts the cluster")
      (is (
        !lib.hasInfix "--cluster-init" (flags labs.ha "tmaster2")
        && (k3s labs.ha "tmaster2").role == "server"
      ) "the other masters run a server, without --cluster-init")
      (is (
        (k3s labs.ha "tmaster3").serverAddr == "https://192.168.1.1:6443"
      ) "they join the first master by its address")
      (is (lib.hasInfix "--node-ip=192.168.1.2" (flags labs.ha "tmaster2")) "k3s uses the node's address (not a guess from the default route)")
      (is (!lib.hasInfix "--node-ip" (flags labs.default "tmaster")) "without an address, no --node-ip")
      (is (
        (k3s labs.ha "tworker").serverAddr == "https://192.168.1.1:6443"
      ) "workers join by address too")
      (is (lib.all (p: lib.elem p (tcp labs.ha "tmaster2")) [
        2379
        2380
      ]) "etcd's ports open between masters")
      (is (!lib.elem 2379 (tcp labs.default "tmaster")) "a single master keeps etcd closed")
      (is (
        let
          has =
            lab: node:
            lib.any (p: lib.hasPrefix "etcd-" (p.name or "")) (cfg lab node).environment.systemPackages;
        in
        has labs.ha "tmaster2" && !has labs.ha "tworker" && !has labs.default "tmaster"
      ) "with several masters, the masters have etcdctl (nixlab remove-node checks etcd's members)")
      (is (
        (cfg labs.ha "tworker").networking.hosts."192.168.1.2" == [ "tmaster2" ]
      ) "every node knows every node's address")
      (is (
        labs.ha.colmena.tmaster3.deployment.targetHost == "192.168.1.3"
      ) "Colmena deploys to the address")
      (is (
        labs.default.colmena.tmaster.deployment.targetHost == "tmaster.local"
      ) "without an address, to the mDNS name")
      (is (
        lib.hasInfix "--cluster-init" (flags labs.default "tmaster")
        && (k3s labs.default "tworker").serverAddr == "https://tmaster:6443"
      ) "a single master works as before")
      (is
        (
          let
            node = h: a: {
              hostname = h;
              master = true;
              disk = "/dev/vda";
              tags = [ "homelab" ];
              address = "192.168.1.${a}";
            };
            lab =
              clusterInit:
              mkTestLab {
                replace.nodes = {
                  amaster = node "amaster" "11";
                  bmaster = node "bmaster" "12";
                  zmaster = node "zmaster" "13" // {
                    inherit clusterInit;
                  };
                };
              };
            k3s = l: n: l.nixosConfigurations.${n}.config.services.k3s;
            init = l: n: lib.hasInfix "--cluster-init" (k3s l n).extraFlags;
            withFlag = lab true;
            without = lab false;
          in
          init withFlag "zmaster"
          && !(init withFlag "amaster")
          && !(init withFlag "bmaster")
          && (k3s withFlag "amaster").serverAddr == "https://192.168.1.13:6443"
          && (k3s withFlag "bmaster").serverAddr == "https://192.168.1.13:6443"
          && init without "amaster"
          && (k3s without "zmaster").serverAddr == "https://192.168.1.11:6443"
          && withFlag.nixosConfigurations.zmaster.config.systemd.services.k3s.serviceConfig ? ExecCondition
          && lib.hasInfix "founder-guard" (
            toString withFlag.nixosConfigurations.zmaster.config.systemd.services.k3s.serviceConfig.ExecCondition
          )
          && !(withFlag.nixosConfigurations.amaster.config.systemd.services.k3s.serviceConfig ? ExecCondition)
        )
        "masters: clusterInit picks the master that founds the cluster; it refuses to found a second one while another answers"
      )
      (is
        (
          let
            node = h: {
              hostname = h;
              master = true;
              disk = "/dev/vda";
              tags = [ ];
            };

            c =
              (mkTestLab {
                replace.nodes = {
                  a = node "a" // {
                    address = "192.168.1.11";
                  };
                  b = node "b";
                  c = node "c" // {
                    address = "192.168.1.13";
                  };
                };
              }).nixosConfigurations;
          in
          lib.any (lib.hasInfix "give each its fixed address") c.b.config.warnings
          && !(lib.any (lib.hasInfix "fixed address") c.a.config.warnings)
        )
        "masters: with several, one without an address is warned about (joining by name needs DNS that may live in the cluster)"
      )
      (is (
        let
          node = h: {
            hostname = h;
            master = true;
            disk = "/dev/vda";
            tags = [ ];
            clusterInit = true;
          };
        in
        hostRefused
          (mkTestLab {
            replace.nodes = {
              a = node "a";
              b = node "b";
              c = node "c";
            };
          }).nixosConfigurations.a.config
      ) "masters: clusterInit on more than one is refused")
    ];

  # With another VPN subnet and LAN, none of the default addresses remain in
  # the rendered manifests (checked on the real output).
  custom-network-addresses = pkgs.runCommand "custom-network-addresses" { } ''
    render=${labs.custom-network.nixidyEnv.environmentPackage}
    # -R: the render is a tree of symlinks.
    matches=$(grep -RlE '10\.0\.100\.|192\.168\.1\.0/24' "$render" || true)
    if [ -n "$matches" ]; then echo "default addresses left in: $matches"; exit 1; fi
    grep -Rq '10\.8\.0\.1/24' "$render/wireguard" || { echo "the VPN server isn't 10.8.0.1"; exit 1; }
    touch $out
  '';

  # Cilium (network.stack = "cilium", k8s/backends/network/stacks/cilium/cilium.nix).
  cilium =
    let
      lab = labs.cilium;
      m = master lab;
      flags = m.services.k3s.extraFlags;
      app = name: lab.nixidyEnv.config.applications.${name};
      gatewayLab = labs.cilium-gateway;
      gatewayObj = lib.findFirst (
        o: o.kind == "Gateway"
      ) null gatewayLab.nixidyEnv.config.applications.cilium-gateway.objects;
    in
    expect "cilium" [
      (is (lib.all (f: lib.hasInfix f flags) [
        "--flannel-backend=none"
        "--disable-network-policy"
        "--disable-kube-proxy"
        "--disable=servicelb"
      ]) "k3s: no flannel, kube-proxy, network policy controller or service load balancer")
      (is (
        !lib.hasInfix "--flannel-backend" (master labs.default).services.k3s.extraFlags
      ) "flannel (the default) keeps k3s' own")
      (is (
        (app "cilium").helm.releases.cilium.values.k8sServiceHost == "192.168.1.10"
        && (app "cilium").syncWave < (app "nixlab-secrets").syncWave
      ) "Cilium reaches the API server at the first master's address, and comes first")
      (is (
        !hasApp lab.nixidyEnv "metallb" && hasApp lab.nixidyEnv "cilium-config"
      ) "no MetalLB: Cilium's own address pool instead")
      (is
        (
          lib.elem 4240 m.networking.firewall.allowedTCPPorts
          && lib.elem "lxc*" m.networking.firewall.trustedInterfaces
          && !(lib.elem 7946 m.networking.firewall.allowedTCPPorts)
        )
        "the firewall opens Cilium's ports, not MetalLB's, and trusts pods' lxc* interfaces (nftables' wildcard)"
      )
      (is (
        m.systemd.services ? nixlab-network-bootstrap
        && lib.elem "nixlab-network-bootstrap.service" m.systemd.services.argocd-bootstrap.after
      ) "the master installs Cilium before Argo CD")
      (is (
        !((master labs.default).systemd.services ? nixlab-network-bootstrap)
      ) "flannel: nothing to install")
      (is (
        (lib.findFirst (o: o.kind == "Service") null (app "wireguard").objects)
        .metadata.annotations."lbipam.cilium.io/ips" == "192.168.1.194"
      ) "services ask Cilium for their fixed address")
      (is (
        gatewayObj.spec.gatewayClassName == "cilium"
        && !hasApp gatewayLab.nixidyEnv "traefik"
        &&
          lib.head gatewayObj.spec.addresses == {
            type = "IPAddress";
            value = "192.168.1.193";
          }
      ) "Cilium's gateway: its GatewayClass, its address, no Traefik")
      (is (
        gatewayLab.nixidyEnv.config.applications.cilium.helm.releases.cilium.values.gatewayAPI.enabled
        && !lab.nixidyEnv.config.applications.cilium.helm.releases.cilium.values.gatewayAPI.enabled
      ) "Cilium serves the Gateway API only when asked")
    ];

  # k3s on every node: labels, leader election, node passwords, its pod network
  # and how it treats a dead node.
  k3s =
    let
      flags = lab: node: lab.nixosConfigurations.${node}.config.services.k3s.extraFlags;
    in
    expect "k3s" [
      (is (
        lib.hasInfix "--node-label=node-role=master" (flags labs.default "tmaster")
        && lib.hasInfix "--node-label=node-role=worker" (flags labs.default "tworker")
      ) "nodes are labelled by role")
      (is (
        !lib.hasInfix "leader-elect" (flags labs.default "tmaster")
      ) "default: k3s' own leader election")
      (is (
        lib.hasInfix "--kube-controller-manager-arg=leader-elect-lease-duration=60s" (
          flags labs.edge "tmaster"
        )
        && !lib.hasInfix "leader-elect" (flags labs.edge "tworker")
      ) "leaderElection: masters only")
      (is (
        labs.edge.nixosConfigurations.tworker.config.systemd.services ? k3s-node-password
        && !(labs.default.nixosConfigurations.tworker.config.systemd.services ? k3s-node-password)
        && !(labs.edge.nixosConfigurations.tmaster.config.systemd.services ? k3s-node-password)
      ) "stableNodePasswords: workers only, opt-in")
      (is (
        lib.hasInfix "flannel-iface"
          (mkTestLab { overrides.nodes.tworker.address = "192.168.1.2"; })
          .nixosConfigurations.tworker.config.systemd.services.k3s.preStart
        && !(lib.hasInfix "flannel-iface" labs.default.nixosConfigurations.tworker.config.systemd.services.k3s.preStart)
      ) "a node with an address carries pod traffic on that address' interface (not the default route's)")
      (is
        (lib.all
          (
            n:
            lib.hasInfix "rm -rf /run/flannel /var/lib/cni"
              labs.default.nixosConfigurations.${n}.config.systemd.services.k3s.preStart
          )
          [
            "tmaster"
            "tworker"
          ]
        )
        "k3s starting without its state clears an old cluster's pod network leftovers (else the first pods get unroutable addresses)"
      )
      (is (
        let
          flags = (master labs.default).services.k3s.extraFlags;
        in
        lib.hasInfix "--kube-apiserver-arg=default-not-ready-toleration-seconds=60" flags
        && lib.hasInfix "--kube-apiserver-arg=default-unreachable-toleration-seconds=60" flags
      ) "pods leave a dead node after a minute, not Kubernetes' five")
      (is (
        labs.default.nixosConfigurations.tmaster.config.systemd.timers ? nixlab-gc-failed-pods
        && !(labs.default.nixosConfigurations.tworker.config.systemd.timers ? nixlab-gc-failed-pods)
      ) "masters clean up failed pods that were replaced, hourly")
    ];

  # The nodes' firewall: the cluster's ports, and NodePorts.
  firewall = expect "firewall" [
    (is
      (
        let
          fw =
            (mkTestLab {
              overrides.lan = {
                subnet = "192.168.50.0/24";
                restrictClusterPorts = true;
              };
            }).nixosConfigurations.tworker.config.networking.firewall;
        in
        !(lib.elem 10250 fw.allowedTCPPorts)
        && !(lib.elem 8472 fw.allowedUDPPorts)
        && lib.elem 22 fw.allowedTCPPorts
        && lib.hasInfix "ip saddr 192.168.50.0/24 udp dport { 8472, 7946, 30000-32767 } accept" fw.extraInputRules
        && lib.hasInfix "ip saddr 192.168.50.0/24 tcp dport { 6443, 10250, 7946, 30000-32767 } accept" fw.extraInputRules
      )
      "firewall: with lan.restrictClusterPorts, the cluster's ports (VXLAN, kubelet, API, NodePorts) answer only lan.subnet"
    )
    (is
      (
        let
          tables = lab: lab.nixosConfigurations.tworker.config.networking.nftables.tables;
          guard =
            (tables (mkTestLab {
              overrides.lan = {
                subnet = "192.168.50.0/24";
                restrictClusterPorts = true;
              };
            })).nixlab-nodeports;
        in
        guard.family == "ip"
        && lib.hasInfix "type filter hook forward priority filter; policy accept;" guard.content
        && lib.hasInfix "meta l4proto { tcp, udp } ct status dnat ct direction original ct original proto-dst 30000-32767 ip saddr != { 192.168.50.0/24, 10.42.0.0/16 } drop" guard.content
        && !(tables labs.default ? nixlab-nodeports)
      )
      "firewall: NodePorts (DNATed: forward, not input) too, from lan.subnet and the pod network only, in a table of nixlab's own; without the setting, no table"
    )
    (is
      (
        let
          lbServices =
            lab:
            lib.filter (o: o.kind == "Service" && (o.spec.type or "") == "LoadBalancer") (
              lib.concatLists (lib.attrValues lab.nixidyEnv.config.build._transformedObjects)
            );
          names = lab: map (o: o.metadata.name) (lbServices lab);
        in
        lib.all (n: lib.elem n (names labs.default)) [
          "traefik"
          "wireguard"
          "pihole-dns-tcp"
          "pihole-dns-udp"
        ]
        && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.default)
        && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.cilium)
        && lib.elem "haproxy" (names labs.edge)
        && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.edge)
        && lbServices labs.single != [ ]
        && lib.all (o: !(o.spec ? allocateLoadBalancerNodePorts)) (lbServices labs.single)
      )
      "nixlab's LoadBalancer Services have no NodePorts with MetalLB or Cilium (k3s' servicelb, on one machine, needs them)"
    )
    (is (
      let
        fw = labs.default.nixosConfigurations.tworker.config.networking.firewall;
      in
      lib.elem 8472 fw.allowedUDPPorts && lib.elem 10250 fw.allowedTCPPorts
    ) "firewall: by default they stay open (the template's lan.subnet is only an example)")
    (is
      (lib.all
        (
          lab:
          lib.all (
            n:
            let
              c = n.config;
            in
            c.networking.nftables.enable
            && c.networking.firewall.package == pkgs.nftables
            && !(c.systemd.services ? firewall)
            && c.networking.nftables.tables ? nixos-fw
            && !c.networking.nftables.flushRuleset
            # nftables' interface wildcard is `*`; iptables' `+` would be a
            # literal name, trusting no interface (Cilium's lxc*).
            && lib.all (i: !lib.hasSuffix "+" i) c.networking.firewall.trustedInterfaces
            # iptables (k3s', kube-router's, the native VPN's rules) stays
            # readable on the node.
            && lib.elem pkgs.iptables c.environment.systemPackages
          ) (lib.attrValues lab.nixosConfigurations)
        )
        (
          with labs;
          [
            default
            cilium
            no-kubernetes
          ]
        )
      )
      "firewall: every node's is nftables, in its own table (inet nixos-fw) that k3s' iptables rules (kube-router rewrites the whole filter table) never touch; the rest of the ruleset is never flushed; trusted interfaces use nftables' wildcard; the iptables command stays"
    )
  ];

  # Every firewall table nixlab writes passes `nft --check` (the ruleset's
  # build runs it): the cluster's (lan.restrictClusterPorts, Cilium), native
  # apps' (containers' forward guard), the NAS', the UPS', the monitoring
  # node's, the native VPN's and gateway's. Building them is the test.
  nftables-rulesets =
    let
      labsWith = with labs; [
        default
        multinode-vm
        cilium
        native-app-vm
        native-apps
        no-kubernetes
        no-kubernetes-multi
        nas
        power
        monitoring
        tailscale
      ];
      rulesets = lib.concatMap (
        lab:
        map (n: lib.elemAt n.config.systemd.services.nftables.serviceConfig.ExecStart 1) (
          lib.attrValues lab.nixosConfigurations
        )
      ) labsWith;
      # Their nixlab parts, as written (no build needed to look).
      text = lib.concatMapStrings (
        lab:
        lib.concatMapStrings (
          n:
          n.config.networking.firewall.extraInputRules
          + lib.concatMapStrings (t: "table ${t.family} ${t.name} {\n${t.content}}\n") (
            lib.attrValues n.config.networking.nftables.tables
          )
        ) (lib.attrValues lab.nixosConfigurations)
      ) labsWith;
    in
    # What they cover (so a lab change can't quietly drop a case).
    assert lib.all (t: lib.hasInfix t text) [
      "table ip nixlab-nodeports"
      "table inet nixlab-native"
      "dport { 139, 445, 2049, 5357 }"
      "dport 3493"
      "dport { 9100, 9633 }"
      "iifname \"wg0\""
    ];
    pkgs.runCommand "nftables-rulesets" { inherit rulesets; } "touch $out";

  # Moving to the nftables firewall, a node's older iptables chains (NixOS'
  # nixos-fw*, nixlab's NodePort and container-port guards) go: every jump
  # to them, then the chain; k3s' own rules stay. A fake iptables keeps each
  # table's rules in a file.
  iptables-leftovers =
    let
      inherit (labs.default.nixosConfigurations.tworker.config.systemd.services.nftables) preStart;
      fakeIptables = pkgs.writeShellScript "iptables" ''
        [ "$1 $2" = "-w -t" ] || exit 2
        f=$ST/$(basename "$0")-$3
        touch "$f"
        op=$4
        shift 4
        case "$op" in
          -S) cat "$f" ;;
          -D)
            grep -qxF -- "-A $*" "$f" || exit 1
            grep -vxF -- "-A $*" "$f" > "$f.new" || true
            mv "$f.new" "$f" ;;
          -F) grep -v -- "^-A $1 " "$f" > "$f.new" || true; mv "$f.new" "$f" ;;
          -X)
            grep -qx -- "-N $1" "$f" || exit 1
            ! grep -q -- "-j $1\$" "$f" || exit 1
            grep -vx -- "-N $1" "$f" > "$f.new" || true
            mv "$f.new" "$f" ;;
        esac
      '';
    in
    pkgs.runCommand "iptables-leftovers" { } ''
      mkdir bin state
      cp ${fakeIptables} bin/iptables
      cp ${fakeIptables} bin/ip6tables
      export PATH=$PWD/bin:${pkgs.gnused}/bin:$PATH ST=$PWD/state
      cat > state/iptables-filter <<'EOF'
      -N nixos-fw
      -N nixos-fw-accept
      -N nixos-fw-log-refuse
      -N nixos-fw-refuse
      -N nixlab-native
      -N KUBE-ROUTER-INPUT
      -A INPUT -j KUBE-ROUTER-INPUT
      -A INPUT -j nixos-fw
      -A FORWARD -p tcp -m conntrack --ctstate DNAT --ctdir ORIGINAL --ctorigdstport 8080 -j nixlab-native
      -A nixos-fw -i lo -j nixos-fw-accept
      -A nixos-fw -j nixos-fw-log-refuse
      -A nixos-fw-accept -j ACCEPT
      -A nixos-fw-log-refuse -j nixos-fw-refuse
      -A nixos-fw-refuse -j DROP
      -A nixlab-native -j DROP
      EOF
      cat > state/iptables-mangle <<'EOF'
      -N nixos-fw-rpfilter
      -N nixlab-nodeports
      -A PREROUTING -j nixos-fw-rpfilter
      -A FORWARD -p udp -m conntrack --ctstate DNAT --ctdir ORIGINAL --ctorigdstport 30000:32767 -j nixlab-nodeports
      -A nixlab-nodeports -j DROP
      EOF
      sed -i 's/^ *//' state/*
      for run in 1 2; do
        ${pkgs.runtimeShell} -e ${pkgs.writeText "pre-start" preStart}
        if grep -h -- "nixos-\|nixlab-" state/*; then echo "run $run: left over (above)"; exit 1; fi
        [ "$(cat state/iptables-filter)" = "$(printf '%s\n' '-N KUBE-ROUTER-INPUT' '-A INPUT -j KUBE-ROUTER-INPUT')" ] \
          || { echo "run $run: k3s' rules changed"; cat state/iptables-filter; exit 1; }
      done
      touch $out
    '';

  # Finished pods: those a controller replaced go, Job pods stay.
  gc-failed-pods =
    let
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          *"get pods"*) cat <<'J'
        {"items": [
          {"metadata": {"namespace": "longhorn-system", "name": "csi-attacher-1", "ownerReferences": [{"kind": "ReplicaSet"}]}},
          {"metadata": {"namespace": "db", "name": "pg-0", "ownerReferences": [{"kind": "StatefulSet"}]}},
          {"metadata": {"namespace": "nextcloud", "name": "dump-1", "ownerReferences": [{"kind": "Job"}]}},
          {"metadata": {"namespace": "default", "name": "bare"}}
        ]}
        J
          ;;
          *delete*) echo "$*" >> deleted ;;
        esac
      '';
    in
    testLib.mkSandboxTest {
      name = "gc-failed-pods";
      runtimeInputs = [
        (import ../../modules/nixos/cluster/failed-pods.nix { inherit pkgs kubectl; })
      ];
      steps = [
        {
          desc = "it runs";
          succeed = "nixlab-gc-failed-pods >/dev/null";
        }
        {
          desc = "a ReplicaSet's failed pod is deleted";
          succeed = "grep -c 'longhorn-system delete pod csi-attacher-1' deleted >/dev/null";
        }
        {
          desc = "a StatefulSet's failed pod is deleted";
          succeed = "grep -c 'db delete pod pg-0' deleted >/dev/null";
        }
        {
          desc = "a Job's failed pod stays";
          fail = "grep -q dump-1 deleted";
        }
        {
          desc = "a pod without a controller stays";
          fail = "grep -q bare deleted";
        }
      ];
    };
}
