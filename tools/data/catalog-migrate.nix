# catalog/*.nix and catalog/<name>/default.nix entries of your own written
# before v0.35.0's `volumes` (docs/catalog-entries.md): native.state,
# native.noBackup and stateMap, read from the file's text only (never
# evaluated: your entry may need `lib`, `images`, or anything else the
# catalog passes). `nixlab doctor` calls `migrate` on each file it finds and
# lists what it reports; `doctor --fix` writes `newText` back (then runs
# nixfmt and re-parses, keeping the rewrite only if that holds) and prints
# `reason` for the rest.
#
# What it rewrites: an entry with exactly one volume, written literally
# (not built by a function) as `state = { "<path>" = "<size>"; };`, with at
# most one `stateMap` entry and one `noBackup` entry, each for that same
# path, and no `migrate` of its own (that needs catalog/handover/<name>.nix
# by hand). Anything else - more than one volume, `state` built as a
# function of `app`, `stateMap`/`noBackup` used for something besides
# naming that one path - it leaves alone and reports instead, so it never
# guesses at code it can't read with confidence.
#
# No `lib`: `nixlab doctor` calls this straight from the Nix it ships
# (`nix-instantiate --eval --argstr file <path> -A result
# ${./catalog-migrate.nix}`), with nothing of nixpkgs' guaranteed to be on
# NIX_PATH there. `file`, when given, is `migrate` on its contents, as
# `result`.
{
  file ? null,
}:

