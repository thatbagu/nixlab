# lib/helpers/order.nix: the explicit merge-order bands for
# networking.firewall.extraInputRules and a systemd service's preStart
# (modules/nixos/{base,cluster,extras,native}).
{
  expect,
  is,
  lib,
}:

let
  order = import ../../lib/helpers/order.nix;
  # The documented layer order (extras/node.nix's import graph, outermost
  # to innermost): the comment in lib/helpers/order.nix lists them in this
  # order, and every writer's band (plus its small per-file offset) must
  # stay strictly increasing in it, or two files could silently swap
  # places in a rendered ruleset or preStart script.
  layers = [
    "extras"
    "cluster"
    "native"
    "base"
  ];
  values = map (name: order.${name}) layers;
in
{
  lib-order = expect "lib-order" [
    (is (lib.all (n: builtins.isInt order.${n}) layers) "every documented layer has an integer band")
    (is
      (
        let
          pairs = lib.zipListsWith (a: b: a < b) values (lib.drop 1 values);
        in
        lib.all (x: x) pairs
      )
      "the bands are strictly increasing in the documented layer order (extras < cluster < native < base)"
    )
  ];
}
