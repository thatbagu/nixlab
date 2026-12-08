# The nixlab.* options every app module writes and the platform reads, the
# ones no single module owns (the gateway's routes are its own:
# nixlab.gateway, platform/core/gateway.nix).
{ lib, ... }:

{
  options.nixlab.healthchecks = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    default = { };
    description = "Per app: the path the status page checks (webApp/app healthcheck).";
  };
}
