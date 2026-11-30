# vars.nix against its typed options (options.nix). mkNixlab uses `check` to
# report wrong types (with the option's name) and point out unknown settings,
# and passes `vars` on: the typed settings with their defaults, which is what
# the rest of nixlab reads, plus the settings your own modules add
# (mkFlake's extraVarsModules, e.g. options for your apps, read in apps/ as
# nixlab.vars.<name>). `vars._nixlab.derived` is what nixlab derives from
# them (derived.nix), which the modules read as `vars` (derive.nix), and its
# `errors`, the mistakes across settings.
{ lib }:
{
  vars,
  extraVarsModules ? [ ],
  # Your catalog entries (mkFlake's extraCatalog): their settings are typed
  # like nixlab's (apps.<name>, options.nix).
  extraCatalog ? null,
}:

let
  nixlabCatalog = (import ../../lib { inherit lib extraCatalog; }).catalog.entries;

  # Typed settings given again (mkTools with a lab's userVars) evaluate to
  # themselves: what they carry under _nixlab (what's derived from them,
  # marked typed) is no setting. A _nixlab in vars.nix is pointed out like
  # any setting nixlab doesn't have (and ignored).
  typed = vars._nixlab.typed or false;
  input = if typed then removeAttrs vars [ "_nixlab" ] else vars;

  # _file: a wrong type is reported as "In `vars.nix'", not an unknown file.
  evaluate =
    config:
    lib.evalModules {
      specialArgs = { inherit nixlabCatalog; };
      modules = [
        ./options.nix
        ./derived.nix
        {
          _file = "vars.nix";
          inherit config;
        }
      ]
      ++ extraVarsModules;
    };
  # Every setting, yours included (not what nixlab derives).
  known = lib.attrNames (
    removeAttrs (evaluate { }).options [
      "_module"
      "_nixlab"
    ]
  );
  unknown = lib.subtractLists known (lib.attrNames input);
  evaluated =
    if strays == [ ] then
      evaluate (removeAttrs input unknown)
    else
      throw "vars.nix: ${lib.concatStringsSep ", " strays}: ${
        lib.concatStringsSep ", " (lib.unique (map (s: lib.elemAt (lib.splitString "." s) 1) strays))
      } isn't in the catalog (nixlab's, or yours: extraCatalog), so it has no such setting. An entry of yours: give mkTools the same extraCatalog as mkNixlab (mkFlake does).";
  # Settings of an app the catalog doesn't have, beyond every app's (enable,
  # host, ...): its entry's own, for an entry the catalog wasn't given.
  strays =
    let
      common = lib.filter (n: !lib.hasPrefix "_" n) (
        lib.attrNames (options'.apps.type.getSubOptions [ ])._freeformOptions
      );
    in
    lib.concatLists (
      lib.mapAttrsToList (
        n: a:
        lib.optionals (!(nixlabCatalog ? ${n}) && builtins.isAttrs a) (
          map (k: "apps.${n}.${k}") (lib.subtractLists common (lib.attrNames a))
        )
      ) (input.apps or { })
    );
  # Inside a section (or a node), settings no option declares are accepted:
  # not every setting is typed yet. One a letter or two away from a declared
  # one is most likely a typo of it (monitoring.enabel).
  subOptions =
    o:
    if o ? type && o.type ? getSubOptions then
      # (Not the module system's own: _module, _freeformOptions.)
      lib.filter (n: !lib.hasPrefix "_" n) (lib.attrNames (o.type.getSubOptions [ ]))
    else
      [ ];
  options' = (evaluate { }).options;
  nodeOptions = lib.attrNames (removeAttrs (options'.nodes.type.getSubOptions [ ]) [ "_module" ]);
  nearMisses =
    path: declared: attrs:
    lib.concatMap (
      s:
      let
        near = builtins.filter (d: lib.strings.levenshteinAtMost 2 s d) declared;
      in
      if near == [ ] then
        [ ]
      else
        [
          {
            setting = "${path}.${s}";
            suggestion = "${path}.${builtins.head near}";
          }
        ]
    ) (lib.subtractLists declared (lib.attrNames attrs));
  typos =
    lib.concatLists (
      lib.mapAttrsToList (
        k: v:
        if k == "nodes" || !(options' ? ${k}) || !(builtins.isAttrs v) then
          [ ]
        else
          nearMisses k (subOptions options'.${k}) v
      ) input
    )
    ++ lib.concatLists (
      lib.mapAttrsToList (
        n: node: if builtins.isAttrs node then nearMisses "nodes.${n}" nodeOptions node else [ ]
      ) (input.nodes or { })
    );
  inherit (import ../../lib/attrs.nix { inherit lib; }) withoutNulls;
  # The settings alone: not what's derived from them, nor the checks.
  settings = removeAttrs evaluated.config [
    "_module"
    "_nixlab"
    "assertions"
  ];
  # apps.<name>.kubernetes and .native are override trees in another tool's
  # words (Helm values, webApp arguments, NixOS settings), where null means
  # something (a Helm value set to null removes the chart's default;
  # runAsUser = null drops the entry's): kept as you wrote them, nulls
  # included, past withoutNulls.
  keepOverrideNulls =
    v:
    v
    // lib.optionalAttrs (v ? apps) {
      apps = lib.mapAttrs (
        n: a:
        a
        // lib.getAttrs (lib.filter (k: a ? ${k}) [
          "kubernetes"
          "native"
        ]) settings.apps.${n}
      ) v.apps;
    };
in
{
  inherit evaluated unknown;

  # Settings vars.nix has that no option declares: kept (apps may read
  # them), but most likely a typo.
  warnings =
    map (
      k:
      "vars.nix: \"${k}\" isn't a nixlab setting (a typo? see the Settings Reference, docs/options/). For settings of your own, declare an option in extraVarsModules."
    ) unknown
    ++ map (
      t:
      "vars.nix: \"${t.setting}\" isn't a nixlab setting: did you mean \"${t.suggestion}\"? (It's ignored as it is.)"
    ) typos
    # The template's placeholders, still there once there are nodes to install.
    ++ lib.optionals ((input.nodes or { }) != { }) (
      lib.optional (lib.hasInfix "REPLACE_WITH_YOUR_PUBLIC_KEY" (input.clusterSshKey or ""))
        "vars.nix: clusterSshKey is still the template's placeholder: put your SSH public key there (cat ~/.ssh/id_ed25519.pub), or you can't log in to the nodes (nixlab install refuses it)"
      ++
        lib.optional ((input.cloudflare.enable or true) && (input.domain or "") == "yourdomain.example.com")
          "vars.nix: domain is still the template's example, with Cloudflare on: use your domain on Cloudflare, or turn Cloudflare off (domain = \"home.arpa\" works without it)"
    );

  # Forces every setting through its type.
  check = x: builtins.deepSeq settings x;

  # What the rest of nixlab reads: every setting through its type, defaults
  # filled in (settings left null stay absent, so "is it set?" still means
  # what it did), plus settings no option declares, as you wrote them (apps
  # may read them). And what nixlab derives from them (derived.nix).
  vars =
    keepOverrideNulls (withoutNulls settings)
    // lib.getAttrs unknown input
    // {
      _nixlab = {
        typed = true;
        inherit (evaluated.config._nixlab) derived;
      };
    };

  options = removeAttrs evaluated.options [ "_module" ];
}
