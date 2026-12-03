# Container images for the VM tests (they have no internet): one group per
# test, pinned by digest and hash in pins/vm-images.json. `nix run .#update`
# regenerates each group from the images that test's render uses, so tests
# never name image versions: they preload their whole group
# (builtins.attrValues images.<group>).
# images.<group>.<name> is one of them, pulled. Its .ref is its name:tag as
# pinned, for a test that names one (a pod, an app): the same version the
# test preloads, so `nix run .#update` moving it can't leave the test naming
# one the VM doesn't have.
{ pkgs }:

builtins.mapAttrs (
  _:
  builtins.mapAttrs (
    _: i: pkgs.dockerTools.pullImage i // { ref = "${i.imageName}:${i.finalImageTag}"; }
  )
) (builtins.fromJSON (builtins.readFile ../../pins/vm-images.json))
