# The status page (vars.nix statusPage.enable): Gatus at status.<domain>,
# with a monitor per app. What it monitors and how is the lab's status page
# (core/status/, the same natively): here each app's route (nixlab.routes)
# at its backend Service, checked from inside the cluster at the app's
# `healthcheck` path ("/" by default).
{
  lib,
  config,
  vars,
  userVars,
  ...
}:

let
  inherit (import ../../../lib/images.nix { inherit lib; }) images;
  name = "status";
  namespace = vars.namespaces.statusPage;
  image = images.gatus;

  # What the page monitors and how, the same natively (core/status/): here,
  # every app's route at its Service.
  status = (import ../../core/status { inherit lib; }).for {
    derived = vars;
    nixidy = config;
    inherit userVars;
  };

  lib' = import ../../../lib { inherit lib userVars; };
in
{
  options.nixlab.routes = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          host = lib.mkOption { type = lib.types.str; };
          service = lib.mkOption { type = lib.types.str; };
          namespace = lib.mkOption { type = lib.types.str; };
          port = lib.mkOption { type = lib.types.port; };
        };
      }
    );
    default = { };
    description = "Per app: its route's host and backend Service (for the status page).";
  };

  options.nixlab.healthchecks = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    default = { };
    description = "Per app: the path the status page checks (webApp/app healthcheck).";
  };

  # (features.statusPage: statusPage.enable, on Kubernetes; then
  # status.enable says the same.)
  config = lib.mkIf vars.features.statusPage (
    lib'.webApp {
      inherit name namespace image;
      inherit (status) host;
      inherit (status.web) port;
      # statusPage.exposure: your LAN and the VPN by default.
      inherit (status) exposure;
      env.GATUS_CONFIG_PATH = "/config/config.yaml";
      runAsUser = 65534;
      extraResources = [
        {
          apiVersion = "v1";
          kind = "ConfigMap";
          metadata = {
            name = "gatus-config";
            inherit namespace;
          };
          data."config.yaml" = builtins.toJSON status.gatus;
        }
      ];
      extraVolumes = [
        {
          name = "config";
          configMap.name = "gatus-config";
        }
      ];
      extraMounts = [
        {
          name = "config";
          mountPath = "/config";
          readOnly = true;
        }
      ];
    }
  );
}
