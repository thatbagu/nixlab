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
}:

let
  nixlabLib = import ../lib { inherit lib handover interfaces; };
  cat = nixlabLib.catalog;
  catalog = cat.entries;
  inherit (nixlabLib.strings) mdCell;
  # Each setting links to its place in the Settings Reference
  # (docs/options/apps.md, modules/vars/doc.nix's anchors), one directory up
  # from docs/apps/: an entry's own setting by its real name, the settings
  # every app has by the literal "apps.<name>.<setting>" their anchor keeps.
  ownAnchor = n: setting: "../options/apps.html#apps.${n}.${setting}";
  commonAnchor = setting: "../options/apps.html#apps.<name>.${setting}";
  ownSettingRow =
    n: s: o:
    "| [`${s}`](${ownAnchor n s}) | ${mdCell o.type.description} | `${builtins.toJSON o.default}` | ${mdCell o.description} |";
  # The settings every catalog app has (modules/vars/options.nix), each
  # with this entry's own value: runtime's choices (runtimesOf), exposure's
  # default, and (only when it supports single sign-on) sso's. auth,
  # allowFrom, calls and vpnGroups are the same for every app (their
  # defaults don't depend on the entry), so they're not repeated here.
  commonSettingRow = setting: value: "| [`${setting}`](${commonAnchor setting}) | ${value} |";
  commonSettingRows =
    n:
    let
      m = catalog.${n}.meta;
    in
    [
      (commonSettingRow "runtime" (lib.concatStringsSep ", " (cat.runtimesOf catalog.${n})))
      (commonSettingRow "exposure" "default `\"${m.exposure or "lan"}\"`")
      (commonSettingRow "auth" "off by default")
    ]
    ++ lib.optional (m ? sso) (commonSettingRow "sso" "on by default")
    ++ [
      (commonSettingRow "allowFrom" "none by default")
      (commonSettingRow "calls" "none by default")
      (commonSettingRow "vpnGroups" "every VPN user by default")
    ];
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
      settings = catalog.${n}.settings or { };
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
      + lib.optionalString (settings != { }) ''

        ## Its own settings

        | Setting | Type | Default | Description |
        |---|---|---|---|
        ${lib.concatStringsSep "\n" (lib.mapAttrsToList (s: o: ownSettingRow n s o) settings)}
      ''
      + ''

        ## Settings every app has

        | Setting | For ${mdCell (m.title or n)} |
        |---|---|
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
