# lib/priorities.nix: settings layered on others.
{
  expect,
  is,
  lib,
}:

let
  p = import ../../lib/cluster/priorities.nix { inherit lib; };
in
{
  lib-priorities = expect "lib-priorities" [
    (is (
      let
        d = p.deepDefault {
          a.b = 1;
          c = [ 2 ];
        };
      in
      d.a.b._type == "override" && d.a.b.priority == 900 && d.c.priority == 900
    ) "priorities.deepDefault: each value at 900 (lists as a whole)")
    (is ((p.deepForce { x = "y"; }).x.priority == 50) "priorities.deepForce: each value at 50")
  ];
}
