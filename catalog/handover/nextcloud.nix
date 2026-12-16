# Nextcloud's own overrides (docs/catalog-entries.md): the chart's claim
# (no `persistence.existingClaim` of its own: nixlab makes the claim, the
# chart's values take it there), the owner its restored data is given to
# (www-data, uid 33, the official image's own user).
#
# move.enable = false: switching to the chart is a fresh install, not
# yet. The native side and the chart lay Nextcloud's files out
# differently (one volume, no local PostgreSQL or its dumps on the
# chart's side) and no conversion is written for it: carrying data
# across would need one. Until there is, a lab switching an existing
# native/NixOS-image Nextcloud (with data) to the chart is refused
# (docs/catalog-entries.md's move.enable = false), not started empty
# silently; apps.nextcloud.fresh = true says that's fine.
{
  claims.var-lib-nextcloud = "persistence.existingClaim";
  volumes.var-lib-nextcloud.owner.kubernetes = "33:33";
  move = {
    enable = false;
    reason = "its native and chart sides lay Nextcloud's files out differently (one volume, no local PostgreSQL or its dumps on the chart's side), and no conversion between them is written yet: switching to the chart is a fresh install (apps.nextcloud.fresh = true), not something nixlab carries your data across for";
  };
}
