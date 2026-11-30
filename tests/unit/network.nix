# Networking: Cilium, custom addresses, several masters.
{
  expect,
  hasApp,
  is,
  labs,
  lib,
  master,
  pkgs,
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

}
