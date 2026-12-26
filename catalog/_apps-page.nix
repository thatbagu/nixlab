# docs/apps/<name>.md, one page per catalog entry, generated from the
# entry itself (its own meta, settings, docs and data): everything about one
# app in one place (tests/unit/docs.nix builds docs/apps/, checked against
# the pages here with `diff -ru`).
{
  pkgs,
  lib,
  # modules/apps/handover and modules/interfaces.nix (lib/ no longer
  # reaches into modules/ itself): given by the caller (tests/labs.nix and
  # flake.nix's packages.apps-doc), which is free to import modules/
  # directly.
  handover,
  interfaces,
  # modules/vars/options-model.nix's model (the typed settings' option
  # tree, and how the Settings Reference renders one): given by the
  # caller too, built with the same handover and interfaces, so its
  # catalog matches this file's own (lib/ reaches into modules/vars/
  # itself for it; this file doesn't).
  optionsModel,
}:

let
  nixlabLib = import ../lib { inherit lib handover interfaces; };
  cat = nixlabLib.catalog;
  catalog = cat.entries;
  inherit (nixlabLib.strings) mdCell;
  # Every apps.<name>.<setting> and apps.<realName>.<setting> is one of
  # optionsModel's doc entries already (the catalog's real entries are in
  # nixlabCatalog, options.nix's apps.<name> freeformType gives the
  # generic ones), rendered exactly the way the Settings Reference renders
  # it: never re-derived by hand.
  inherit (optionsModel)
    docs
    value
    oneLine
    oneLineCode
    hasSettings
    ;
  # Where a setting's own place in the Settings Reference is, one
  # directory up from docs/apps/ (on its own line, so no literal "../"
  # sits next to an interpolation across lines: tests/unit/repo.nix's
  # no-cross-imports scans for that pattern too, as a relative Nix import).
  settingAnchor = o: "../options/apps.html#${o.name}";
  # Where "Catalog tiers" (docs/catalog-entries.md) is, one directory up
  # from docs/apps/ (its own line, like settingAnchor's, so the template
  # below only ever interpolates it, never writes "../" itself).
  tierGuide = "../catalog-entries.html#catalog-tiers";
  # A setting's row: its name under `prefix` (so an entry's own
  # `kubernetes.*`, were one ever nested, groups under its parent the same
  # way), its type and description as the Settings Reference shows them,
  # and its default - this app's own (`default`) when its default depends
  # on the app, else the option's own (rendered exactly as doc.nix renders
  # it: never re-derived by hand). `effective`, when given (ownValueOf
  # doesn't replace the declared default for this setting): this app's own
  # value for a declared default of null, shown next to it, not instead of
  # it (effectiveOf).
  settingRow =
    prefix: default: effective: o:
    let
      d = if default != null then default else value o.default;
      e = if effective != null then value effective else null;
    in
    "| [`${lib.removePrefix prefix o.name}`](${settingAnchor o}) | ${oneLine o.type} | ${
      lib.optionalString (d != null) "`${oneLineCode d}`"
    }${lib.optionalString (e != null) " (this app: `${oneLineCode e}`)"} | ${oneLine o.description} |";
  # The settings every catalog app has (modules/vars/options.nix's
  # appOptions, documented once under the freeform "apps.<name>" the Settings
  # Reference gives it): every leaf of them (a nested one, were one ever
  # added, is grouped under its parent by name already).
  commonOptions = lib.filter (o: lib.hasPrefix "apps.<name>." o.name && !hasSettings o) docs;
  # Whether a common setting applies to this entry, read from the same data
  # its own module reads to decide that (never by the entry's name):
  # single sign-on only for an entry with its own meta.sso (modules/apps/
  # catalog.nix's ssoOn), a NixOS image only for one without a Kubernetes
  # side of its own, apps.<name>.kubernetes only for one with one (both the
  # catalog's own Runs column, cat.kinds), apps.<name>.native only for one
  # with a NixOS form at all.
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
  # This entry's own value for a common setting whose declared default
  # doesn't say which runtime or exposure it means (so showing it next to
  # a bare `null`, as effectiveOf does for the settings below, would say
  # nothing useful): runtime's choices from cat.runtimesOf (as the catalog
  # page's own Runs column does), exposure's from the entry's meta.exposure
  # (modules/apps/catalog.nix's contractOf: `app.exposure or e.meta.exposure
  # or null`, an app's own `app.exposure` left out here since there's no
  # lab). Replaces the declared default outright (settingRow); every other
  # common setting's declared default is null for every app, so it's shown
  # as well (effectiveOf, next to it).
  ownValueOf =
    n: o:
    let
      e = catalog.${n};
      short = lib.removePrefix "apps.<name>." o.name;
    in
    if short == "runtime" then
      lib.concatStringsSep ", " (cat.runtimesOf e)
    else if short == "exposure" then
      value (e.meta.exposure or null)
    else
      null;
  # This entry's own value for a common setting whose declared default is
  # null for every app (host, sso, fresh, keepOldData, isolation), or only
  # for some (node): what the module that resolves it (modules/apps/
  # catalog.nix, lib/apps/isolation.nix) uses for an app like this one,
  # read from the same lib/apps/common-defaults.nix they do (cat.
  # commonDefaults), so this can never disagree with them. Shown next to
  # the declared default (settingRow), never instead of it - unlike
  # ownValueOf's runtime and exposure, whose own rows show no default at
  # all to begin with.
  effectiveOf =
    n: o:
    let
      e = catalog.${n};
      cd = cat.commonDefaults;
      short = lib.removePrefix "apps.<name>." o.name;
    in
    if short == "host" then
      cd.hostOf n "<domain>"
    else if short == "sso" then
      cd.sso
    else if short == "node" then
      cd.nodeOf e "the first master"
    else if short == "fresh" then
      cd.fresh
    else if short == "keepOldData" then
      cd.keepOldData
    else if short == "isolation" then
      cd.isolation
    else
      null;
  commonSettingRows =
    n:
    map (o: settingRow "apps.<name>." (ownValueOf n o) (effectiveOf n o) o) (
      lib.filter (appliesTo n) commonOptions
    );
  # An entry's own prose (catalog/docs/<name>.nix, merged into meta.docs by
  # lib/catalog.nix): intro, firstSteps (numbered), notes and upgrade
  # (bulleted), data, each left out when the entry has none.
  entryDocs = n: catalog.${n}.meta.docs or { };
  gettingStarted =
    n:
    let
      d = entryDocs n;
      parts =
        lib.optional (d ? intro) d.intro
        ++ lib.optional ((d.firstSteps or [ ]) != [ ]) (
          lib.concatImapStringsSep "\n" (i: s: "${toString i}. ${s}") d.firstSteps
        )
        ++ lib.optional ((d.notes or [ ]) != [ ]) (lib.concatMapStringsSep "\n" (s: "- ${s}") d.notes)
        ++ lib.optional ((d.upgrade or [ ]) != [ ]) (
          lib.concatMapStringsSep "\n" (u: "- since ${u.since}: ${u.text}") d.upgrade
        )
        ++ lib.optional (d ? data) d.data;
    in
    lib.optionalString (parts != [ ]) ''

      ## Getting started

      ${lib.concatStringsSep "\n\n" parts}
    '';
  # Data and switching (lib/catalog.nix dataAndSwitching): this entry's
  # volumes, the same shape docs/catalog.md's "Data and switching" table
  # reads (its size and whether it's backed up).
  data = cat.dataAndSwitching;
  # Moving your data in (cat.importOf, lib/catalog/import.nix): the images
  # nixlab recognizes already (its own pin, then its declared
  # alternatives), each with where its own layout maps onto this entry's
  # volumes; its database, when it's a server and not a plain file (its
  # existing load path carries it the same way a runtime switch would);
  # and, once the data is in place, its own `after` step.
  movingDataIn =
    n:
    let
      imp = cat.importOf n;
      rows = lib.concatMap (
        im: map (v: "| `${im.ref}` | `${v}` | `${im.paths.${v}}` |") (lib.attrNames im.paths)
      ) imp.images;
      dbLine =
        if imp.database == null then
          null
        else if imp.database.engine == "sqlite" then
          "Its database is a SQLite file in that volume: carried with it, no separate step."
        else
          "Its database is a server (${imp.database.engine}), not a plain file: loaded the same way its own runtime switch would (its existing load path).";
      afterOf = h: if h == null || builtins.isString h then h else h.native or h.kubernetes or null;
      afterLine = afterOf imp.after;
    in
    lib.optionalString (rows != [ ]) ''

      ## Moving your data in

      nixlab recognizes these images' own layout:

      | Image | Volume | Path |
      |---|---|---|
      ${lib.concatStringsSep "\n" rows}
    ''
    + lib.optionalString (dbLine != null) ''

      ${dbLine}
    ''
    + lib.optionalString (afterLine != null) ''

      Once the data is in place: `${afterLine}`.
    '';
  appPage =
    n:
    let
      m = catalog.${n}.meta;
      # This entry's own settings (catalog/<name>.nix's `settings`), every
      # leaf of them (nested ones grouped under their parent by name, the
      # same as commonOptions): the Settings Reference's own doc entries
      # under apps.${n}., so their type, description and default are its.
      ownOptions = lib.filter (o: lib.hasPrefix "apps.${n}." o.name && !hasSettings o) docs;
      vols = (data.${n} or { }).volumes or { };
      # Its own extra page, if it has one, one directory up from docs/apps/
      # (written here, not in the page below, so no literal "../" sits next
      # to an interpolation: tests/unit/repo.nix's no-cross-imports scans
      # for that pattern too, as a relative Nix import).
      guidePath = if m ? guide then "../" + lib.removePrefix "./" m.guide else null;
    in
    pkgs.writeText "${n}.md" (
      ''
        <!-- Generated from catalog/${n}.nix by catalog/_apps-page.nix: don't edit
             by hand. Regenerate: nix run .#fix -->
        <a id="app-${n}"></a>
        # ${mdCell (m.title or n)}

        ${mdCell m.description}

        [Homepage](${m.homepage}). Tier: **${m.tier}** ([what that means](${tierGuide})).

        ```nix
        apps.${n}.enable = true;
        ```
      ''
      + gettingStarted n
      + lib.optionalString (ownOptions != [ ]) ''

        ## Its own settings

        | Setting | Type | Default | Description |
        |---|---|---|---|
        ${lib.concatStringsSep "\n" (map (settingRow "apps.${n}." null null) ownOptions)}
      ''
      + ''

        ## Settings every app has

        | Setting | Type | Default | Description |
        |---|---|---|---|
        ${lib.concatStringsSep "\n" (commonSettingRows n)}
      ''
      + lib.optionalString (vols != { }) ''

        ## Its data

        | Volume | Size | Backed up |
        |---|---|---|
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (v: x: "| `${v}` | `${x.size}` | ${if x.backup then "yes" else "no"} |") vols
        )}
      ''
      + movingDataIn n
      + lib.optionalString (guidePath != null) ''

        ## More

        See [the ${mdCell (m.title or n)} guide](${guidePath}) for more.
      ''
    );
in
pkgs.runCommand "apps" { } ''
  mkdir $out
  ${lib.concatMapStrings (n: "cp ${appPage n} $out/${n}.md\n") (lib.attrNames catalog)}
''
