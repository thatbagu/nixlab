# A platform service `nix run .#new` wrote, and its switch, while they're
# left to fill in: one message per file naming what's left (lib/todo.nix);
# [ ] when none is. mkNixlab gives it to the render as nixlab.unfinished,
# which refuses them (modules/k8s/nixidy.nix).
{ lib }:

(import ../catalog/todo.nix { inherit lib; }).unfinished {
  # The repository's root, which the messages show paths from.
  root = dirOf ../../modules;
  paths = [
    ../../modules/k8s/platform
    ../../modules/vars/options.nix
    ../../modules/vars/derived/features.nix
  ];
  doc = "docs/developing.md, Adding a platform service";
}
