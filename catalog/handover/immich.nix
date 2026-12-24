# Immich's own overrides (docs/catalog-entries.md): its chart's claim for
# its library (no way to create this volume itself: nixlab makes the
# claim, the chart's values take it at
# immich.persistence.library.existingClaim), and why a switch to or from
# its chart (opt-in, catalog/immich.nix meta.kubernetesOptIn) isn't
# carried yet. Native <-> its NixOS image (the default there) is: the
# same NixOS configuration, the same layout, either way.
{
  claims.var-lib-immich = "immich.persistence.library.existingClaim";
  # Its database (PostgreSQL with the VectorChord vector extension) is
  # local, natively and on the chart, at a different place each side
  # (nixpkgs' local server; nixlab's own Postgres pod, next to the
  # chart): carrying it would need dump/restore hooks like
  # catalog/nextcloud.nix's, not yet written. The library still has
  # paths on both sides (volumes.var-lib-immich), so it runs fresh on
  # either (apps.immich.fresh = true) while this stays false.
  move."native->chart" = {
    enable = false;
    reason = "its database (PostgreSQL with the VectorChord vector extension) is local, natively and on the chart, at a different place each side, and isn't carried across a runtime switch yet.";
  };
  move."chart->native" = {
    enable = false;
    reason = "its database (PostgreSQL with the VectorChord vector extension) is local, natively and on the chart, at a different place each side, and isn't carried across a runtime switch yet.";
  };
}
