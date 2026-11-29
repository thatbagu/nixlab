# A homelab repo's settings: vars.nix, vars.toml or vars.yaml (or vars.yml),
# the same settings in three formats (docs/configuration.md). mkFlake finds
# the one in `src` and reads it; the typed settings (modules/vars) check them
# all the same way. Only builtins here, plus pkgs to read YAML.
{ pkgs }:

let
  names = [
    "vars.nix"
    "vars.toml"
    "vars.yaml"
    "vars.yml"
  ];
  has = suffix: path: builtins.match ".*\\.${suffix}" (toString path) != null;
in
{
  # The settings file in src (relative). Exactly one may exist; with none,
  # vars.nix (reading it then says it's missing).
  find =
    src:
    let
      found = builtins.filter (f: builtins.pathExists (src + "/${f}")) names;
    in
    if found == [ ] then
      "vars.nix"
    else if builtins.length found > 1 then
      throw "nixlab: your repo has ${builtins.concatStringsSep " and " found}: keep one of them (they're the same settings in different formats)."
    else
      builtins.head found;

  # The settings in a file, by its extension. YAML: converted to JSON by yq
  # (YAML 1.2: yes, no, on and off stay strings).
  read =
    path:
    if has "toml" path then
      builtins.fromTOML (builtins.readFile path)
    else if has "ya?ml" path then
      builtins.fromJSON (
        builtins.readFile (
          pkgs.runCommand "vars.json" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
            yq -o json . ${path} > $out
          ''
        )
      )
    else
      import path;
}
