# The lab's network stack, as vars.nix sees it: declared here, not in
# modules/vars/options.nix (which only imports this file through its own
# `imports`), so the whole aspect - every stack's own nixidy app
# (stacks/<stack>/<stack>-app.nix) and this setting - stays in one folder
# (docs/architecture-direction.md, "One folder per feature"). A section
# (like every other multi-setting option in options.nix): takes only the
# setting below, any other one is a mistake, not silently ignored.
{
  lib,
  nixlab,
  ...
}:

let
  inherit (lib) mkOption types;
in
{
  options.network = mkOption {
    type = types.submodule {
      options = {
        stack = mkOption {
          # k8s/backends/network's stacks.
          type = types.enum (lib.attrNames nixlab.core.network.stacks);
          default = "flannel";
          description = "The network stack: flannel with MetalLB, or Cilium (eBPF: replaces kube-proxy, enforces network policy, gives services their addresses itself; needs the first master's address). See modules/k8s/backends/network/.";
        };
      };
    };
    default = { };
    description = "The pod network and how services get LAN addresses.";
  };
}
