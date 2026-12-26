# Cilium (eBPF) as the pod network, replacing flannel and kube-proxy, with its
# own load balancer (LB IPAM and L2 announcements) giving services fixed LAN
# addresses instead of MetalLB, and network policy enforced. Its app is
# cilium-app.nix; the master installs it first (nothing runs without a pod
# network), then the GitOps controller takes it over.
{ lib }:

{
  name = "Cilium";

  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix).
  description = "eBPF pod network: replaces kube-proxy, enforces network policy, and gives services their own addresses.";
  homepage = "https://cilium.io/";
  # homarr-labs/dashboard-icons' svg/cilium.svg (pins/default.nix icons).
  icon = "cilium";
  # standard (docs/catalog-entries.md, "Core provider tiers"): flannel is the
  # network stack's core.
  tier = "standard";

  # Cilium's load balancer replaces k3s' (and MetalLB, which is off).
  k3sDisable = _layers: [ "servicelb" ];

  k3sFlags = [
    "--flannel-backend=none"
    "--disable-network-policy"
    "--disable-kube-proxy"
  ];

  bootstrap = "cilium";

  firewall = {
    tcp = [
      4240 # Cilium's health checks between nodes
      4244 # Hubble (flow visibility)
    ];
    udp = [
      8472 # Cilium's VXLAN tunnel (pod network between nodes)
    ];
    # Off: NixOS' reverse-path filter (nftables) drops the traffic of
    # Cilium's L7 proxy (Envoy, the gateway's) to the pods: the gateway
    # answered 503 (connection timeout) with the app reachable from the host.
    # Cilium does its own source checks.
    checkReversePath = false;
    # Pod traffic to the host. The firewall is nftables: its wildcard is
    # `*` (iptables' `+` would be a literal name, matching no interface).
    trustedInterfaces = [
      "cilium_host"
      "cilium_net"
      "lxc*"
    ];
  };

  # Cilium answers at the address itself (eBPF).
  lbNodePorts = _layers: false;

  lbService =
    {
      ip,
      sharingKey ? null,
    }:
    {
      loadBalancerIP = ip;
      annotations = {
        "lbipam.cilium.io/ips" = ip;
      }
      // lib.optionalAttrs (sharingKey != null) { "lbipam.cilium.io/sharing-key" = sharingKey; };
    };
}
