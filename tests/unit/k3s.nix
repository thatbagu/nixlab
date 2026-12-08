# The k3s node module (modules/nixos/cluster/k3s.nix).
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
}:

{
  # sshd stays on on a k3s node: the tools reach the nodes over SSH.
  k3s-sshd =
    let
      off = mkTestLab { overrides.overrides.nixos.services.openssh.enable = false; };
    in
    expect "k3s-sshd" [
      (is (lib.any (a: !a.assertion && lib.hasInfix "runs k3s, so it needs sshd" a.message)
        (master off).assertions
      ) "overrides.nixos turning sshd off on a k3s node is refused, saying why")
      (is (
        (master labs.default).services.openssh.enable
        && !(master labs.default).systemd.services.sshd.stopIfChanged
      ) "sshd is on, and a switch restarts it rather than stopping it first (upstream's default)")
    ];
}
