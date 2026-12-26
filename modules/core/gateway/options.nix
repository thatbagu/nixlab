# The gateway, as vars.nix sees it: a module of nixlab's top-level
# evaluation (modules/top-level.nix), contributing these settings to
# nixlab.modules.vars.gateway, which modules/vars/options.nix imports with
# every other feature's (nixlab.core.top) - not by this file's name. So the
# whole aspect - NixOS (the native Caddy gateway, ./caddy), nixidy (the
# dispatcher, ./dispatcher.nix, which still merges providers/traefik and
# providers/cilium itself: see its own header) and these settings - stays
# in one folder (docs/architecture-direction.md, "One folder per feature",
# step F). A section (like every other multi-setting option in
# options.nix): takes only the settings below, any other one is a mistake,
# not silently ignored. `nixlab` is still the vars evaluation's own
# argument (the shared library: its net helpers, nixlab.core's providers),
# until that evaluation moves into the top-level one too.
#
# ingress.enable (whether the gateway runs at all, on Kubernetes) stays in
# modules/vars/options.nix: it's the layer's on/off switch, next to
# metallb.enable and certManager.enable, not this aspect's placement or
# implementation.
{
  nixlab.modules.vars.gateway =
    {
      lib,
      nixlab,
      ...
    }:

    let
      inherit (lib) mkOption types literalExpression;
      inherit (nixlab) net;
      ipv4 = types.addCheck types.str net.isIPv4 // {
        description = "IPv4 address (like 192.168.1.10)";
      };
    in
    {
      options.gateway = mkOption {
        type = types.submodule {
          options = {
            node = mkOption {
              type = types.nullOr types.str;
              default = null;
              defaultText = literalExpression "the first master (by hostname)";
              example = "worker1";
              description = "Without Kubernetes: the node that runs the gateway (Caddy, with the status page, DDNS and the tunnel's client), by its key in nodes or its hostname (default: the first master). Your router forwards 80 and 443 to it: a node set here needs its fixed address (nodes.<name>.address). Ignored with Kubernetes (k3s schedules it), with a warning.";
            };
            address = mkOption {
              type = types.nullOr ipv4;
              default = null;
              description = "The gateway's address (from the MetalLB pool): every app's HTTPS.";
            };
            implementation = mkOption {
              # core/gateway/'s providers.
              type = types.enum (lib.attrNames nixlab.core.gateway.providers);
              default = "traefik";
              description = "What serves the Gateway API: Traefik, or Cilium's own gateway (needs network.stack = \"cilium\"; not with the edge proxy). See modules/core/gateway/dispatcher.nix.";
            };
          };
        };
        default = { };
        description = "The gateway: Traefik or Cilium's gateway on Kubernetes (HTTPRoutes), Caddy natively (ingress.enable turns the Kubernetes one on; gateway.node and gateway.address place it, whichever it is).";
      };
    };
}
