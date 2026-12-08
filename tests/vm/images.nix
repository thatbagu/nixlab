# Container images for the VM tests (they have no internet): one group per
# test, in pins/lock.json (vmTests.<group>.<name>: "name:tag@sha256:...",
# each digest's hash in images). `nix run .#fix` regenerates each group from
# the images that test's render uses and its own (preloads.nix), so tests
# never name image versions: they preload their whole group
# (builtins.attrValues images.<group>).
# images.<group>.<name> is one of them, pulled. Its .ref is its name:tag as
# pinned, for a test that names one (a pod, an app): the same version the
# test preloads, so `nix run .#fix` moving it can't leave the test naming
# one the VM doesn't have.
{ pkgs }:

let
  lock = builtins.fromJSON (builtins.readFile ../../pins/lock.json);
  pull =
    ref:
    let
      m = builtins.match "(.+):([^:/@]+)@(sha256:[0-9a-f]{64})" ref;
      imageName = builtins.elemAt m 0;
      finalImageTag = builtins.elemAt m 1;
      imageDigest = builtins.elemAt m 2;
    in
    pkgs.dockerTools.pullImage {
      inherit imageName finalImageTag imageDigest;
      inherit (lock.images.${imageDigest}) hash;
    }
    // {
      ref = "${imageName}:${finalImageTag}";
    };
in
builtins.mapAttrs (_: builtins.mapAttrs (_: pull)) lock.vmTests
