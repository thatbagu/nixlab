# nix run .#check -- affected|coverage: what lib.testIndex says a change
# affects, and how well it's covered (tools/dev/check.sh).
#
#   nix run .#check -- affected [<base-ref>] [--build] [--json]
#                            which definitions a change (against
#                            <base-ref>, default origin/main) affects, by
#                            its files and its pins; --build builds their
#                            cheap checks, one at a time (never vm-*)
#   nix run .#check -- coverage [--json]
#                            lib.testCoverage as a table (definitions with
#                            no checks and no tests.skip reason first);
#                            non-zero exit if there are any
#
# Nixlab's own repository only (lib.testIndex is nixlab's; a homelab repo
# has no catalog of its own definitions to map against yet).
{
  pkgs,
  mkTool,
  ...
}:

let
  # Given the index, the changed files and the changed pins (each already
  # read as JSON text), the affected definitions (lib/affected.nix).
  affectedTool = pkgs.writeText "affected.nix" ''
    { indexJson, filesJson, pinsJson }:
    let
      lib = import ${pkgs.path}/lib;
      affected = import ${../../lib/tests/affected.nix} { inherit lib; };
    in
    affected.affected {
      index = builtins.fromJSON indexJson;
      files = builtins.fromJSON filesJson;
      pins = builtins.fromJSON pinsJson;
    }
  '';
in
mkTool {
  name = "check";
  runtimeInputs = with pkgs; [
    nix
    git
    jq
    util-linux
    coreutils
  ];
  text = builtins.replaceStrings [ "@affectedTool@" ] [ "${affectedTool}" ] (
    builtins.readFile ./check.sh
  );
}
