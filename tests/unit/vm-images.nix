# The VM tests that preload their whole render's images (pins/lock.json
# vmTests: the bootstrap ones, whose group `nix run .#fix` makes from every app)
# have every image their render now runs: one that's missing (a new
# platform page, say) leaves its pod in ImagePullBackOff in a VM with no
# internet. Images are normalized as the update tool does.
{
  labs,
  lib,
  pkgs,
}:

let
  pinned = (builtins.fromJSON (builtins.readFile ../../pins/lock.json)).vmTests;
  groups = {
    vm-bootstrap = labs.bootstrap-vm;
    vm-flux-bootstrap = labs.flux-bootstrap-vm;
    vm-cilium-bootstrap = labs.cilium-bootstrap-vm;
  };
  refsOf = group: lib.mapAttrsToList (_: ref: lib.head (lib.splitString "@" ref)) pinned.${group};
in
{
  vm-images-complete = pkgs.runCommand "vm-images-complete" { } (
    lib.concatStrings (
      lib.mapAttrsToList (group: lab: ''
        env=${lab.nixidyEnv.environmentPackage}
        pinned=${pkgs.writeText "${group}.txt" (lib.concatMapStrings (r: r + "\n") (refsOf group))}
        { grep -RhoE --exclude='Pod-*-test*.yaml' '(image: |prometheus-config-reloader=)"?[a-z0-9][a-z0-9./_-]*(:[A-Za-z0-9._-]+)?' "$env" || true; } \
          | sed -E 's/^(image: |prometheus-config-reloader=)"?//' \
          | sed -E '/^[^/]+\.[a-z]+\//! s|^|docker.io/|; s|^docker\.io/([^/]+)(:[^/]*)?$|docker.io/library/\1\2|' \
          | sed -E '/:[^/]*$/! s|$|:latest|' \
          | sort -u > used
        missing=$(grep -vxFf "$pinned" used || true)
        if [ -n "$missing" ]; then
          echo "${group}: its render runs images pins/lock.json doesn't preload: run \`nix run .#fix\`"
          echo "$missing"
          exit 1
        fi
      '') groups
    )
    + "touch $out\n"
  );
}
