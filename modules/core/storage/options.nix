# Storage, as vars.nix sees it: declared here, not in
# modules/vars/options.nix (which only imports this file through its own
# `imports`), so this aspect's settings stay in one folder
# (docs/architecture-direction.md, "One folder per feature"). A section
# (like every other multi-setting option in options.nix): takes only the
# settings below, any other one is a mistake, not silently ignored.
#
# Longhorn is nixlab's only storage backend today, but these settings are
# named by function, not by it (storage.*, the same rename dns.* had from
# pihole.* before it: docs/architecture-direction.md, "DNS: the pilot").
# What's genuinely Longhorn-specific (its own gated chart updates, its own
# web UI) stays under storage.longhorn.*; what isn't (whether volumes are
# replicated at all) is storage.enable.
{
  lib,
  config,
  ...
}:

let
  inherit (lib) mkOption types literalExpression;

  single = config.profile == "single";
  kube = config.kubernetes.enable;

  enable =
    description: default:
    mkOption {
      type = types.bool;
      inherit default description;
    };
  # A group that takes only the settings listed: any other one is a mistake
  # (with a "did you mean"), not silently ignored.
  section =
    description: options:
    mkOption {
      type = types.submodule { inherit options; };
      default = { };
      inherit description;
    };
  # Who can reach a web UI (docs: Adding Apps, "Who can reach an app"): the
  # same enum modules/vars/options.nix's own webUis use, redeclared here
  # (like core/monitoring/options.nix's own copy) so this file stays
  # self-contained.
  exposureType = types.enum [
    "public"
    "lan"
    "vpn"
    "none"
  ];
  # A web UI's settings (modules/vars/options.nix's own webUi, redeclared
  # here the same way): Longhorn's is unauthenticated (it has no login of
  # its own).
  webUi =
    { what, host }:
    section
      "${what} at https://${host}.<domain> (on Kubernetes; docs: Services, \"The platform's web UIs\")."
      {
        enable = enable "Route it." true;
        exposure = mkOption {
          type = types.nullOr exposureType;
          default = null;
          description = "Who can reach it: \"lan\" (your LAN and the VPN), \"vpn\" (only VPN users), \"public\" (anyone) or \"none\" (no route). Default: \"lan\" behind the login with single sign-on (sso.enable, with Traefik), otherwise \"vpn\" for the admin group (\"none\" without the VPN). Never \"public\" without the login: it has no login of its own.";
        };
        vpnGroups = mkOption {
          type = types.nullOr (types.listOf types.str);
          default = null;
          example = [ "admin" ];
          description = "With exposure = \"vpn\": only these VPN groups' users get in. Default: [ \"admin\" ].";
        };
        login = mkOption {
          type = types.nullOr types.bool;
          default = null;
          description = "Behind nixlab's login (with exposure \"lan\" or \"public\"): single sign-on through Dex, letting in the admin group's VPN users (they log in over the VPN once; the session then works on your LAN too). Needs sso.enable and Traefik. Default: on when those are.";
        };
      };
in
{
  options.storage = section "The lab's storage: volumes replicated across nodes (Longhorn), or not." {
    enable = mkOption {
      type = types.bool;
      default = !single && kube;
      defaultText = literalExpression ''profile != "single" && kubernetes.enable'';
      description = "Off: k3s' local-path storage (a volume lives on one node).";
    };
    longhorn = section "Settings only Longhorn itself has." {
      autoUpdate = mkOption {
        type = types.bool;
        default = true;
        description = "With GitOps: the master applies a new Longhorn render (a chart bump, changed settings) by itself, every 10 minutes, but only when it's a safe step: a patch release or exactly one minor version up (never a major change or a downgrade), with every volume healthy or detached and no rebuild or engine upgrade running. Otherwise it holds and says why (the LonghornUpdateHeld alert after a day). Off: Longhorn changes wait for you to sync them (Argo CD's Sync, `flux resume kustomization longhorn`), as before.";
      };
      ui = webUi {
        what = "Longhorn's web UI (volumes and backups: it can delete them)";
        host = "longhorn";
      };
    };
  };
}
