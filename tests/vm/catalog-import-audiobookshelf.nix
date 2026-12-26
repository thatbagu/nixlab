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
    # account's password hashed into it). Audiobookshelf runs ANALYZE on
    # it at every start (its own log says so), rewriting it slightly even
    # with nothing of its own data changed (found in CI): only its own
    # check below, not its hash, proves the same install came across.
    marker = "config/absdatabase.sqlite";
    hashStable = false;
    # Its root account (made once, at its first start) is still there:
    # "/init" refuses a second one (HTTP 500, not 200 - catalog/
    # audiobookshelf.nix's own adminStep relies on the same refusal),
    # rather than making a fresh one.
    check =
      { base, ... }:
      ''
        code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "${base}/init" -H 'Content-Type: application/json' -d '{"newRoot":{"username":"x","password":"x"}}')
        [ "$code" != 200 ]
      '';
  }
