# The typed settings' option tree (options.nix), evaluated once: every
# visible setting as a doc entry (lib.optionAttrSetToDocList) and the small,
# generic helpers that render one's default the way nixpkgs' own docs
# machinery represents it (a literal default, or a `literalExpression`'s
# text). Shared by modules/vars/doc.nix (docs/options/) and
# catalog/_apps-page.nix (docs/apps/, "Settings every app has" and "Its own
# settings"), so an app's settings are rendered exactly the way the Settings
# Reference renders them: never re-derived by hand.
{
  pkgs,
  # The shared library (lib/), for nixlabCatalog and nixlab.strings.mdCell.
  nixlab,
}:

let
  inherit (pkgs) lib;
  options =
    removeAttrs
      (lib.evalModules {
        specialArgs = {
          inherit nixlab;
          nixlabCatalog = nixlab.catalog.entries;
        };
        modules = [ ./options.nix ];
      }).options
      [ "_module" ];

  docs = lib.filter (o: o.visible && !o.internal) (lib.optionAttrSetToDocList options);

  value =
    v:
    if v == null then
      null
    else if v ? _type && v._type == "literalExpression" then
      v.text
    else if v ? _type && v._type == "literalMD" then
      v.text
    else
      builtins.toJSON v;
in
{
  inherit options docs value;
  # Text on one line, its <placeholders> and `|` escaped (lib/helpers/
  # strings.nix's mdCell).
  oneLine = nixlab.strings.mdCell;
  oneLineCode = s: lib.replaceStrings [ "\n" ] [ " " ] s;
  # A setting with settings of its own (a submodule, directly or through
  # `null or (submodule ...)`): its children are their own doc entries, so
  # it's a heading, not a leaf row.
  hasSettings = o: lib.hasInfix "submodule" o.type;
}
