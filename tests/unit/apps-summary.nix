# docs/SUMMARY.md's own list of apps, between its markers (BEGIN/END
# nixlab apps): one line per catalog entry ("./apps/<name>.md"), its own
# guide nested under it when it has one (meta.guide): written by
# `nix run .#fix` (tools/ops/update.sh summary_apps), read independently
# here, from the catalog's own meta.title and meta.guide, so a new entry
# needs no edit there.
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
  names = lib.sort lib.lessThan (lib.attrNames catalog);
  lineOf =
    name:
    let
      m = catalog.${name}.meta or { };
      title = m.title or name;
    in
    [ "    - [${title}](./apps/${name}.md)" ]
    ++ lib.optional (m ? guide) "      - [${title} Guide](${m.guide})";
  expected = lib.concatLists (map lineOf names);

  summary = builtins.readFile ../../docs/SUMMARY.md;
  lines = lib.splitString "\n" summary;
  index = s: lib.lists.findFirstIndex (l: lib.hasInfix s l) null lines;
  beginAt = index "BEGIN nixlab apps";
  endAt = index "END nixlab apps";
  between =
    if beginAt == null || endAt == null || endAt <= beginAt then
      null
    else
      lib.sublist (beginAt + 1) (endAt - beginAt - 1) lines;
in
{
  apps-summary = expect "apps-summary" [
    (is (between != null) "docs/SUMMARY.md has its apps markers (BEGIN/END nixlab apps)")
    (is (between == expected)
      "docs/SUMMARY.md's apps list matches the catalog's own meta.title and meta.guide (run `nix run .#fix`)"
    )
  ];
}
