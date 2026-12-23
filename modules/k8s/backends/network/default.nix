# nixlab's network stacks (vars.nix network.stack). Each one provides the same
# interface, so k3s and the services ask the selected stack:
#   name        what it's called in messages
#   k3sDisable  layers -> bundled k3s components it replaces
#   k3sFlags    more flags for the k3s servers
#   bootstrap   the app the master installs before anything else (the pod
#               network itself: nothing runs without it), or null
#   firewall    { tcp; udp; trustedInterfaces; }: what the nodes open for it
#   lbService   { ip, sharingKey } -> { loadBalancerIP; annotations; }: a
#               LoadBalancer Service at a fixed address (sharingKey: Services
#               sharing that address, or null)
#   lbNodePorts layers -> whether its load balancer needs the NodePorts
#               Kubernetes gives every LoadBalancer Service (k3s' servicelb
#               does, for externalTrafficPolicy = Local; MetalLB and
#               Cilium's don't, so nixlab's Services go without)
# A test checks every stack provides all of it.
{ lib }:

let
  # Every stack is a folder here (stacks/<stack>/<stack>.nix), the same
  # pattern as core/dns/'s providers/: no hand list to keep in sync with
  # this directory, and network.stack's enum (modules/vars/options.nix)
  # is derived from these same keys. A stack's own nixidy app
  # (stacks/<stack>/<stack>-app.nix, e.g. cilium-app.nix, imported
  # separately by modules/k8s/nixidy.nix) isn't part of its contract.
  stacksDir = ./stacks;
  stackNames = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir stacksDir)
  );
in
rec {
  stacks = lib.genAttrs stackNames (s: import (stacksDir + "/${s}/${s}.nix") { inherit lib; });
  interface = [
    "name"
    "k3sDisable"
    "k3sFlags"
    "bootstrap"
    "firewall"
    "lbService"
    "lbNodePorts"
  ];

  # Prose for docs generated from this interface later
  # (tests/unit/docs-fields.nix checks it has both).
  docs = {
    summary = "The pod network and load balancer: flannel (k3s' built-in) or Cilium (eBPF, one component fewer).";
    switch = {
      kind = "reinstall";
      how = "the pod network is under everything: every pod would need restarting on the new network. A guided switch with a few minutes of downtime is planned (docs/choices.md, Network stack: flannel or Cilium).";
      test = null;
    };
  };

  selected = vars: stacks.${vars.networkStack};
}
