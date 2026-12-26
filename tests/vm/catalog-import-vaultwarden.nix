# The catalog import contract, for Vaultwarden (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own /data,
# imported into its native volume, then Vaultwarden started on it - with a
# database (its own db.sqlite3, and its key, rsa_key.pem, both in that one
# volume), carried along with no load step of its own
# (catalog/vaultwarden.nix's import.database = "sqlite").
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
    name = "vaultwarden";
    volume = "data";
    # Its own key, made at its first start: Vaultwarden keeps it (never
    # regenerates one that's already there), so the same hash after the
    # import proves the same data came across, not a fresh install's.
    marker = "rsa_key.pem";
    check = { base, ... }: ''curl -s ${base}/admin | grep -q "admin panel is disabled"'';
  }
