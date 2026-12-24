# The core services behind one interface, and the Kubernetes backends
# (docs/interfaces.md, modules/core/_page.nix): each a plain `{ lib }: {
# docs; implementations | engines | stacks; ... }`, not part of the
# render's module system. Loaded once (lib/build/mk-nixlab.nix, as
# `nixlab.interfaces`) instead of lib/ reaching into modules/ itself
# (tests/unit/repo.nix no-cross-imports).
{
  lib,
  # modules/core/default.nix, already loaded: reused here instead of
  # imported again.
  core,
}:

let
  files = {
    core-dns = ./core/dns;
    core-status = ./core/status;
    core-gateway = ./core/gateway;
    core-vpn = ./core/vpn;
    core-monitoring = ./core/monitoring;
    core-sso = ./core/sso;
    gitops = ./k8s/backends/gitops;
    network = ./k8s/backends/network;
  };
  modules = {
    core-dns = core.dns;
    core-status = core.status;
    core-gateway = core.gateway;
    core-vpn = core.vpn;
    core-monitoring = core.monitoring;
    core-sso = core.sso;
    gitops = import ./k8s/backends/gitops { inherit lib; };
    network = import ./k8s/backends/network { inherit lib; };
  };
in
{
  inherit files modules;
  implementationsOf =
    name:
    lib.attrNames (
      modules.${name}.implementations or modules.${name}.engines or modules.${name}.stacks or { }
    );
  # A second axis's choices (the lab's DNS: its providers), or none.
  providersOf = name: lib.attrNames (modules.${name}.providers or { });
  docsOf = name: modules.${name}.docs or null;
}
