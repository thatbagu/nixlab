# The lab's GitOps controller, as vars.nix sees it: declared here, not in
# modules/vars/options.nix (which only imports this file through its own
# `imports`), so the whole aspect - every engine's own nixidy module
# (<engine>/app.nix) and these settings - stays in one folder
# (docs/architecture-direction.md, "One folder per feature"). A section
# (like every other multi-setting option in options.nix): takes only the
# settings below, any other one is a mistake, not silently ignored.
{
  lib,
  config,
  nixlab,
  ...
}:

let
  inherit (lib) mkOption types literalExpression;
  single = config.profile == "single";
  kube = config.kubernetes.enable;
  # Who can reach a web UI (docs: Adding Apps, "Who can reach an app"):
  # the same enum modules/vars/options.nix's own webUis use, redeclared
  # here (like core/dns/options.nix's own ipv4) so this file stays
  # self-contained.
  exposureType = types.enum [
    "public"
    "lan"
    "vpn"
    "none"
  ];
in
{
  options.gitops = mkOption {
    type = types.submodule {
      options = {
        enable = mkOption {
          type = types.bool;
          default = !single && kube;
          defaultText = literalExpression ''profile != "single"'';
          description = "A GitOps controller deploys from the rendered branch. Off: k3s applies nixlab's manifests itself.";
        };
        engine = mkOption {
          # k8s/backends/gitops's engines.
          type = types.enum (lib.attrNames nixlab.core.gitops.engines);
          default = "argocd";
          description = "The GitOps controller: Argo CD (with its web UI) or Flux (lighter, no UI).";
        };
        ui = mkOption {
          type = types.submodule {
            options = {
              enable = mkOption {
                type = types.bool;
                default = true;
                description = "Route it.";
              };
              exposure = mkOption {
                type = types.nullOr exposureType;
                default = null;
                description = "Who can reach it: \"lan\" (your LAN and the VPN), \"vpn\" (only VPN users), \"public\" (anyone) or \"none\" (no route). Default: \"lan\" (it has its own login); with the tunnel or Cilium's gateway without lanGatewayIp, \"vpn\" for the admin group (\"none\" without the VPN).";
              };
              vpnGroups = mkOption {
                type = types.nullOr (types.listOf types.str);
                default = null;
                example = [ "admin" ];
                description = "With exposure = \"vpn\": only these VPN groups' users get in. Default: [ \"admin\" ].";
              };
            };
          };
          default = { };
          description = "Argo CD's web UI at https://argocd.<domain> (on Kubernetes; docs: Services, \"The platform's web UIs\").";
        };
      };
    };
    default = { };
    description = "How the manifests reach the cluster.";
  };
}
