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
  # The gateway aspect's own NixOS module (core/gateway/default.nix
  # nixosModules: the native Caddy gateway, core/gateway/caddy), not the
  # generic ../native/ folder scan below (it moved out of there).
  gateway = import ../../core/gateway { inherit lib; };
  # The same, for single sign-on (core/sso/default.nix nixosModules): every
  # SSO provider with a native.nix (capabilities.native: Authelia's, not
  # Dex's - it has none).
  sso = import ../../core/sso { inherit lib; };
  # The same, for the VPN (core/vpn/default.nix nixosModules: the native
  # WireGuard module, core/vpn/wireguard) and monitoring (core/monitoring/
  # default.nix nixosModules: the native Prometheus/Alertmanager/
  # node-exporter module, core/monitoring/prometheus) - neither a
  # provider listing (both have only the one native implementation).
  vpn = import ../../core/vpn { inherit lib; };
  monitoring = import ../../core/monitoring { inherit lib; };
in
{
  imports = [
    ./configuration.nix
  ]
  # Every native-runtime feature left in ../native/<feature>/ (apps
  # today), lexically sorted - no hand list to keep in sync with native/
  # (modulesIn, generalizing the provider folders' own readDir pattern
  # below to a flat folder of modules).
  ++ modulesIn ../native
  # (DNS's NixOS modules aren't here at all: it's on nixlab's top-level
  # evaluation, whose NixOS modules every node gets alongside this one -
  # lib/build/mk-nixlab.nix modulesFor, docs/architecture-direction.md
  # step F. The aspects below follow, one pull request each.)
  ++ gateway.nixosModules
  ++ sso.nixosModules
  ++ vpn.nixosModules
  ++ monitoring.nixosModules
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
