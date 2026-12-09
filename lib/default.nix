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
#   images      the images nixlab runs, and yours (pins/default.nix), imageParts (images.nix)
#   webApp, app, composeApp, chartApp, database, ...: apps on the platform
#               (apps/), given the settings (userVars)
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
  inherit (import ./images.nix { inherit lib userPinsDir; }) images imageParts;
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
    ;
}
// lib.optionalAttrs (userVars != null) (import ./apps { inherit lib userVars; })
