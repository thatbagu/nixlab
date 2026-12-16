# nixlab's shared library: the pure functions every part of nixlab uses (the
# NixOS and nixidy modules, the catalog, the tools, mkNixlab), and your own
# modules as the `nixlab` argument.
#   nodes       your nodes: masters, finding one, its address (nodes.nix)
#   priorities  settings layered on others (priorities.nix)
#   oci         a NixOS configuration as a container image booting systemd (oci.nix)
#   catalog     the app catalog's machinery (catalog.nix; the apps: catalog/)
#   ddns        Cloudflare DDNS, the same in both runtimes (ddns.nix)
#   cron        cron schedules as systemd calendars (cron.nix)
#   nativeState where a native NixOS-module app keeps its state (native-state.nix)
#   handover    an app's data between its runtimes: names, scripts (modules/apps/handover)
#   images      the images nixlab runs, and yours (pins/default.nix), imageParts;
#               hasImages, pinChartImages: a chart's objects' images by
#               digest (images.nix)
#   pins        files pinned verbatim in pins/: gatewayApiCrds, the Gateway
#               API's standard install (pins/gateway-api.yaml)
#   leftovers   how nixlab marks what it made, to tidy up after (leftovers.nix)
#   names, net, attrs, strings: generic helpers for names, addresses,
#               attribute sets and strings (names.nix, net.nix, ...)
#   webApp, app, composeApp, chartApp, database, ...: apps on the platform
#               (apps/), given the settings (userVars)
#   interfaces      the core services behind one, and the Kubernetes
#               backends (modules/core/{dns,status,gateway,vpn,monitoring},
#               modules/k8s/backends/{gitops,network}): their files, loaded
#               modules, implementations and docs fields
#               (docs/interfaces.md, modules/core/_page.nix)
#   platformServices  the platform services' table (file, owned
#               Applications, on/off lab variant, switch, namespace):
#               tests/generate/platform.nix and
#               docs/platform-services.md (modules/k8s/platform/_page.nix)
{
  lib,
  userVars ? null,
  # Your catalog entries (mkFlake's extraCatalog), over nixlab's.
  extraCatalog ? null,
  # Your pins/ (pins/default.nix, pins/lock.json), over nixlab's.
  userPinsDir ? null,
}:

let
  nodes = import ./nodes.nix { inherit lib; };
  priorities = import ./priorities.nix { inherit lib; };
  oci = import ./oci.nix { inherit lib; };
  ddns = import ./ddns.nix { inherit lib; };
  cron = import ./cron.nix { inherit lib; };
  nativeState = import ./native-state.nix { inherit lib; };
  handover = import ../modules/apps/handover { inherit lib; };
  inherit (import ./images.nix { inherit lib userPinsDir; })
    images
    imageParts
    hasImages
    pinChartImages
    ;
  catalog = import ./catalog.nix {
    inherit
      lib
      oci
      priorities
      extraCatalog
      handover
      images
      ;
  };
  pins.gatewayApiCrds = builtins.readFile ../pins/gateway-api.yaml;
  leftovers = import ./leftovers.nix;
  names = import ./names.nix { inherit lib; };
  net = import ./net.nix { inherit lib; };
  attrs = import ./attrs.nix { inherit lib; };
  strings = import ./strings.nix { inherit lib; };
  platformServices = import ./platform-services.nix;
  # The core services behind one interface, and the Kubernetes backends
  # (docs/interfaces.md, modules/core/_page.nix): each a plain `{ lib }: {
  # docs; implementations | engines | stacks; ... }`, not part of the
  # render's module system, so only lib/default.nix (the one place
  # allowed to reach from lib/ into modules/) loads them.
  interfaceFiles = {
    core-dns = ../modules/core/dns;
    core-status = ../modules/core/status;
    core-gateway = ../modules/core/gateway;
    core-vpn = ../modules/core/vpn;
    core-monitoring = ../modules/core/monitoring;
    gitops = ../modules/k8s/backends/gitops;
    network = ../modules/k8s/backends/network;
  };
  interfaceModules = lib.mapAttrs (_: f: import f { inherit lib; }) interfaceFiles;
  interfaces = {
    files = interfaceFiles;
    modules = interfaceModules;
    implementationsOf =
      name:
      lib.attrNames (
        interfaceModules.${name}.implementations or interfaceModules.${name}.engines
          or interfaceModules.${name}.stacks or { }
      );
    docsOf = name: interfaceModules.${name}.docs or null;
  };
in
{
  inherit
    nodes
    priorities
    oci
    ddns
    cron
    nativeState
    handover
    catalog
    images
    imageParts
    hasImages
    pinChartImages
    pins
    leftovers
    names
    net
    attrs
    strings
    platformServices
    interfaces
    ;
}
// lib.optionalAttrs (userVars != null) (import ./apps { inherit lib userVars; })
