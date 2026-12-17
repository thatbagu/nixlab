# nixlab routes [--json]: what nixlab status --offline prints (the routes
# table: tools/ops/routes-table.nix), kept under its old name so scripts keep
# working.
{
  pkgs,
  mkTool,
  appsData ? null,
  ...
}:

let
  table = import ./routes-table.nix { inherit pkgs appsData; };
in
mkTool {
  name = "routes";
  inherit (table) runtimeInputs;
  text = ''
    ${table.shell}
    echo "(nixlab routes is nixlab status --offline now: the same list.)" >&2
    routes_table "$@"
  '';
}
