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
    native = "nextcloud:nextcloud";
  };
}
