# Reads a Compose file into its `services`, interpolating Compose's
# variables ($VAR, ${VAR}, ${VAR:-default}, ...) from the app's env or a
# .env file next to the Compose file (there's no shell environment at
# build time). Used by lib/apps/compose-app/default.nix.
{
  lib,
  pkgs,
  common,
  file,
  env,
  name,
}:
let
  raw = lib.importJSON (
    pkgs.runCommand "compose-${name}.json" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
      yq -o json . ${file} > $out
    ''
  );
  fail = msg: throw "nixlab.composeApp ${name}: ${msg}";

  dotEnvFile = if builtins.isPath file then dirOf file + "/.env" else null;
  dotEnv =
    if dotEnvFile != null && builtins.pathExists dotEnvFile then
      lib.listToAttrs (
        lib.concatMap (
          line:
          let
            m = builtins.match "[ \t]*(export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(.*)" line;
            v = lib.elemAt m 2;
            quoted = builtins.match "(\"(.*)\"|'(.*)')[ \t]*" v;
            # Unquoted: up to a " #" comment, without the spaces around.
            bare = builtins.match "(.*[^ \t])?[ \t]*" (lib.head (builtins.split "[ \t]+#" v));
          in
          lib.optional (m != null) (
            lib.nameValuePair (lib.elemAt m 1) (
              if quoted != null then
                (if lib.elemAt quoted 1 != null then lib.elemAt quoted 1 else lib.elemAt quoted 2)
              else if lib.head bare == null then
                ""
              else
                lib.head bare
            )
          )
        ) (lib.splitString "\n" (builtins.readFile dotEnvFile))
      )
    else
      { };
  known = dotEnv // common.envValues env;

  # "$$" is a "$"; $VAR and ${VAR} its value; ${VAR:-default} (unset or
  # empty) and ${VAR-default} (unset) a default; ${VAR:?message} and
  # ${VAR?message} refuse; ${VAR:+other} and ${VAR+other} the other
  # value when it's set. A variable without a value or default is
  # refused, not left empty.
  interpolate =
    s:
    let
      unset =
        v:
        "variable ${v} in \"${s}\" isn't set: nixlab reads the app's env and ${
          if dotEnvFile == null then "a .env file next to the Compose file" else toString dotEnvFile
        } (there's no shell environment): set it there, or give it a default (\${${v}:-value})";
      braced =
        e:
        let
          m = builtins.match "([A-Za-z_][A-Za-z0-9_]*)((:?)([-?+])(.*))?" e;
          v = lib.head m;
          colon = lib.elemAt m 2 == ":";
          op = lib.elemAt m 3;
          word = lib.elemAt m 4;
          set = known ? ${v} && !(colon && known.${v} == "");
        in
        if m == null then
          fail "\"${s}\": \${${e}} isn't a variable (write a literal $ as $$)"
        else if lib.hasInfix "\${" e then
          fail "\"${s}\": a variable inside another's default isn't supported"
        else if op == null then
          known.${v} or (fail (unset v))
        else if op == "-" then
          (if set then known.${v} else interpolate word)
        else if op == "?" then
          (if set then known.${v} else fail "\"${s}\": ${v} isn't set: ${word}")
        else if set then
          interpolate word
        else
          "";
    in
    lib.concatMapStrings (
      p:
      if lib.isString p then
        p
      else if lib.head p == null then
        fail "\"${s}\": a $ that isn't a variable: write a literal $ as $$"
      else if lib.head p == "$" then
        "$"
      else if lib.elemAt p 1 != null then
        braced (lib.elemAt p 1)
      else
        known.${lib.elemAt p 2} or (fail (unset (lib.elemAt p 2)))
    ) (builtins.split "\\$(\\$|\\{([^}]*)}|([A-Za-z_][A-Za-z0-9_]*))?" s);
  interpolated =
    v:
    if lib.isString v then
      interpolate v
    else if lib.isList v then
      map interpolated v
    else if lib.isAttrs v then
      lib.mapAttrs (_: interpolated) v
    else
      v;
  compose = interpolated raw;
  services =
    compose.services
      or (throw "nixlab.composeApp ${name}: ${toString file} has no services: give file a Compose file (a top-level services: with the app's service)");
in
{
  inherit fail known services;
}
