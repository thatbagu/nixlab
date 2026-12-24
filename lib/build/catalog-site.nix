# packages.x86_64-linux.catalog-site: the website's Apps page builds its
# cards from this (tools/ci/apps-page.py), and nothing else: every field
# below is the app's own catalog entry, nothing derived twice.
#   $out/catalog.json  a list, sorted by category then name: { name; title
#                       (meta.title or null); category; description;
#                       homepage; guide ("<page>.html" or null); settings
#                       ("apps/<name>.html"); enable
#                       ("apps.<name>.enable = true;"); icon
#                       ("icons/<name>.svg" or null); runtimes (meta's
#                       runtimesOf: the same function
#                       modules/apps/catalog.nix uses, not re-derived); }
#   $out/icons/<name>.svg  each icon any entry's meta.icon names (pins'
#                       icons, lib/default.nix), fetched by its pinned hash
{
  pkgs,
  lib,
  # nixlab's catalog (lib/catalog/catalog.nix, through lib/default.nix):
  # entries, runtimesOf.
  catalog,
  # The pinned icons (lib/default.nix icons, pins/default.nix icons): by
  # name, { url; hash; }.
  icons,
}:

let
  inherit (catalog) entries;
  names = lib.attrNames entries;
  usedIcons = lib.unique (lib.filter (i: i != null) (map (n: entries.${n}.meta.icon or null) names));
  # meta.guide ("./nextcloud.md", relative to docs/) as the website spells
  # it ("nextcloud.html", relative to docs/ too: tools/ci/apps-page.py
  # reads it as "docs/${guide}").
  guideOf =
    m: if m ? guide then "${lib.removeSuffix ".md" (lib.removePrefix "./" m.guide)}.html" else null;
  entryOf =
    n:
    let
      m = entries.${n}.meta;
    in
    {
      name = n;
      title = m.title or null;
      inherit (m) category description homepage;
      guide = guideOf m;
      settings = "apps/${n}.html";
      enable = "apps.${n}.enable = true;";
      icon = if m ? icon then "icons/${m.icon}.svg" else null;
      runtimes = catalog.runtimesOf entries.${n};
    };
  sorted = lib.sort (a: b: a.category < b.category || (a.category == b.category && a.name < b.name)) (
    map entryOf names
  );
  catalogJson = pkgs.writeText "catalog.json" (builtins.toJSON sorted);
in
pkgs.runCommand "catalog-site"
  {
    # The entries as plain Nix data (tests/unit/catalog-site.nix): reading
    # it doesn't build the derivation (no network needed to check it).
    passthru.entries = sorted;
    # Every icon an entry uses, read the same way (`nix run .#fix`,
    # tools/ops/update.sh icon_pins: what pins/default.nix icons.names and
    # pins/lock.json icons.hashes must cover).
    passthru.usedIcons = usedIcons;
  }
  (
    ''
      mkdir -p $out/icons
      cp ${catalogJson} $out/catalog.json
    ''
    + lib.concatMapStrings (i: ''
      cp ${pkgs.fetchurl { inherit (icons.${i}) url hash; }} $out/icons/${i}.svg
    '') usedIcons
  )