let
  inherit (builtins)
    elemAt
    length
    split
    match
    filter
    concatStringsSep
    replaceStrings
    ;

  # How many times the bare identifier `word` appears in `text` (not inside
  # a longer identifier).
  count =
    word: text:
    let
      m = match "(.*[^A-Za-z_])?${word}([^A-Za-z_].*)?" text;
    in
    if m == null then
      0
    else
      let
        pre = if elemAt m 0 == null then "" else elemAt m 0;
        post = if elemAt m 1 == null then "" else elemAt m 1;
      in
      # The matched word is dropped (not kept as a boundary character
      # itself), so a run of several adjacent words is still counted right.
      1 + count word (pre + "\x01" + post);

  # `pattern`'s one match (its capture groups) in `text`, when it matches
  # exactly once; null when it doesn't match, or matches more than once
  # (ambiguous: left for a human).
  matchOnce =
    pattern: text:
    let
      parts = split pattern text;
    in
    if length parts == 3 then elemAt parts 1 else null;

  # `text` with `pattern`'s one match removed, when it has exactly one;
  # `text` unchanged otherwise.
  removeOnce =
    pattern: text:
    let
      parts = split pattern text;
    in
    if length parts == 3 then elemAt parts 0 + elemAt parts 2 else text;

  # Whether `pattern` matches anywhere in `text` (once is enough).
  occurs = pattern: text: length (split pattern text) > 1;

  # Space, tab or a real newline (`\n` in a regex isn't an escape this
  # engine accepts, so a literal one, matched here through the bracket
  # expression, is the only way to reach across a line). Nor are `\}` and
  # `\]`: unescaped (POSIX leaves a lone `}` or `]` literal outside an
  # interval or bracket expression), only `\{` and `\[` need it.
  ws = "[ \t\n]*";
  nl = "\n";
  # native.state, written literally with one volume, on one line or
  # several.
  stateRe = ''state${ws}=${ws}\{${ws}"([^"]*)"${ws}=${ws}"([^"]*)"${ws};${ws}};'';
  # stateMap, either as one dotted assignment or a one-entry block.
  stateMapDotRe = ''stateMap\.${ws}"([^"]*)"${ws}=${ws}"([^"]*)"${ws};'';
  stateMapBlockRe = ''stateMap${ws}=${ws}\{${ws}"([^"]*)"${ws}=${ws}"([^"]*)"${ws};${ws}};'';
  # noBackup, written as the one path it names.
  noBackupRe = ''noBackup${ws}=${ws}\[${ws}"([^"]*)"${ws}];'';
  # `state` or `migrate` assigned to anything (a literal volume, or
  # `app: { ... }`, or a set of shell steps): a real use, not just the word
  # in a comment or another name (`stateDir`, `stateVersion`, "migrate
  # later").
  stateAssignRe = "[^A-Za-z_]state${ws}=";
  migrateAssignRe = "[^A-Za-z_]migrate${ws}=";
  inheritRe = name: "${nl}[ \t]*inherit ${name};[ \t]*${nl}";

  upper = [
    "A"
    "B"
    "C"
    "D"
    "E"
    "F"
    "G"
    "H"
    "I"
    "J"
    "K"
    "L"
    "M"
    "N"
    "O"
    "P"
    "Q"
    "R"
    "S"
    "T"
    "U"
    "V"
    "W"
    "X"
    "Y"
    "Z"
  ];
  low = [
    "a"
    "b"
    "c"
    "d"
    "e"
    "f"
    "g"
    "h"
    "i"
    "j"
    "k"
    "l"
    "m"
    "n"
    "o"
    "p"
    "q"
    "r"
    "s"
    "t"
    "u"
    "v"
    "w"
    "x"
    "y"
    "z"
  ];
  lower = replaceStrings upper low;
  # The volume's name: its native path, as the claim it already had (its
  # repository too) names it (lib/names.nix pathName) - so the rewrite
  # never renames a claim or repository an app already has.
  pathName =
    path: concatStringsSep "-" (filter (s: s != "" && builtins.isString s) (split "/" (lower path)));
in
rec {
  inherit count matchOnce removeOnce;

  # The file's text, as doctor reports and rewrites it.
  migrate =
    text:
    let
      stateMatch = matchOnce stateRe text;
      stateMapDot = matchOnce stateMapDotRe text;
      stateMapBlock = matchOnce stateMapBlockRe text;
      stateMapMatch = if stateMapDot != null then stateMapDot else stateMapBlock;
      noBackupMatch = matchOnce noBackupRe text;
      inheritStateMap = matchOnce (inheritRe "stateMap") text;
      inheritNoBackup = matchOnce (inheritRe "noBackup") text;

      detected =
        occurs stateAssignRe (" " + text)
        || count "stateMap" text > 0
        || count "noBackup" text > 0
        || occurs migrateAssignRe (" " + text);

      stateMapUses =
        (if stateMapMatch != null then 1 else 0) + (if inheritStateMap != null then 1 else 0);
      noBackupUses =
        (if noBackupMatch != null then 1 else 0) + (if inheritNoBackup != null then 1 else 0);

      nativePath = if stateMatch != null then elemAt stateMatch 0 else null;

      # Every use of each identifier is one we've matched above (nothing
      # left reading it, such as `parity` mapping a path through
      # `stateMap` itself, that a text rewrite can't follow), `migrate`
      # isn't used at all, and `stateMap`/`noBackup`, when present, name
      # the one path `state` has.
      safe =
        stateMatch != null
        && count "state" text == 1
        && count "stateMap" text == stateMapUses
        && count "noBackup" text == noBackupUses
        && count "migrate" text == 0
        && (stateMapMatch == null || elemAt stateMapMatch 0 == nativePath)
        && (noBackupMatch == null || elemAt noBackupMatch 0 == nativePath);

      size = if stateMatch != null then elemAt stateMatch 1 else null;
      kubePath = if stateMapMatch != null then elemAt stateMapMatch 1 else null;
      name = if nativePath != null then pathName nativePath else null;

      withoutOld = removeOnce (inheritRe "noBackup") (
        removeOnce (inheritRe "stateMap") (
          removeOnce noBackupRe (
            removeOnce (if stateMapDot != null then stateMapDotRe else stateMapBlockRe) (
              removeOnce stateRe text
            )
          )
        )
      );
      # Everything up to (not including) the file's last `}`, so the new
      # `volumes` attribute can go right before it, whatever indentation
      # the rest of the file ends up with (nixfmt sorts that out).
      body = match "(.*)}[ \t${nl}]*" withoutOld;

      volumesBlock =
        "\n  volumes.${name} = {\n"
        + "    size = \"${size}\";\n"
        + "    native = \"${nativePath}\";\n"
        + (if kubePath != null && kubePath != nativePath then "    kubernetes = \"${kubePath}\";\n" else "")
        + (if noBackupMatch != null then "    backup = false;\n" else "")
        + "  };\n";

      newText = if body == null then null else elemAt body 0 + volumesBlock + "}\n";
    in
    if !detected then
      {
        inherit detected;
        fixable = false;
      }
    else if safe && newText != null then
      {
        inherit detected;
        fixable = true;
        inherit newText name;
      }
    else
      {
        inherit detected;
        fixable = false;
        reason =
          if count "migrate" text > 0 then
            "its migrate steps need moving to catalog/handover/<name>.nix (convert) by hand: docs/catalog-entries.md"
          else if stateMatch == null then
            "its native.state isn't one literal volume (doctor --fix can't follow it): write volumes.<name> = { size; native; kubernetes ? native; backup ? true; } yourself: docs/catalog-entries.md"
          else
            "stateMap or noBackup are used for more than naming that one volume (doctor --fix can't follow it): write volumes.<name> = { size; native; kubernetes ? native; backup ? true; } yourself: docs/catalog-entries.md";
      };

  result = if file == null then null else migrate (builtins.readFile file);
}
