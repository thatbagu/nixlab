# Catalog entries' cheap checks, derived from the catalog itself
# (tests/generate): for every entry, that its NixOS module (when it has
# one) renders with the app on.
#
# Checks an existing hand-written one already covers every applicable
# entry generically (catalog-parity, catalog-units, catalog-state,
# catalog-entry-secrets, catalog-docs, catalog-reference, and now
# catalog-nixos-images and handover-volumes) are registered instead
# (tests/index.nix), not duplicated here.
#
# A generic VM test (grouping entries into a couple of VM tests for the
# runtime switch) was tried here and pulled out to its own branch
# (test/derived-vm-catalog) after repeated CI failures (missing
# NixOS-image reloads on switch, disk pressure with several apps on one
# machine): it needs more work before it's worth the CI time.
{
  lib,
  pkgs,
}:

{ lab }:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  inherit
    ((import ../../lib {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    }).catalog
    )
    nixlabEntries
    ;
in
lib.mapAttrs' (
  name: e:
  let
    labName = "catalog-entry-${name}";
  in
  lib.nameValuePair "catalog/${name}" {
    sources = [ "tests/generate/catalog.nix" ];
    labs.${labName} = {
      overrides = {
        # A native app needs a fixed address: the gateway reaches it there.
        nodes.tmaster.address = "192.168.1.10";
        apps.${name} = {
          enable = true;
        }
        // lib.optionalAttrs (e ? native) { runtime = "native"; };
      };
    };
    aspects.render.check = pkgs.runCommand "catalog-${name}-render" {
      r = (lab labName).nixidyEnv.environmentPackage;
    } "touch $out";
  }
) nixlabEntries
