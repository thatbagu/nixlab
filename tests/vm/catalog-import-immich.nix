# The catalog import contract, for Immich (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own path (its
# library, /data, where its chart's own existingClaim takes it -
# cat.importOf's own default settings pick its chart as the Kubernetes
# side, kubernetesSide = "chart"), imported into its native volume, then
# Immich started on it. Its library only: its PostgreSQL (metadata it can
# rebuild, not catalog/nextcloud.nix's only copy of a user's files) stays
# untouched, in its own volume, var-lib-postgresql; catalog/immich.nix
# declares no import.database yet (no restore load path exists for it).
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
    name = "immich";
    volume = "var-lib-immich";
    # Its own marker, written under its library root at every start (the
    # same file catalog/immich.nix's own comment on owner.kubernetes
    # mentions: Immich reads it back to prove the directory is still
    # writable, "Failed to read (.../.immich): EACCES" otherwise).
    marker = ".immich";
    # Its admin account (made once, at its first start) is still there:
    # a second sign-up refuses, rather than making a fresh one.
    check =
      { base, ... }:
      ''curl -s -X POST "${base}/api/auth/admin-sign-up" -H 'Content-Type: application/json' -d '{"email":"x@x","name":"x","password":"x"}' | grep -q 'already has an admin' '';
  }
