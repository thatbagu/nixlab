# The catalog import contract, for Audiobookshelf (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own /data,
# imported into its native volume, then Audiobookshelf started on it -
# with its database, a plain file carried with it (catalog/
# audiobookshelf.nix's import.database = "sqlite", its own config/
# absdatabase.sqlite - checked against its own startup log in CI: the
# catalog entry's own comment had it under metadata/, wrong).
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
    name = "audiobookshelf";
    volume = "data";
    # Its own database, made at its first start (the generated "root"
    # account's password hashed into it).
    marker = "config/absdatabase.sqlite";
    # Its two directories (config and metadata), both under this one
    # volume (catalog/audiobookshelf.nix): carried along whole, not just
    # the database file the marker hashes.
    check = { native, ... }: "[ -d ${native}/config ] && [ -d ${native}/metadata ]";
  }
