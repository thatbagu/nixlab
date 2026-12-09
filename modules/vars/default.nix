# vars.nix against its typed options (options.nix). mkNixlab uses `check` to
# refuse wrong types (with the option's name) and `warnings` to point out
# unknown settings,
# and passes `vars` on: the typed settings with their defaults, which is what
# the rest of nixlab reads, plus the settings your own modules add
# (mkFlake's extraVarsModules, e.g. options for your apps, read in apps/ as
# nixlab.vars.<name>). `vars._nixlab.derived` is what nixlab derives from
# them (derived.nix), which the modules read as `vars` or `derived`, and its
# `errors`: every mistake, wrong types and the checks across settings, at
# once.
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
  given = if typed then removeAttrs vars [ "_nixlab" ] else vars;
  # A setting set to null is left out: its default. Except in
  # apps.<name>.kubernetes and .native, override trees in another tool's
  # words (Helm values, webApp arguments, NixOS settings), where null means
  # something (a Helm value set to null removes the chart's default;
  # runAsUser = null drops the entry's): kept as you wrote them.
  overrideKeys = [
    "kubernetes"
    "native"
  ];
  overrideTrees = a: lib.filter (k: (a.${k} or null) != null) overrideKeys;
  input =
    withoutNulls given
    // lib.optionalAttrs (builtins.isAttrs (given.apps or null)) {
      apps = lib.mapAttrs (
        _: a: if builtins.isAttrs a then withoutNulls a // lib.getAttrs (overrideTrees a) a else a
      ) (lib.filterAttrs (_: a: a != null) given.apps);
    };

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
  options' = (evaluate { }).options;
  # Every setting, yours included (not what nixlab derives, nor the checks
  # and warnings: an `assertions` in vars.nix is a setting nixlab doesn't
  # have).
  declared = removeAttrs options' [
    "_module"
    "_nixlab"
    "assertions"
    "warnings"
  ];
  unknown = lib.subtractLists (lib.attrNames declared) (lib.attrNames input);
  evaluated =
    if strays == [ ] then
      evaluate (without (map (m: m.drop) refused) (removeAttrs input unknown))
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

  # vars.nix against the options' types, before the module evaluation: every
  # mistake is collected (and listed at once, with the checks across
  # settings), where the evaluation would stop at the first one. A refused
  # value is left out of the evaluation, so the rest still evaluates (and the
  # tools, which don't read it, still work): a setting with a default gets
  # it, one without is left out of `vars` too (`required`).
  #
  # Each finding: { path; message; } for a mistake, plus `drop` (the setting
  # to leave out), or { path; suggestion; } for a likely typo: a setting a
  # letter or two away from a declared one, inside a section (or a node, a
  # VPN user, ...), where settings no option declares are accepted (not every
  # setting is typed yet). Where they aren't (a VPN user, an app), one is a
  # mistake.
  showPath = lib.concatImapStrings (
    i: s:
    if builtins.isInt s then
      "[${toString s}]"
    else if i == 1 then
      s
    else
      ".${s}"
  );
  showValue =
    v:
    let
      s = lib.generators.toPretty { multiline = false; } v;
    in
    if lib.stringLength s > 60 then lib.substring 0 57 s + "..." else s;
  wrong =
    type: path: v:
    lib.optional (!type.check v) {
      inherit path;
      message = "${showPath path} = ${showValue v}: expected ${type.description}";
    };
  # A checker for a type: path -> value -> findings.
  inspect =
    type:
    let
      elem = inspect type.nestedTypes.elemType;
    in
    if type.name == "nullOr" then
      path: v: if v == null then [ ] else elem path v
    else if type.name == "listOf" then
      path: v:
      if builtins.isList v then
        lib.concatLists (lib.imap0 (i: elem (path ++ [ i ])) v)
      else
        wrong type path v
    else if type.name == "attrsOf" || type.name == "lazyAttrsOf" then
      path: v:
      if builtins.isAttrs v then
        lib.concatLists (lib.mapAttrsToList (n: elem (path ++ [ n ])) v)
      else
        wrong type path v
    else if type.name == "submodule" then
      let
        within = group true (removeAttrs (type.getSubOptions [ ]) [
          "_module"
          "_freeformOptions"
        ]) (type.nestedTypes.freeformType or null);
      in
      path: v: if builtins.isAttrs v then within path v else wrong type path v
    else
      wrong type;
  # Settings declared by `options` (a submodule's, or a group of them), and
  # the rest: by the freeform type, if there is one.
  group =
    isSubmodule: options: freeform:
    let
      checkers = lib.mapAttrs (
        _: o: if lib.isOption o then inspect o.type else group false o null
      ) options;
      free = if freeform == null then null else inspect freeform;
      names = lib.attrNames options;
      known = lib.filter (n: !(options.${n}.internal or false)) names;
      near = s: lib.filter (d: lib.strings.levenshteinAtMost 2 s d) known;
    in
    path: v:
    let
      undeclared = lib.subtractLists names (lib.attrNames v);
      # Left out (and in `vars` too, without a default): the innermost
      # setting, not one inside a list.
      settle =
        n: o: f:
        if f ? drop || !lib.all builtins.isString (path ++ [ n ]) then
          f
        else
          f
          // {
            drop = path ++ [ n ];
            required = lib.isOption o && !(o ? default);
          };
    in
    lib.concatMap (
      n:
      let
        o = options.${n};
      in
      if v ? ${n} then
        map (settle n o) (
          if lib.isOption o || builtins.isAttrs v.${n} then
            checkers.${n} (path ++ [ n ]) v.${n}
          else
            [
              {
                path = path ++ [ n ];
                message = "${showPath (path ++ [ n ])} = ${showValue v.${n}}: expected a set of settings";
              }
            ]
        )
      # Inside a submodule (its settings come only from vars.nix), a setting
      # without a default is missing.
      else if isSubmodule && lib.isOption o && !(o ? default) && !(o.internal or false) then
        [
          (settle n o {
            path = path ++ [ n ];
            message = "${showPath (path ++ [ n ])} is missing. ${o.description}";
          })
        ]
      else
        [ ]
    ) names
    ++ (
      if free != null then
        lib.concatMap (
          s:
          lib.optional (near s != [ ]) {
            path = path ++ [ s ];
            suggestion = path ++ [ (lib.head (near s)) ];
          }
        ) undeclared
        ++ free path (lib.getAttrs undeclared v)
      else
        map (
          s:
          let
            p = path ++ [ s ];
          in
          {
            path = p;
            message = "${showPath p} isn't a setting${
              lib.optionalString (near s != [ ]) ": did you mean ${showPath (path ++ [ (lib.head (near s)) ])}?"
            } (${showPath path} has ${lib.concatStringsSep ", " known})";
          }
          // lib.optionalAttrs (lib.all builtins.isString p) { drop = p; }
        ) undeclared
    );
  findings = group false declared null [ ] (removeAttrs input unknown);
  refused = lib.filter (f: f ? message) findings;
  typos = lib.filter (f: f ? suggestion) findings;

  # The settings at these paths left out.
  without =
    paths: v:
    lib.foldl' (
      acc: p:
      let
        n = lib.head p;
      in
      if builtins.length p == 1 then
        removeAttrs acc [ n ]
      else if builtins.isAttrs (acc.${n} or null) then
        acc // { ${n} = without [ (lib.tail p) ] acc.${n}; }
      else
        acc
    ) v paths;

  inherit (import ../../lib/attrs.nix { inherit lib; }) withoutNulls;
  # The settings alone: not what's derived from them, nor the checks. Those
  # refused without a default are left out (nothing to read there).
  settings = without (map (m: m.drop) (lib.filter (m: m.required or false) refused)) (
    removeAttrs evaluated.config [
      "_module"
      "_nixlab"
      "assertions"
      "warnings"
    ]
  );
  # Every mistake: the refused values, and the checks across settings
  # (derived.nix), here those that still evaluate with them left out, and
  # don't name one of them (they saw its default, not what you wrote).
  errors =
    let
      checks = evaluated.config.assertions;
      evaluates = builtins.tryEval (builtins.length checks);
      names = map (m: lib.escapeRegex (showPath m.drop)) (lib.filter (m: m ? drop) refused);
      namesRefused =
        message:
        builtins.match "(.*[^a-zA-Z0-9_.-])?(${lib.concatStringsSep "|" names})([^a-zA-Z0-9_-].*)?" message
        != null;
    in
    if refused == [ ] then
      evaluated.config._nixlab.derived.errors
    else
      map (m: m.message) refused
      ++ lib.optionals evaluates.success (
        lib.concatMap (
          c:
          let
            r = builtins.tryEval (if c.assertion then [ ] else builtins.seq c.message [ c.message ]);
          in
          if r.success then lib.filter (m: names == [ ] || !namesRefused m) r.value else [ ]
        ) checks
      );
  # apps.<name>.kubernetes and .native: their nulls kept, past withoutNulls
  # (above).
  keepOverrideNulls =
    v:
    v
    // lib.optionalAttrs (v ? apps) {
      apps = lib.mapAttrs (
        n: a: a // lib.getAttrs (lib.filter (k: a ? ${k}) overrideKeys) settings.apps.${n}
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
      let
        # (lib.strings.levenshtein: levenshteinAtMost misses a doubled
        # letter, "jelyfin" for "jellyfin".)
        near = lib.filter (d: lib.strings.levenshtein k d <= 2) (lib.attrNames declared);
      in
      "vars.nix: \"${k}\" isn't a nixlab setting (${
        if near != [ ] then "did you mean \"${lib.head near}\"?" else "a typo?"
      } See the Settings Reference, docs/options/). For settings of your own, declare an option in extraVarsModules."
    ) unknown
    ++ map (
      t:
      "vars.nix: \"${showPath t.path}\" isn't a nixlab setting: did you mean \"${showPath t.suggestion}\"? (It's ignored as it is.)"
    ) typos
    # Settings that work but likely don't do what you want (derived.nix).
    ++ map (w: "vars.nix: ${w}") evaluated.config.warnings
    # Where the core services run natively (gateway.node, ...): with
    # Kubernetes, k3s schedules them, so the settings are ignored (kept for
    # a lab that turns Kubernetes off).
    ++ lib.optionals (input.kubernetes.enable or true) (
      map
        (
          s:
          "vars.nix: ${s}.node only applies without Kubernetes (kubernetes.enable = false): with it, k3s schedules ${s} (the setting is ignored)"
        )
        (
          lib.filter (s: builtins.isAttrs (input.${s} or null) && (input.${s}.node or null) != null) [
            "gateway"
            "pihole"
            "vpn"
            "monitoring"
          ]
        )
    )
    # The template's placeholders, still there once there are nodes to install.
    ++ lib.optionals ((input.nodes or { }) != { }) (
      lib.optional (lib.hasInfix "REPLACE_WITH_YOUR_PUBLIC_KEY" (input.clusterSshKey or ""))
        "vars.nix: clusterSshKey is still the template's placeholder: put your SSH public key there (cat ~/.ssh/id_ed25519.pub), or you can't log in to the nodes (nixlab install refuses it)"
      ++
        lib.optional ((input.cloudflare.enable or true) && (input.domain or "") == "yourdomain.example.com")
          "vars.nix: domain is still the template's example, with Cloudflare on: use your domain on Cloudflare, or turn Cloudflare off (domain = \"home.arpa\" works without it)"
    );

  # Refuses a value of the wrong type (every one, by name), and forces
  # every setting through its type.
  check =
    x:
    if refused != [ ] then
      throw "vars.nix: ${lib.concatMapStrings (m: "\n  - ${m.message}") refused}"
    else
      builtins.deepSeq settings x;

  # What the rest of nixlab reads: every setting through its type, defaults
  # filled in (settings left null stay absent, so "is it set?" still means
  # what it did), plus settings no option declares, as you wrote them (apps
  # may read them). And what nixlab derives from them (derived.nix), with
  # every mistake (`errors`).
  vars =
    keepOverrideNulls (withoutNulls settings)
    // lib.getAttrs unknown input
    // {
      _nixlab = {
        typed = true;
        derived = evaluated.config._nixlab.derived // {
          inherit errors;
        };
      };
    };

  options = removeAttrs evaluated.options [ "_module" ];
}
