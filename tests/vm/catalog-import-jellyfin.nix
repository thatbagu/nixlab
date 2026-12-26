# The catalog import contract, for Jellyfin (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own path,
# imported into its native volume, then Jellyfin started on it - proving
# var-lib-jellyfin's own mapping (its official image's /config; lscr.io/
# linuxserver/jellyfin's and ghcr.io/hotio/jellyfin's own /config/data,
# fixed in catalog/jellyfin.nix after checking both images' own s6-overlay
# defaults: JELLYFIN_DATA_DIR one level deeper than their /config itself,
# unlike the official image's).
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
    name = "jellyfin";
    volume = "var-lib-jellyfin";
    # Its own user database, made at its first start (its wizard, driven
    # by catalog/jellyfin.nix's adminStep): the generated admin account's
    # password hashed into it. Under its own "data" folder, nested under
    # its data directory (its ApplicationPaths.DataPath) the same way on
    # every side, native included - confirmed by its own preflight check,
    # TestDataDirectorySize, naming var-lib-jellyfin/data in CI.
    marker = "data/jellyfin.db";
    # Its own admin mark (adminStep): its wizard is never redone once this
    # is there, carried along with the rest of its data.
    check = { native, ... }: "[ -e ${native}/.nixlab-admin ]";
  }
