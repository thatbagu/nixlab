# The catalog import contract, for Forgejo (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own /data,
# imported into its native volume, then Forgejo started on it - with its
# database, a plain file carried with it (catalog/forgejo.nix's
# import.database = "sqlite", its own data/forgejo.db).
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
    name = "forgejo";
    volume = "var-lib-forgejo";
    # Its own database, made at its first start (the "nixlab" admin
    # account's generated password, hashed into it).
    marker = "data/forgejo.db";
    # A real SQLite file, not an empty one left by a botched import.
    check = { native, ... }: "head -c 16 ${native}/data/forgejo.db | grep -q 'SQLite format 3'";
  }
