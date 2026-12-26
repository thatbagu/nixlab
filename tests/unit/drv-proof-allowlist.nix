# drv-proof.yml's allowlist (checks whose drvPath a pure-move refactor may
# leave differing, since they read the whole repository tree) is computed
# by evaluating every check's wholeTree flag (tests/lib.nix's
# markWholeTree, tools/ci/drv-proof.sh allowlist), not a hand-typed list.
# markWholeTree itself always sets the flag, so any check built through it
# is automatically covered (detecting from a derivation's own inputs
# whether it actually read the repo root isn't cheap at eval time); this
# only has to prove today's nine whole-tree checks (repo.nix's five,
# pins.nix's pins, scaffold.nix's scaffold, tools.nix's tool-library-root,
# changelog.nix's changelog-merge and changelog-fragment-nesting) are still built that way.
{
  callTest,
  lib,
  expect,
  is,
  pkgs,
  testLib,
}:

let
  # Re-imported here (not the flake's merged `checks`, which these files
  # are themselves part of: reading that back here would recurse), and
  # only the checks known to read the whole tree, so forcing them doesn't
  # also force every other (possibly expensive) check these files define.
  repoChecks = callTest ./repo.nix { };
  pinsChecks = callTest ./pins.nix { };
  scaffoldChecks = callTest ./scaffold.nix { };
  toolsChecks = callTest ./tools.nix { };
  changelogChecks = callTest ./changelog.nix { };
  wholeTree = {
    inherit (repoChecks)
      formatting
      nextcloud-removed
      no-cross-imports
      no-hand-built-service-urls
      persistence-keyed
      ;
    inherit (pinsChecks) pins;
    inherit (scaffoldChecks) scaffold;
    inherit (toolsChecks) tool-library-root;
    inherit (changelogChecks) changelog-merge changelog-fragment-nesting;
  };
  unmarked = lib.attrNames (lib.filterAttrs (_: c: !(c.wholeTree or false)) wholeTree);
in
{
  drv-proof-allowlist = expect "drv-proof-allowlist" [
    (is (
      testLib.markWholeTree (pkgs.runCommand "drv-proof-allowlist-probe" { } "touch $out") ? wholeTree
    ) "markWholeTree marks the check it wraps")
    (is (unmarked == [ ]) "every whole-tree check is marked: ${toString unmarked}")
  ];
}
