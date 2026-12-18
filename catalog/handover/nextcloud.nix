# Nextcloud's own overrides (docs/catalog-entries.md): the chart's claim
# (no `persistence.existingClaim` of its own: nixlab makes the claim, the
# chart's values take it there), the owner its restored data is given to
# (www-data, uid 33, the official image's own user).
#
# move."native->chart" and back: not carried, yet. The native side and
# the chart lay Nextcloud's files out differently (one volume, no local
# PostgreSQL or its dumps on the chart's side) and no conversion is
# written for it: carrying data across would need one. Until there is, a
# lab switching an existing native/NixOS-image Nextcloud (with data) to
# the chart is refused (docs/catalog-entries.md's move), not started
# empty silently; apps.nextcloud.fresh = true says that's fine. Native
# and its NixOS image (native->nixos-image, and back) carry it: the same
# NixOS layout on both sides.
let
  reason = "its native and chart sides lay Nextcloud's files out differently (one volume, no local PostgreSQL or its dumps on the chart's side), and no conversion between them is written yet: switching to the chart is a fresh install (apps.nextcloud.fresh = true), not something nixlab carries your data across for";
in
{
  claims.var-lib-nextcloud = "persistence.existingClaim";
  volumes.var-lib-nextcloud.owner.kubernetes = "33:33";
  # Natively, the same reason as the chart's owner.kubernetes above: the
  # takeover's own auto-detection (lib/native-state.nix takeoverOwner,
  # which only looks at phpfpm-nextcloud, native.unit) doesn't give it a
  # usable owner to chown restored data to (found testing the runtime
  # switch: nextcloud-setup then refuses it, "config is not owned by user
  # 'nextcloud'").
  volumes.var-lib-nextcloud.owner.native = "nextcloud:nextcloud";
  # config/override.config.php is a symlink each side's own activation
  # (or nextcloud-setup) makes fresh, into that side's own store path:
  # carrying it across (restic's restore overwrites a file that exists in
  # both the snapshot and the target) replaces the side it reaches's
  # fresh symlink with the side it left's, dangling there (found testing
  # the runtime switch: every occ/php call then "FATAL: Could not open
  # the config file"). Left out of every snapshot, each side keeps its own.
  volumes.var-lib-nextcloud.exclude = [ "config/override.config.php" ];
  move = {
    "native->chart" = {
      enable = false;
      inherit reason;
    };
    "chart->native" = {
      enable = false;
      inherit reason;
    };
  };
}
