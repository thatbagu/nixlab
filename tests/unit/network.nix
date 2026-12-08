# The cluster's nodes and network: several masters, k3s, the firewall, custom
# addresses and Cilium.
{
  expect,
  hasApp,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  pkgs,
  testLib,
}:

{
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
        !(builtins.tryEval
          (mkTestLab {
            replace.nodes = {
              a = node "a";
              b = node "b";
              c = node "c";
            };
          }).nixosConfigurations.a.config.system.build.toplevel.drvPath
        ).success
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

  # Cilium (network.stack = "cilium", k8s/backends/network/cilium.nix).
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
      (is (
        lib.elem 4240 m.networking.firewall.allowedTCPPorts
        && lib.elem "lxc+" m.networking.firewall.trustedInterfaces
        && !(lib.elem 7946 m.networking.firewall.allowedTCPPorts)
      ) "the firewall opens Cilium's ports, not MetalLB's")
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
        && lib.hasInfix "-s 192.168.50.0/24 -p udp -m multiport --dports 8472,7946,30000:32767" fw.extraCommands
        && lib.hasInfix "-s 192.168.50.0/24 -p tcp -m multiport --dports 6443,10250,7946,30000:32767" fw.extraCommands
      )
      "firewall: with lan.restrictClusterPorts, the cluster's ports (VXLAN, kubelet, API, NodePorts) answer only lan.subnet"
    )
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
          jump =
            p:
            "iptables -w -t mangle -I FORWARD -p ${p} -m conntrack --ctstate DNAT --ctdir ORIGINAL --ctorigdstport 30000:32767 -j nixlab-nodeports";
        in
        lib.hasInfix (jump "tcp") fw.extraCommands
        && lib.hasInfix (jump "udp") fw.extraCommands
        && lib.hasInfix "iptables -w -t mangle -A nixlab-nodeports -s 192.168.50.0/24 -j RETURN\niptables -w -t mangle -A nixlab-nodeports -s 10.42.0.0/16 -j RETURN\niptables -w -t mangle -A nixlab-nodeports -j DROP" fw.extraCommands
        && !lib.hasInfix "-I FORWARD" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands
        && lib.hasInfix "-X nixlab-nodeports" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands
      )
      "firewall: NodePorts (DNATed: FORWARD, not input) too, from lan.subnet and the pod network only; without the setting, a left-over rule is removed"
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
  ];

  # The NodePort guard's firewall lines run again on what an older nixlab or
  # a failed run left: a jump of another spec (before --ctdir), the chain
  # still there. A fake iptables keeps the mangle FORWARD rules in a file;
  # each run must leave exactly one jump per protocol and others' rules alone.
  nodeport-guard-rerun =
    let
      fw =
        (mkTestLab {
          overrides.lan = {
            subnet = "192.168.50.0/24";
            restrictClusterPorts = true;
          };
        }).nixosConfigurations.tworker.config.networking.firewall;
      fakeIptables = pkgs.writeShellScript "iptables" ''
        args="$*"
        case "$args" in
          "-w -t mangle -S FORWARD") echo "-P FORWARD ACCEPT"; cat "$RULES" ;;
          "-w -t mangle -D FORWARD "*)
            rule="-A ''${args#-w -t mangle -D }"
            grep -qxF -- "$rule" "$RULES" || exit 1
            grep -vxF -- "$rule" "$RULES" > "$RULES.new" || true
            mv "$RULES.new" "$RULES" ;;
          "-w -t mangle -I FORWARD "*) echo "-A ''${args#-w -t mangle -I }" >> "$RULES" ;;
          "-w -t mangle -X nixlab-nodeports")
            ! grep -q -- "-j nixlab-nodeports$" "$RULES" || exit 1
            rm -f "$CHAIN" ;;
          "-w -t mangle -N nixlab-nodeports") [ ! -e "$CHAIN" ] || exit 1; touch "$CHAIN" ;;
        esac
      '';
    in
    pkgs.runCommand "nodeport-guard-rerun" { } ''
      mkdir bin
      cp ${fakeIptables} bin/iptables
      cp ${fakeIptables} bin/ip6tables
      export PATH=$PWD/bin:$PATH RULES=$PWD/rules CHAIN=$PWD/chain
      touch "$CHAIN"
      cat > "$RULES" <<'EOF'
      -A FORWARD -p tcp -m conntrack --ctstate DNAT --ctorigdstport 30000:32767 -j nixlab-nodeports
      -A FORWARD -m comment --comment "kube-proxy" -j KUBE-FORWARD
      -A FORWARD -p udp -m conntrack --ctstate DNAT --ctorigdstport 30000:32767 --ctdir ORIGINAL -j nixlab-nodeports
      EOF
      sed -i 's/^ *//' "$RULES"
      for run in 1 2 3; do
        ${pkgs.runtimeShell} -e ${pkgs.writeText "extra-commands" fw.extraCommands}
        for p in tcp udp; do
          n=$(grep -c -- "-p $p .*-j nixlab-nodeports$" "$RULES" || true)
          [ "$n" = 1 ] || { echo "run $run: $n $p jumps"; cat "$RULES"; exit 1; }
        done
        grep -q -- "-j KUBE-FORWARD$" "$RULES" || { echo "run $run: removed another rule"; exit 1; }
        grep -q -- "--ctdir ORIGINAL" <(grep -- "-p tcp" "$RULES") || { echo "run $run: the old spec stayed"; exit 1; }
      done
      touch $out
    '';

  # With k3s running, the firewall's start and reload run NixOS' script
  # again when it fails or leaves chains other than the reference (built
  # where nothing else writes), up to 3 times, then fail; without k3s, the
  # script runs once, as it is. A fake iptables keeps the chains in files.
  firewall-retry =
    let
      unit = labs.default.nixosConfigurations.tworker.config.systemd.services.firewall.serviceConfig;
      words = cmd: lib.splitString " " (lib.removePrefix "@" cmd);
      retry = lib.head (words unit.ExecReload);
      fakeIptables = pkgs.writeShellScript "iptables" ''
        case "$*" in
          "-w -D INPUT -j "*) exit 1 ;;
          "-w -S "*) cat "$ST/$3" 2>/dev/null || { echo "iptables: No chain/target/match by that name." >&2; exit 1; } ;;
        esac
      '';
      # The reference's namespace: chains of its own.
      fakeUnshare = pkgs.writeShellScript "unshare" ''
        export ST=$ST.ref
        mkdir -p "$ST"
        shift
        exec "$@"
      '';
      good = pkgs.writeShellScript "good" ''
        echo "-A INPUT -j nixos-fw" > "$ST/INPUT"
        for c in nixos-fw nixos-fw-accept nixos-fw-log-refuse nixos-fw-refuse; do echo "-N $c" > "$ST/$c"; done
        echo "-A nixos-fw -p tcp -m tcp --dport 22 -j nixos-fw-accept" >> "$ST/nixos-fw"
      '';
      # Its first run loses a rule to another writer, then runs as built.
      flaky = pkgs.writeShellScript "flaky" ''
        echo x >> "$ST/calls"
        ${good}
        if [ "$(wc -l < "$ST/calls")" = 1 ]; then echo "-N nixos-fw" > "$ST/nixos-fw"; fi
      '';
      broken = pkgs.writeShellScript "broken" ''
        echo x >> "$ST/calls"
        exit 1
      '';
    in
    assert lib.hasSuffix "/bin/firewall-reload" (lib.elemAt (words unit.ExecReload) 2);
    assert lib.hasSuffix "/bin/firewall-start" (lib.last (words unit.ExecReload));
    assert lib.hasSuffix "/bin/firewall-start" (lib.elemAt (words unit.ExecStart) 2);
    assert lib.hasInfix "nixlab-firewall-retry" retry && lib.head (words unit.ExecStart) == retry;
    pkgs.runCommand "firewall-retry" { } ''
      mkdir bin
      cp ${fakeIptables} bin/iptables
      cp ${fakeUnshare} bin/unshare
      printf '#!${pkgs.runtimeShell}\necho "$K3S"\n' > bin/systemctl
      chmod +x bin/systemctl
      export PATH=$PWD/bin:$PATH ST=$PWD/state K3S=active
      calls() { wc -l < state/calls; }
      fresh() { rm -rf state state.ref; mkdir state; }

      fresh
      ${retry} ${flaky} ${good}
      [ "$(calls)" = 2 ] || { echo "a lost rule wasn't run again"; exit 1; }
      [ "$(cat state/nixos-fw | wc -l)" = 2 ]

      fresh
      if ${retry} ${broken} ${good}; then echo "a broken firewall passed"; exit 1; fi
      [ "$(calls)" = 3 ]

      fresh
      K3S=inactive ${retry} ${flaky} ${good}
      [ "$(calls)" = 1 ] || { echo "without k3s, the script should run once"; exit 1; }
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
