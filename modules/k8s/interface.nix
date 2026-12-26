# The nixlab.* options every app module writes and the platform reads, the
# ones no single module owns (the gateway's routes are its own:
# nixlab.gateway, modules/core/gateway/dispatcher.nix).
{ lib, ... }:

{
  options.nixlab.healthchecks = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    default = { };
    description = "Per app: the path the status page checks (webApp/app healthcheck).";
  };

  # Prose for a platform service, so docs can be generated from it later
  # (tests/unit/docs-fields.nix checks every one named here has it): each
  # modules/k8s/platform/<area>/<name>.nix sets its own
  # docs.services.<name>. Everything derivable (what it is, its switch,
  # its settings) stays derived; this is only what isn't: a one-line
  # summary, and what it needs beyond its own switch.
  options.docs.services = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          summary = lib.mkOption {
            type = lib.types.str;
            description = "One line: what it does for the lab.";
          };
          needs = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Other switches it needs beyond its own (shown besides what derived.nix already checks).";
          };
        };
      }
    );
    default = { };
    description = "Per platform service: its docs.";
  };
}
