# The catalog import contract, for Uptime Kuma (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own /app/data,
# imported into its native volume, then Uptime Kuma started on it - with
# its database, a plain file carried with it (catalog/uptime-kuma.nix's
# import.database = "sqlite", its own kuma.db).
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
    name = "uptime-kuma";
    volume = "app-data";
    # Its own database, made at its first start (the generated "admin"
    # account's password hashed into it).
    marker = "kuma.db";
    # Its own admin mark (adminStep): its setup page is never open to
    # whoever arrives first once this is there, carried along with the
    # rest of its data.
    check = { native, ... }: "[ -e ${native}/.nixlab-admin ]";
  }
