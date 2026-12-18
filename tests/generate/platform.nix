# The platform's services' cheap checks, derived from their own files
# (modules/k8s/platform/<area>/<name>.nix, each docs.services.<name>:
# modules/k8s/interface.nix): for every one, that it renders with it on,
# and (where it has an off state of its own, not shared with another
# service) that nothing of it is left in the render with it off (no
# Application the GitOps controller would apply: config.applications,
# the same ownership nixidy.nix renders into objects).
#
# Checks an existing generic one already covers for every service that
# owns a pin (pins, pins-lock, vm-images-complete) are registered instead
# (tests/index.nix), not duplicated here.
#
# Every entry reuses an existing lab (tests/labs.nix variants): no new lab
# is made for this.
{
  lib,
  pkgs,
}:

{ lab }:

let
  # name -> its file (area/name.nix, or area/default.nix); the
  # Application(s) it owns (config.applications); a lab with it on, and
  # one with it off (null: no isolated off state, e.g. secrets and the
  # web UIs, which piggyback on other services' own); its vars.nix switch
  # and its namespace. Shared with modules/k8s/platform/_page.nix
  # (docs/platform-services.md): one table, lib/platform-services.nix.
  inherit (import ../../lib/cluster/platform-services.nix) services;

  applicationsOf = labName: (lab labName).nixidyEnv.config.applications;
in
lib.mapAttrs' (
  name: s:
  lib.nameValuePair "platform/${name}" {
    sources = [
      "modules/k8s/platform/${s.file}"
      "tests/generate/platform.nix"
    ];
    aspects = {
      render.check = pkgs.runCommand "platform-${name}-render" {
        r = (lab s.on).nixidyEnv.environmentPackage;
      } "touch $out";
    }
    // lib.optionalAttrs (s.off != null) {
      leftovers.check =
        let
          left = lib.filter (a: applicationsOf s.off ? ${a}) s.apps;
        in
        pkgs.runCommand "platform-${name}-leftovers" { } (
          if left == [ ] then
            "touch $out"
          else
            ''
              cat <<'EOF'
              platform/${name}: with it off (${s.off}), still rendered: ${toString left}
              EOF
              exit 1
            ''
        );
    };
  }
) services
