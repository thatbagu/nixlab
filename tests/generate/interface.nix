# The interfaces' cheap checks, derived from their own files (core
# services behind one, modules/core/<dir>; the Kubernetes backends,
# modules/k8s/backends/<dir>): for every one, that every implementation
# provides the whole interface.
#
# The core services (dns, status, gateway, vpn, monitoring, sso) already
# have this checked by hand (core-<dir>.nix's coreParity, its first
# assertion; sso's own in tests/unit/sso.nix's sso-contract), so it's
# registered for them instead (tests/index.nix), not duplicated here. The
# Kubernetes backends (gitops, network) have no such check yet:
# generated here, from the module's own `interface` and its implementations
# (engines, stacks), reading no lab.
#
# docs.switch.test (modules/k8s/interface.nix): the switch's own VM test,
# where one exists (only gitops, vm-gitops-switch), is registered under the
# interface too (tests/index.nix); no new VM test here.
{
  lib,
  pkgs,
}:

{ lab }:

let
  core =
    lib.genAttrs
      [
        "dns"
        "status"
        "gateway"
        "vpn"
        "monitoring"
        "sso"
      ]
      (name: {
        sources = [ "modules/core/${name}/" ];
      });

  # A Kubernetes backend: its own implementations (`attr`) all provide its
  # `interface` (both plain attributes of the module, read with no lab).
  backend =
    name: dir: attr:
    let
      mod = import (../../modules/k8s/backends + "/${dir}") { inherit lib; };
      impls = mod.${attr};
      missing = lib.concatMap (
        impl:
        let
          n = impls.${impl};
        in
        map (f: "${impl}.${f}") (lib.filter (f: !(n ? ${f})) mod.interface)
      ) (lib.attrNames impls);
    in
    {
      sources = [
        "modules/k8s/backends/${dir}/"
        "tests/generate/interface.nix"
      ];
      aspects.all-implementations.check = pkgs.runCommand "interface-${name}-all-implementations" { } (
        if missing == [ ] then
          "touch $out"
        else
          ''
            cat <<'EOF'
            interface/${name}: an implementation is missing from its interface: ${toString missing}
            EOF
            exit 1
          ''
      );
    };
in
lib.mapAttrs' (name: v: lib.nameValuePair "interface/${name}" v) (
  core
  // {
    gitops = backend "gitops" "gitops" "engines";
    network = backend "network" "network" "stacks";
  }
)
