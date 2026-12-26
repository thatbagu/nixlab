# The catalog import contract, for Navidrome (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own /data,
# imported into its native volume, then Navidrome started on it - no
# separate database to carry (catalog/navidrome.nix declares no
# import.database: its one file is carried with the volume, like any
# other).
{
  lib,
  pkgs,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
}:
(import ../generate/catalog-import.nix {
  inherit
    lib
    pkgs
    mkVmLab
    mkVmTest
    vmNode
    nativeSingle
    soloMaster
    ;
})
  {
    name = "navidrome";
    volume = "data";
    # Its own database file, made at its first start.
    marker = "navidrome.db";
    check = { native, ... }: "[ -s ${native}/navidrome.db ]";
  }
