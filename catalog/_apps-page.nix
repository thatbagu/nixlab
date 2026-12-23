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
  # A setting's row: its name under `prefix` (so an entry's own
  # `kubernetes.*`, were one ever nested, groups under its parent the same
  # way), its type and description as the Settings Reference shows them,
  # and its default - this app's own (`default`) when its default depends
  # on the app, else the option's own (rendered exactly as doc.nix renders
  # it: never re-derived by hand).
  settingRow =
    prefix: default: o:
    let
      d = if default != null then default else value o.default;
    in
    "| [`${lib.removePrefix prefix o.name}`](${settingAnchor o}) | ${oneLine o.type} | ${
      lib.optionalString (d != null) "`${oneLineCode d}`"
    } | ${oneLine o.description} |";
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
  # This entry's own value for a common setting whose default depends on
  # it, read the same way the modules that resolve it do: runtime's
  # choices from cat.runtimesOf (as the catalog page's own Runs column
  # does), exposure's from the entry's meta.exposure (modules/apps/
  # catalog.nix's contractOf: `app.exposure or e.meta.exposure or null`, an
  # app's own `app.exposure` left out here since there's no lab). Every
  # other common setting's default doesn't depend on the entry, so its own
  # (the Settings Reference's) default is shown instead (settingRow).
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
  commonSettingRows =
    n: map (o: settingRow "apps.<name>." (ownValueOf n o) o) (lib.filter (appliesTo n) commonOptions);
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

        [Homepage](${m.homepage}).

        ```nix
        apps.${n}.enable = true;
        ```
      ''
      + gettingStarted n
      + lib.optionalString (ownOptions != [ ]) ''

        ## Its own settings

        | Setting | Type | Default | Description |
        |---|---|---|---|
        ${lib.concatStringsSep "\n" (map (settingRow "apps.${n}." null) ownOptions)}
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
