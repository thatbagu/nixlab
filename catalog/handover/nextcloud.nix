# Nextcloud's own overrides (docs/catalog-entries.md): the chart's claim
# (no `persistence.existingClaim` of its own: nixlab makes the claim, the
# chart's values take it there), and who its restored files are given to:
# on Kubernetes www-data (uid 33, the official image's own user, the
# chart's pod's), natively the NixOS module's user (files from the chart
# are www-data's; a NixOS image's are this user's already).
#
# Every switch carries its data: native <-> its NixOS image as it is (the
# same layout on both sides), native <-> its chart converted, its database
# carried by its hooks (catalog/nextcloud.nix's own `handover`: it shares
# that file's names for its paths, database and dumps).
{
  claims.var-lib-nextcloud = "persistence.existingClaim";
  volumes.var-lib-nextcloud.owner = {
    kubernetes = "33:33";
    # Natively, the same reason as the chart's owner.kubernetes above: the
    # takeover's own auto-detection (lib/cluster/native-state.nix
    # takeoverOwner, which only looks at phpfpm-nextcloud, native.unit)
    # doesn't give it a usable owner to chown restored data to (found
    # testing the runtime switch: nextcloud-setup then refuses it, "config
    # is not owned by user 'nextcloud'").
    native = "nextcloud:nextcloud";
  };
  # config/override.config.php is a symlink each side's own activation
  # (or nextcloud-setup) makes fresh, into that side's own store path:
  # carrying it across (restic's restore overwrites a file that exists in
  # both the snapshot and the target) replaces the side it reaches's
  # fresh symlink with the side it left's, dangling there (found testing
  # the runtime switch: every occ/php call then "FATAL: Could not open
  # the config file"). Left out of every snapshot, each side keeps its own.
  volumes.var-lib-nextcloud.exclude = [ "config/override.config.php" ];
}
