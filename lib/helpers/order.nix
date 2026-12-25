# The merge order of nixlab's own order-sensitive NixOS options: several
# files across modules/nixos/{base,cluster,extras,native} write into the
# same `types.lines` option (networking.firewall.extraInputRules, a systemd
# service's `preStart`), and the module system concatenates their text in
# import-graph order, not in the order the files read top to bottom (NixOS's
# module system reverses the collected import tree before merging a plain
# option like `networking.firewall.extraInputRules`, so a file imported
# deeper in the graph - extras/*, under base/node.nix's configuration.nix -
# concatenates before one imported closer to the root - base/networking.nix,
# inlined into configuration.nix itself, concatenates last).
#
# Each writer wraps its definition in `lib.mkOrder bands.<layer>` (+ a small
# offset when two writers share a layer and their relative order matters),
# so that order is explicit text instead of an accident of which directory
# imports which: a later auto-import (catalog v2, a settings module) can
# reorder modules without silently reordering a rendered firewall ruleset or
# preStart script.
#
# The bands below are named for the directory their writers live in, and
# are strictly increasing in the order their text appears today:
{
  # modules/nixos/extras/{nas,power}: the deepest writers in today's import
  # graph (base/node.nix -> base/configuration.nix -> extras/*), so first.
  extras = 100;
  # modules/nixos/cluster/*: one import level up from extras/*.
  cluster = 200;
  # modules/nixos/native/{apps,gateway,vpn,monitoring}: base/node.nix's own
  # direct imports (one level up from configuration.nix's own children).
  native = 300;
  # modules/nixos/base/*: base/configuration.nix's own config (merged in
  # with lib.mkMerge, not a separate `imports` entry), so last.
  base = 400;
}
