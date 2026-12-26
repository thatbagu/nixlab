# packages.x86_64-linux.catalog-site (lib/build/catalog-site.nix): every
# entry's runtimes in catalog.json are its own runtimesOf (lib/catalog/
# catalog.nix), not re-derived (the Signal and Telegram proxies' meta.runtimes
# = [ "kubernetes" ] included), and every settings and guide link it writes
# targets something real: a page in docs/apps/ (catalog/_apps-page.nix),
# or a page in docs/. Every app entry has kind = "app"; every core entry
# (a provider of one of the core services behind one interface, or a fixed
# platform service: PLAN.md "2a") has kind = "core" with a description,
# homepage and icon of its own, and nothing in nixlab's own providers or
# platform services is missing from the list.
{
  pkgs,
  lib,
  expect,
  is,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  inherit (nixlabDeps) nixlab;
  site = import ../../lib/build/catalog-site.nix {
    inherit pkgs lib;
    inherit (nixlab)
      catalog
      icons
      interfaces
      platformServices
      ;
  };
  # The entries as plain Nix data (site.passthru.entries): no build, no
  # network, needed to check this.
  inherit (site) entries;
  apps = lib.filter (e: e.kind == "app") entries;
  core = lib.filter (e: e.kind == "core") entries;
  # A ".html" (optionally "#anchor") link, as catalog.json writes it, as
  # the page in docs/ it names (its source, before mdBook renders it; the
  # anchor itself is the CI lint job's own link checker to catch, not
  # this).
  page =
    p:
    let
      base = lib.head (lib.splitString "#" p);
    in
    ../../docs + "/${lib.removeSuffix ".html" base}.md";
  runtimesWrong = lib.filter (
    e: e.kind == "app" && e.runtimes != nixlab.catalog.runtimesOf nixlab.catalog.entries.${e.name}
  ) entries;
  settingsNeeded = lib.filter (e: e.settings != null) entries;
  settingsMissing = lib.filter (e: !builtins.pathExists (page e.settings)) settingsNeeded;
  guided = lib.filter (e: e.guide != null) entries;
  guideMissing = lib.filter (e: !builtins.pathExists (page e.guide)) guided;
  kindWrong = lib.filter (e: e.kind != "app" && e.kind != "core") entries;
  tierWrong = lib.filter (
    e:
    e.kind == "app"
    && !(lib.elem e.tier [
      "popular"
      "standard"
    ])
  ) entries;
  # A provider/engine/stack card's own tier (PLAN.md "2f-core"): "core" or
  # "standard" (docs/catalog-entries.md, "Core provider tiers"); a platform
  # service's card (never swappable) has none.
  coreTierWrong = lib.filter (
    e:
    if lib.hasPrefix "platform-" e.name then
      e.tier != null
    else
      !(lib.elem e.tier [
        "core"
        "standard"
      ])
  ) core;
  coreIncomplete = lib.filter (
    e:
    e.title == null
    || e.description == ""
    || e.homepage == ""
    || e.icon == null
    || e.choice == ""
    # A real vars.nix line, shown and copied like an app's enable line.
    || builtins.match "[A-Za-z0-9_.]+ = [^;]+;" (e.enable or "") == null
  ) core;

  # Every axis' provider/engine/stack, and every selected platform
  # service (lib/build/catalog-site.nix's own filter, reproduced here to
  # check nothing it lists is missing from `core`): each must have a card.
  axisKeys = [
    "core-dns"
    "core-sso"
    "core-gateway"
    "gitops"
    "network"
  ];
  groupOf = m: m.providers or m.engines or m.stacks or { };
  expectedProviderNames = lib.concatMap (
    key: map (p: "${key}-${p}") (lib.attrNames (groupOf nixlab.interfaces.modules.${key}))
  ) axisKeys;
  allProviderNames = lib.unique (
    lib.concatMap (key: lib.attrNames (groupOf nixlab.interfaces.modules.${key})) axisKeys
  );
  expectedPlatformNames = map (n: "platform-${n}") (
    lib.attrNames (
      lib.filterAttrs (
        n: svc: svc.switch != null && !lib.any (app: lib.elem app allProviderNames) svc.apps
      ) nixlab.platformServices.services
    )
  );
  coreNames = map (e: e.name) core;
  providersMissing = lib.subtractLists coreNames expectedProviderNames;
  platformMissing = lib.subtractLists coreNames expectedPlatformNames;
in
{
  catalog-site = expect "catalog-site" [
    (is (runtimesWrong == [ ])
      "catalog.json's runtimes follow runtimesOf: ${toString (map (e: e.name) runtimesWrong)}"
    )
    (is (settingsMissing == [ ])
      "catalog.json's settings link targets a page in docs/apps/: ${
        toString (map (e: e.name) settingsMissing)
      }"
    )
    (is (guideMissing == [ ])
      "catalog.json's guide link targets a page in docs/: ${toString (map (e: e.name) guideMissing)}"
    )
    (is (kindWrong == [ ])
      "every entry's kind is \"app\" or \"core\": ${toString (map (e: e.name) kindWrong)}"
    )
    (is (tierWrong == [ ])
      "catalog.json's tier is \"popular\" or \"standard\" for every app: ${
        toString (map (e: e.name) tierWrong)
      }"
    )
    (is (apps != [ ] && core != [ ]) "catalog.json has both app and core entries")
    (is (coreTierWrong == [ ])
      "catalog.json's tier is \"core\" or \"standard\" for every provider/engine/stack card, null for a platform service's: ${
        toString (map (e: e.name) coreTierWrong)
      }"
    )
    (is (coreIncomplete == [ ])
      "every core entry has a title, description, homepage, icon, choice and a vars.nix enable line: ${
        toString (map (e: e.name) coreIncomplete)
      }"
    )
    (is (providersMissing == [ ])
      "every provider/engine/stack of every core contract is a core entry: ${toString providersMissing}"
    )
    (is (platformMissing == [ ])
      "every platform service with its own switch (and no provider of its own) is a core entry: ${toString platformMissing}"
    )
  ];
}
