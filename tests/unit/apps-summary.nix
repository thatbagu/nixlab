# docs/SUMMARY.md: an "Apps" entry for every catalog app (SUMMARY.md is
# hand-kept, not generated; this keeps it from drifting as entries are
# added or removed, without generating the whole file).
{
  lib,
  expect,
  is,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  catalog = import ../../catalog {
    inherit lib;
    inherit (nixlabDeps) handover interfaces;
  };
  summary = builtins.readFile ../../docs/SUMMARY.md;
  missing = lib.filter (n: !lib.hasInfix "(./apps/${n}.md)" summary) (lib.attrNames catalog);
in
{
  apps-summary = expect "apps-summary" [
    (is (
      missing == [ ]
    ) "docs/SUMMARY.md lists every catalog app's page (./apps/<name>.md): ${toString missing}")
  ];
}
