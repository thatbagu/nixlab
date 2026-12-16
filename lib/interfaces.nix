# nixlab's interfaces (core services behind one, and the Kubernetes
# backends): each a plain `{ lib }: { docs; implementations | engines |
# stacks; ... }`, not part of the render's module system. Shared by
# tests/unit/docs-fields.nix (checks every one has docs) and
# modules/core/_page.nix (docs/interfaces.md), so there's one list.
{ lib }:

let
  files = {
    core-dns = ../modules/core/dns;
    core-status = ../modules/core/status;
    core-gateway = ../modules/core/gateway;
    core-vpn = ../modules/core/vpn;
    core-monitoring = ../modules/core/monitoring;
    gitops = ../modules/k8s/backends/gitops;
    network = ../modules/k8s/backends/network;
  };
  loaded = lib.mapAttrs (_: f: import f { inherit lib; }) files;
in
{
  inherit files;

  # Each interface's own module value, loaded once.
  modules = loaded;

  # Its implementations, by name: whichever of implementations/engines/stacks
  # the module exports (the backends call them engines or stacks; the core
  # services, implementations).
  implementationsOf =
    name:
    lib.attrNames (
      loaded.${name}.implementations or loaded.${name}.engines or loaded.${name}.stacks or { }
    );

  docsOf = name: loaded.${name}.docs or null;
}
