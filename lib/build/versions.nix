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
#   importOf.<app>           every entry's import contract (lib/catalog/
#                            import.nix importOf, JSON-safe fields only:
#                            images, database, after, versionCommand,
#                            pinned), read here the same lazy way as `plan`
#                            (nixlab import data, tools/data/import.nix):
#                            not forced by anything that doesn't ask for it
#                            by name. pinned: whether images' first entry is
#                            the entry's own pinned image (then it's the
#                            default, unconditionally: import.nix's own
#                            "default: the entry's official image"), or,
#                            with none, the first of its declared
#                            alternatives (then the default instead
#                            autodetects among them, by their paths).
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
  importOf = lib.mapAttrs (
    name: _:
    let
      imp = catalog.importOf name;
    in
    {
      inherit (imp) images after database;
      versionCommand = imp.version.command;
      pinned = catalog.versionOf name != null;
    }
  ) catalog.entries;
}
