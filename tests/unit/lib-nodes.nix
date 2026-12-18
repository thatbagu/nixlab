# lib/nodes.nix: your nodes, on made-up settings.
{
  expect,
  is,
  lib,
}:

let
  n = import ../../lib/cluster/nodes.nix { inherit lib; };
  vars = {
    nodes = {
      b = {
        hostname = "beta";
        master = true;
        address = "192.168.1.2";
      };
      a = {
        hostname = "alpha";
        master = true;
      };
      c = {
        hostname = "gamma";
        master = true;
        clusterInit = true;
      };
      w = {
        hostname = "worker";
        master = false;
        address = "192.168.1.9";
      };
    };
  };
in
{
  lib-nodes = expect "lib-nodes" [
    (is (
      map (x: x.hostname) (n.masters vars) == [
        "alpha"
        "beta"
        "gamma"
      ]
    ) "nodes.masters: the masters, by hostname")
    (is (
      n.masterKeys vars == [
        "a"
        "b"
        "c"
      ]
    ) "nodes.masterKeys: the masters' keys in nodes")
    (is (
      (n.firstMaster vars).hostname == "alpha" && n.firstMaster { nodes = { }; } == null
    ) "nodes.firstMaster: the first by hostname, or null")
    (is (
      (n.primaryMaster vars).hostname == "gamma"
      && (n.primaryMaster { nodes = { inherit (vars.nodes) a b; }; }).hostname == "alpha"
    ) "nodes.primaryMaster: the clusterInit one, else the first by hostname")
    (is (
      (n.byRef vars "b").hostname == "beta"
      && (n.byRef vars "beta").hostname == "beta"
      && n.byRef vars "nope" == null
      && n.byRef vars null == null
    ) "nodes.byRef: by key or hostname, null if none")
    (is (
      n.sshAddress vars.nodes.b == "192.168.1.2" && n.sshAddress vars.nodes.a == "alpha.local"
    ) "nodes.sshAddress: the address, else mDNS")
    (is (
      n.addressFrom "beta" vars.nodes.b == "127.0.0.1"
      && n.addressFrom "alpha" vars.nodes.w == "192.168.1.9"
      && n.addressFrom "beta" vars.nodes.a == "alpha"
    ) "nodes.addressFrom: itself on localhost, another at its address, else its hostname")
  ];
}
