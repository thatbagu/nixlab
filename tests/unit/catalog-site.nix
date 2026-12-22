# packages.x86_64-linux.catalog-site (lib/build/catalog-site.nix): every
# entry's runtimes in catalog.json are its own runtimesOf (lib/catalog/
# catalog.nix), not re-derived (the Signal and Telegram proxies' meta.runtimes
# = [ "kubernetes" ] included), and every settings and guide link it writes
# targets something real: an anchor in docs/catalog.md (catalog/_page.nix),
# or a page in docs/.
{
  pkgs,
  lib,
  expect,
  is,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  nixlab = import ../../lib {
    inherit lib;
    inherit (nixlabDeps) handover interfaces;
  };
  site = import ../../lib/build/catalog-site.nix {
    inherit pkgs lib;
    inherit (nixlab) catalog icons;
  };
  # The entries as plain Nix data (site.passthru.entries): no build, no
  # network, needed to check this.
  inherit (site) entries;
  catalogPage = import ../../catalog/_page.nix {
    inherit lib;
    inherit (nixlabDeps) handover interfaces;
  };
  runtimesWrong = lib.filter (
    e: e.runtimes != nixlab.catalog.runtimesOf nixlab.catalog.entries.${e.name}
  ) entries;
  settingsMissing = lib.filter (e: !lib.hasInfix "<a id=\"app-${e.name}\"></a>" catalogPage) entries;
  guided = lib.filter (e: e.guide != null) entries;
  guidePage = g: ../../docs + "/${lib.removeSuffix ".html" g}.md";
  guideMissing = lib.filter (e: !builtins.pathExists (guidePage e.guide)) guided;
in
{
  catalog-site = expect "catalog-site" [
    (is (runtimesWrong == [ ])
      "catalog.json's runtimes follow runtimesOf: ${toString (map (e: e.name) runtimesWrong)}"
    )
    (is (settingsMissing == [ ])
      "catalog.json's settings link targets an anchor in docs/catalog.md: ${
        toString (map (e: e.name) settingsMissing)
      }"
    )
    (is (guideMissing == [ ])
      "catalog.json's guide link targets a page in docs/: ${toString (map (e: e.name) guideMissing)}"
    )
  ];
}
