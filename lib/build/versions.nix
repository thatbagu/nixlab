# What `nix run .#fix` reads and builds to keep each catalog entry's two
# sides on one release (lib/catalog.nix `version`; tools/ops/update.sh
# follow_versions), as the flake's legacyPackages.<system>.nixlabVersions:
#   plan                     every entry with a version: what fix does for it
#                            (lib/catalog.nix planFor)
#   native.<app>.sources.<source>.{src,npmDeps,cargoDeps}
#                            an image follower's sources (each by the hash
#                            pins/lock.json has for it, a placeholder until
#                            fix wrote it: its build then says the real one)
#   native.<app>.package     its package at that version (fetch-deps: its
#                            .NET dependencies)
{ catalog, pkgs }:

let
  inherit (pkgs) lib;
  plan = catalog.versionPlan { inherit pkgs; };
in
{
  inherit plan;
  native = lib.mapAttrs (name: _: {
    sources = catalog.nativeSourcesOf name pkgs;
    package = catalog.nativePackageOf name pkgs;
  }) (lib.filterAttrs (_: p: p.follows == "image") plan);
}
