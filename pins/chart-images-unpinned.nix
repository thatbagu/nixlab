# The charts' images that run by tag, never by digest (lib/images.nix
# pinChartImages leaves them as the chart renders them, and `nix run
# .#update -- chart-images` doesn't pin them): each one's component compares
# its pods' images with its own image as a string, the tag it gets in its
# arguments, so a digest added to the container's image alone breaks it.
# By repository (any tag), each with why.
{
  # longhorn-manager starts with --manager-image <repository>:<tag> and
  # waits until no longhorn-manager pod's container image differs from that
  # string (upgrade/upgrade.go waitForOldLonghornManagersToBeFullyRemoved):
  # with "@sha256:..." on the image every manager, itself included, looks
  # like an old one, and after 10 minutes it exits ("timed out while waiting
  # for old Longhorn manager pods to be fully removed"), on every node. The
  # driver deployer runs the same image, so by tag too.
  "docker.io/longhornio/longhorn-manager" =
    "longhorn-manager compares its pods' image with its --manager-image tag";
}
