{
  lib,
  hostname,
  userVars,
  nodeVars,
  ...
}:

let
  vars = userVars;
  node = nodeVars;
  # Every DNS provider (core/dns/providers/<p>/) that has a native.nix:
  # lexically sorted (builtins.readDir's own order), so providers/ is the
  # one place a new provider needs its native deployment added.
  dnsProvidersDir = ../../core/dns/providers;
  nativeDnsImports =
    lib.concatMap
      (
        p:
        lib.optional (builtins.pathExists (dnsProvidersDir + "/${p}/native.nix")) (
          dnsProvidersDir + "/${p}/native.nix"
        )
      )
      (lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir dnsProvidersDir)));
in
{
  imports = [
    ./configuration.nix
    ../native/apps
    ../native/gateway
  ]
  ++ nativeDnsImports
  ++ [
    ../native/vpn
    ../native/monitoring
    ../extras/tunnel
  ];

  config = {
    # Every node finds the others by name without mDNS or router DNS, for the
    # nodes with a fixed address (nodes.<name>.address).
    networking.hosts = lib.listToAttrs (
      map (n: lib.nameValuePair n.address [ n.hostname ]) (
        lib.filter (n: n ? address) (lib.attrValues vars.nodes)
      )
    );

    modules = {
      # Without Kubernetes (kubernetes.enable = false), no k3s and no
      # cluster setup: apps run natively (native-apps, native-gateway).
      k3s = {
        inherit (vars.kubernetes) enable;
        inherit (node) master;
      };
      k8s.enable = node.master && vars.kubernetes.enable;
    };
  };
}
