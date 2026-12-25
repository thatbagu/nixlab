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
  # What lib/ needs from modules/ reaches it through the `nixlab` argument
  # (tests/unit/repo.nix no-cross-imports) - except here: some VM tests
  # flip a node to a second variant by overriding `nixlab` through
  # `_module.args` (config), which `imports` can't read (it would need
  # `config` to build `config`). So, like modules/apps/catalog.nix (also
  # part of an `imports` list before the module system runs), this reaches
  # lib/ directly instead.
  modulesIn = import ../../../lib/helpers/modules-in.nix { inherit lib; };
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
  # The same, for every SSO provider (core/sso/providers/<p>/) with a
  # native.nix (capabilities.native: Authelia's, not Dex's - it has none).
  ssoProvidersDir = ../../core/sso/providers;
  nativeSsoImports =
    lib.concatMap
      (
        p:
        lib.optional (builtins.pathExists (ssoProvidersDir + "/${p}/native.nix")) (
          ssoProvidersDir + "/${p}/native.nix"
        )
      )
      (lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir ssoProvidersDir)));
in
{
  imports = [
    ./configuration.nix
  ]
  # Every native-runtime feature (../native/<feature>/): apps, gateway,
  # monitoring, vpn today, lexically sorted - no hand list to keep in sync
  # with native/ (modulesIn, generalizing the provider folders' own
  # readDir pattern below to a flat folder of modules).
  ++ modulesIn ../native
  ++ nativeDnsImports
  ++ nativeSsoImports
  ++ [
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
