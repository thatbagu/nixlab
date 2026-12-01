# What nixlab derives from the settings (modules/vars/derived.nix), for every
# test lab, against the snapshot in tests/snapshots/derived/: a change to a
# derived value shows up as a diff in review, not only in a render.
{
  labs,
  lib,
  pkgs,
}:

let
  # The derived values as plain data: functions (vars.exposure.of, ...) and
  # derivations are only named; their results are tested where they're used.
  plain =
    v:
    if builtins.isFunction v then
      "<function>"
    else if lib.isDerivation v then
      "<derivation>"
    else if builtins.isAttrs v then
      lib.mapAttrs (_: plain) v
    else if builtins.isList v then
      map plain v
    else
      v;
  generated = pkgs.runCommand "derived-snapshot" { nativeBuildInputs = [ pkgs.jq ]; } (
    ''
      mkdir $out
    ''
    + lib.concatMapStrings (name: ''
      jq -S . ${
        pkgs.writeText "${name}.json" (builtins.toJSON (plain labs.${name}.vars._nixlab.derived))
      } > $out/${name}.json
    '') (lib.attrNames labs)
  );
  regenerate = "rm -r tests/snapshots/derived && cp -r \"$(nix build --print-out-paths .#checks.x86_64-linux.derived-snapshot.generated)\" tests/snapshots/derived && chmod -R u+w tests/snapshots/derived";
in
{
  # Every test lab's derived values match the snapshot. After a change you
  # meant, regenerate it (the failure prints the command) and commit the diff.
  derived-snapshot = pkgs.runCommand "test-derived-snapshot" { passthru = { inherit generated; }; } ''
    diff -ru ${../snapshots/derived} ${generated} \
      || { echo "tests/snapshots/derived/ is out of date. If the change is meant: ${
        lib.escape [ "\"" "$" ] regenerate
      }"; exit 1; }
    touch $out
  '';
}
