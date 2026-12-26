# The VPN, as vars.nix sees it: declared here, not in
# modules/vars/options.nix (which only imports this file through its own
# `imports`), so the whole aspect - NixOS (WireGuard on vpn.node,
# ./wireguard) and these settings - stays in one folder
# (docs/architecture-direction.md, "One folder per feature"). A section
# (like every other multi-setting option in options.nix): takes only the
# settings below, any other one is a mistake, not silently ignored.
#
# wireguardUsers stays in modules/vars/options.nix: it's the VPN's peers,
# not its placement (docs: WireGuard); vpn.groups.<name> is open on
# purpose (any shape is allowed), checked in derived.nix.
{
  lib,
  config,
  nixlab,
  ...
}:

let
  inherit (lib) mkOption types literalExpression;
  inherit (nixlab) net;
  kube = config.kubernetes.enable;
  ipv4 = types.addCheck types.str net.isIPv4 // {
    description = "IPv4 address (like 192.168.1.10)";
  };
in
{
  options.vpn = mkOption {
    type = types.submodule {
      options = {
        enable = mkOption {
          type = types.bool;
          default = kube;
          defaultText = literalExpression "kubernetes.enable";
          description = "Run the VPN.";
        };
        node = mkOption {
          type = types.nullOr types.str;
          default = null;
          defaultText = literalExpression "the first master (by hostname)";
          example = "worker1";
          description = "Without Kubernetes: the node that runs WireGuard, by its key in nodes or its hostname (default: the first master). Your router forwards UDP 51820 to it: a node set here needs its fixed address (nodes.<name>.address). VPN-only apps need it on the gateway's node. Ignored with Kubernetes (k3s schedules it), with a warning.";
        };
        address = mkOption {
          type = types.nullOr ipv4;
          default = null;
          description = "The VPN's address (from the MetalLB pool).";
        };
        subnet = mkOption {
          type = types.addCheck types.str (s: net.isNetwork s && (net.parseCidr s).prefixLength == 24) // {
            description = "/24 subnet (like \"10.0.100.0/24\")";
          };
          default = "10.0.100.0/24";
          description = "The VPN's own addresses, a /24: the server is .1, users get .2 to .254.";
        };
        groups = mkOption {
          type = types.attrsOf (types.attrsOf types.anything);
          default = { };
          example = {
            work.allowedNetworks = [ "192.168.1.0/24" ];
          };
          description = "VPN groups of your own, and changes to nixlab's (admin, family, friends, guests): allowedNetworks, ... (docs: WireGuard).";
        };
      };
    };
    default = { };
    description = "The WireGuard VPN.";
  };
}
