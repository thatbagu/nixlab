# What tests what (tests/generate, lib.testIndex): the index, the coverage
# and the checks' names come from names and paths only. The check builds
# the tests again with every way to make a lab (mkNixlab, and mkFlake and
# mkTools, which make tools and flakes from one) replaced by an error, and
# evaluates the index, the coverage, the unmapped checks and every check's
# name in full: reading a lab, a render or a check anywhere in them fails
# here, naming what it forced. (A memory limit would say only that
# something was big; this says what, and holds for a small lab too.)
{
  inputs,
  pkgs,
  lib,
  expect,
  is,
}:

let
  forced =
    what: _:
    throw "lib.testIndex forced ${what}: the index, the coverage and the checks' names may read only names and paths (tests/generate)";
  poisoned = import ../default.nix {
    inherit inputs pkgs;
    mkNixlab = forced "a lab (mkNixlab)";
    mkFlake = forced "a flake (mkFlake)";
    mkTools = forced "the tools (mkTools)";
  };
  inherit (poisoned) index coverage unmapped;
  names = builtins.attrNames poisoned.checks;
  lazy = builtins.deepSeq [
    index
    coverage
    unmapped
    names
  ] true;

  repo = ../..;
  sources = lib.unique (lib.concatMap (d: d.sources) (lib.attrValues index));
  missing = lib.filter (
    s:
    if lib.hasSuffix "/" s then
      !lib.pathIsDirectory (repo + "/${lib.removeSuffix "/" s}")
    else
      !builtins.pathExists (repo + "/${s}")
  ) sources;
  indexed = lib.concatMap (d: d.checks ++ d.vmChecks) (lib.attrValues index);
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  catalogEntries = lib.attrNames (
    import ../../catalog {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    }
  );
in
{
  test-index-lazy = expect "test-index-lazy" [
    (is lazy "the index, coverage and check names read no lab")
    # The poison works: a render, forced, is refused.
    (is (
      !(builtins.tryEval poisoned.checks.render-default.drvPath).success
    ) "a check that reads a lab fails under the poisoned mkNixlab (so the check above means something)")
    (is (missing == [ ]) "every source in the index exists: ${toString missing}")
    (is (lib.all (c: lib.elem c names) indexed) "every indexed check exists")
    (is (lib.all (n: index ? "catalog/${n}") catalogEntries) "every catalog entry is a definition")
    (is (lib.all (
      n: coverage."catalog/${n}".checks > 0 || coverage."catalog/${n}".skip != null
    ) catalogEntries) "every catalog entry has a check, or says why not (tests.skip)")
    (is (lib.all (d: lib.all (s: !lib.hasInfix "*" s) d.sources) (
      lib.attrValues index
    )) "sources are paths, no globs")
    (is (
      index."catalog/vaultwarden".pins.images == [ "vaultwarden" ]
      && lib.elem "vm-catalog-vaultwarden" index."catalog/vaultwarden".vmChecks
      && lib.elem "catalog-vaultwarden" index."catalog/vaultwarden".checks
    ) "an entry's index has its pins, checks and VM tests")
    (is (
      lib.elem "formatting" unmapped && !lib.elem "catalog" unmapped
    ) "a check no definition claims is unmapped")
  ];

  # Every definition (not only the catalog's: lib.testCoverage, over every
  # kind) has a check, or says why not (tests.skip): nothing slips through
  # with none of either. Built from the same poisoned import as
  # test-index-lazy, so this holds without reading a lab either.
  test-coverage = expect "test-coverage" (
    lib.mapAttrsToList (
      def: d: is (d.checks > 0 || d.skip != null) "${def}: a check, or tests.skip saying why not"
    ) coverage
  );
}
