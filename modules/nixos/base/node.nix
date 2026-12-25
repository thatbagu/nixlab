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
  # The DNS aspect's own NixOS modules (core/dns/default.nix nixosModules):
  # one line here, no provider listing of its own to keep in sync.
  dns = import ../../core/dns { inherit lib; };
  # The gateway aspect's own NixOS module (core/gateway/default.nix
  # nixosModules: the native Caddy gateway, core/gateway/caddy), not the
  # generic ../native/ folder scan below (it moved out of there).
  gateway = import ../../core/gateway { inherit lib; };
  # The same, for single sign-on (core/sso/default.nix nixosModules): every
  # SSO provider with a native.nix (capabilities.native: Authelia's, not
  # Dex's - it has none).
  sso = import ../../core/sso { inherit lib; };
  # Every native-runtime feature (../native/<feature>/): apps, monitoring,
  # vpn today, lexically sorted, plus the gateway's (above) at its own
  # alphabetical slot - no hand list to keep in sync with native/
  # (modulesIn, generalizing the provider folders' own readDir pattern
  # below to a flat folder of modules), and no reordering, since several
  # of these set the same list-typed option (environment.persistence's
  # directories): its merge order follows `imports`' own, so gateway's
  # module stays where it always was relative to the others, only its
  # folder moved.
  nativeImports = lib.concatMap (f: f.modules) (
    lib.sort (a: b: a.name < b.name) (
      map (p: {
        name = baseNameOf p;
        modules = [ p ];
      }) (modulesIn ../native)
      ++ [
        {
          name = "gateway";
          modules = gateway.nixosModules;
        }
      ]
    )
  );
in
{
  imports = [
    ./configuration.nix
  ]
  ++ nativeImports
  ++ dns.nixosModules
  ++ sso.nixosModules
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
