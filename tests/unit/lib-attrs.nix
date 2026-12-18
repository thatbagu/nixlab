# lib/attrs.nix: attribute sets.
{
  expect,
  is,
  lib,
  pkgs,
}:

let
  inherit (import ../../lib/helpers/attrs.nix { inherit lib; }) withoutNulls;
in
{
  lib-attrs =
    let
      drv = pkgs.emptyFile;
    in
    expect "lib-attrs" [
      (is (
        withoutNulls {
          a = null;
          b = {
            c = null;
            d = 1;
          };
          e = [
            {
              f = null;
              g = 2;
            }
            null
          ];
          h = false;
        } == {
          b.d = 1;
          e = [
            { g = 2; }
            null
          ];
          h = false;
        }
      ) "withoutNulls: null attributes go, at every depth and in lists (not list elements); false stays")
      (is ((withoutNulls { inherit drv; }).drv == drv) "withoutNulls: a derivation is kept as it is")
    ];
}
