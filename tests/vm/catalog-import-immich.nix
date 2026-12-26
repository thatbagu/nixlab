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
    # Its own marker, written under its library root's own "upload"
    # folder (the same file catalog/immich.nix's own comment on
    # owner.kubernetes mentions: Immich writes one under each of its core
    # folders - upload, library, thumbs, encoded-video, profile, backups -
    # to prove each is still writable, "Failed to read (.../.immich):
    # EACCES" otherwise). Rewritten with fresh content at every start
    # (found in CI): only its own check below, not its hash, proves the
    # same install came across.
    marker = "upload/.immich";
    hashStable = false;
    # Its admin account (made once, at its first start) is still there:
    # a second sign-up refuses, rather than making a fresh one. Immich 4
    # (server/src/services/base.service.ts, requireSetupAvailable, gated in
    # front of the route itself now) renamed this refusal's message; v3's
    # was "The server already has an admin" (catalog/immich.nix's own
    # adminScript carries the same note).
    check =
      { base, ... }:
      ''curl -s -X POST "${base}/api/auth/admin-sign-up" -H 'Content-Type: application/json' -d '{"email":"x@x","name":"x","password":"x"}' | grep -q 'Admin setup is not available' '';
    # Its reverse-geocoding import (MapRepository.init, server/src/
    # repositories/map.repository.ts): on an empty database it drops
    # geodata_places' and naturalearth_countries' primary keys for a fast
    # bulk load, and only puts them back (then marks itself done, in
    # system_metadata) once the whole import finishes - well after health
    # already answers. Stopping any earlier interrupts it mid-import,
    # leaving both without a primary key; its own schema-drift check then
    # (rightly) flags that at the next start, which this test's own retry
    # window above never recovers from (found in CI).
    settled = _: "journalctl -u immich-server --no-pager | grep -qF 'Geodata import completed'";
  }
