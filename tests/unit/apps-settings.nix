# docs/apps/<name>.md (catalog/_apps-page.nix) lists every setting an app
# has: the common ones (modules/vars/options.nix's appOptions) that apply
# to it - decided the same way catalog/_apps-page.nix decides it, from the
# same data (meta.sso, the catalog's own Runs column cat.kinds, whether it
# has a NixOS form at all) - and its own (catalog/<name>.nix's `settings`).
# Catches a setting silently missing from the page itself, not just the
# page and the generator disagreeing (tests/unit/docs.nix's apps-docs).
{
  lib,
  pkgs,
  expect,
  is,
  baseVars,
  typedVars,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  # options-model.nix (below) evaluates options.nix, whose aspects' enums
  # (dns.provider, sso.provider, gitops.engine, network.stack) read
  # nixlab.core directly, the same object mkNixlab gives
  # (lib/build/mk-nixlab.nix), not nixlab.interfaces.
  nixlab =
    (import ../../lib {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    })
    // {
      inherit (nixlabDeps) core;
    };
  cat = nixlab.catalog;
  catalog = cat.entries;
  model = import ../../modules/vars/options-model.nix { inherit pkgs nixlab; };

  # The settings every app has, besides those with settings of their own
  # (none today; kept generic for one that ever has some).
  commonOptions = lib.filter (
    o: lib.hasPrefix "apps.<name>." o.name && !model.hasSettings o
  ) model.docs;
  # Whether a common setting applies to this entry: catalog/_apps-page.nix's
  # own rule, read from the same data.
  appliesTo =
    n: o:
    let
      e = catalog.${n};
      kind = cat.kinds.${n};
      short = lib.removePrefix "apps.<name>." o.name;
    in
    if short == "sso" then
      e.meta ? sso
    else if short == "nixosImage" then
      kind == "nixos-image"
    else if short == "kubernetes" then
      lib.elem kind [
        "chart"
        "image"
      ]
    else if short == "native" then
      e ? native
    else
      true;
  # This entry's own settings, every leaf (nested ones grouped under their
  # parent, the same as commonOptions).
  ownOptionsOf =
    n: lib.filter (o: lib.hasPrefix "apps.${n}." o.name && !model.hasSettings o) model.docs;

  pageOf = n: builtins.readFile "${../../docs/apps}/${n}.md";
  missingOn =
    n:
    let
      page = pageOf n;
      wanted = lib.filter (appliesTo n) commonOptions ++ ownOptionsOf n;
    in
    lib.filter (o: !lib.hasInfix o.name page) wanted;
  missing = lib.filterAttrs (_: ms: ms != [ ]) (lib.genAttrs (lib.attrNames catalog) missingOn);

  # forgejo has its own meta.sso: leaving apps.forgejo.sso null, with
  # sso.enable and Kubernetes (the lab's defaults), turns it on - a pure
  # eval of modules/apps/catalog.nix (the module itself), not a render.
  ssoApp = "forgejo";
  ssoOverrides = {
    apps.${ssoApp}.enable = true;
    sso.enable = true;
  };
  ssoSettings =
    (lib.findFirst (a: a.name == ssoApp) null
      (import ../../modules/apps/catalog.nix {
        inherit lib;
        userVars = typedVars (lib.recursiveUpdate baseVars ssoOverrides);
      }).kubernetesApps
    ).settings;
  # apps.<name>.sso is only in the module's settings once ssoOn says yes
  # (modules/apps/catalog.nix's settingsOf): with it null, that's
  # lib.defaultTo cat.commonDefaults.sso, the same constant
  # catalog/_apps-page.nix's effectiveOf reads for the page's row.
  moduleResolvesSsoTo = ssoSettings ? sso;
in
{
  apps-settings = expect "apps-settings" [
    (is (missing == { })
      "docs/apps/<name>.md is missing settings catalog/_apps-page.nix should list: ${
        toString (lib.mapAttrsToList (n: ms: "${n}: ${toString (map (o: o.name) ms)}") missing)
      }"
    )
    (is (cat.commonDefaults.sso == moduleResolvesSsoTo)
      "the sso resolver (lib/apps/common-defaults.nix, through cat.commonDefaults) returns the same value modules/apps/catalog.nix's own config evaluates apps.${ssoApp}.sso (left null) to"
    )
    (is (lib.hasInfix "(this app: `${lib.boolToString moduleResolvesSsoTo}`)" (pageOf ssoApp)) "docs/apps/${ssoApp}.md's sso row shows the resolved value next to its declared default")
  ];
}
