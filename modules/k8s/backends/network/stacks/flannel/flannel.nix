# k3s' own pod network (flannel, VXLAN), with MetalLB (L2) giving services
# fixed LAN addresses, or k3s' service load balancer without it.
{ lib }:

{
  name = "flannel + MetalLB";

  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix). No dedicated flannel icon in
  # homarr-labs/dashboard-icons: "coreos" stands in (flannel started
  # there).
  description = "k3s' built-in pod network (VXLAN), with MetalLB giving services fixed LAN addresses.";
  homepage = "https://github.com/flannel-io/flannel";
  icon = "coreos";
  # core (docs/catalog-entries.md, "Core provider tiers"): network.stack's
  # default. A test checks exactly one network stack is core
  # (tests/unit/gitops.nix).
  tier = "core";

  # MetalLB replaces k3s' service load balancer when it's on.
  k3sDisable = layers: lib.optional layers.metallb "servicelb";

  # k3s runs flannel itself.
  k3sFlags = [ ];
  bootstrap = null;

  firewall = {
    tcp = [
      7946 # MetalLB memberlist
    ];
    udp = [
      8472 # flannel VXLAN (pod network between nodes)
      7946 # MetalLB memberlist
    ];
    # Pod traffic to the host (kubelet, API via the kubernetes Service, ...).
    trustedInterfaces = [
      "cni0"
      "flannel.1"
    ];
  };

  # k3s' servicelb forwards a Local-policy Service's traffic to the
  # Service's NodePort on the node (klipper-lb's DEST_PORT); MetalLB answers
  # at the address itself.
  lbNodePorts = layers: !layers.metallb;

  lbService =
    {
      ip,
      sharingKey ? null,
    }:
    {
      loadBalancerIP = ip;
      annotations = lib.optionalAttrs (sharingKey != null) {
        "metallb.universe.tf/allow-shared-ip" = sharingKey;
      };
    };
}
