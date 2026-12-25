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
#   modulesIn   a folder's modules, flatly, lexically sorted, "_"-prefixed
#               names skipped (helpers/modules-in.nix): nixidy.nix's
#               platform/core/ and apps/ (node.nix imports it directly -
#               its own `imports` can't always read this argument: see its
#               own comment)
#   handover    an app's data between its runtimes: names, scripts (modules/apps/handover)
#   images      the images nixlab runs, and yours (pins/default.nix), imageParts;
#               hasImages, pinChartImages: a chart's objects' images by
#               digest (images.nix)
#   icons       the pinned icons (pins/default.nix icons), by name: url and
#               hash, each a fixed-output fetch (pins.nix); an entry's
#               meta.icon names one, read by the catalog-site output
#   pins        gatewayApiCrds, the Gateway API's standard install, fetched
#               by its pinned hash (pins/default.nix, pins/lock.json; never
#               committed)
#   leftovers   how nixlab marks what it made, to tidy up after (leftovers.nix)
#   names, net, attrs, strings: generic helpers for names, addresses,
#               attribute sets and strings (names.nix, net.nix, ...)
#   order       the explicit merge-order bands for an order-sensitive
#               `lines` option written from several files (helpers/order.nix)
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
  # The runtime switch's names and scripts (modules/apps/handover): every
  # catalog entry's volumes need it, so there's no pure fallback (it would
  # still reach from lib/ into modules/ itself). Given once, from
  # lib/build/mk-nixlab.nix; every other direct caller (tests/, tools/,
  # catalog/_page.nix and catalog/default.nix through their own caller) is
  # free to import modules/apps/handover itself and pass it on.
  handover,
  # The core services behind one interface, and the Kubernetes backends
  # (docs/interfaces.md, modules/interfaces.nix): only used for the
  # `interfaces` output (docs generation), so, like `handover`, given once
  # instead of lib/ reaching into modules/ for it.
  interfaces,
  # The core services behind one interface (modules/core/), for lib/apps
  # (nixlab.app's gateway route): only read when userVars is given.
  # Callers that don't have one (most tests never touch lib/apps) can
  # leave it out.
  core ? null,
  # The runtime switch's platform side (modules/apps/handover/app.nix,
  # depends on vars), for lib/apps: only read when userVars is given.
  appHandover ? null,
}:

let
  nodes = import ./cluster/nodes.nix { inherit lib; };
  priorities = import ./cluster/priorities.nix { inherit lib; };
  oci = import ./catalog/oci.nix { inherit lib; };
  ddns = import ./network/ddns.nix { inherit lib; };
  cron = import ./network/cron.nix { inherit lib; };
  nativeState = import ./cluster/native-state.nix { inherit lib; };
  modulesIn = import ./helpers/modules-in.nix { inherit lib; };
  inherit (import ./images.nix { inherit lib userPinsDir; })
    images
    imageParts
    hasImages
    pinChartImages
    ;
  # The pinned icons (pins/default.nix icons, lib/pins.nix), by name: a
  # fixed-output fetch's url and hash each, read-only. An entry's
  # meta.icon, when it has one, names one of these (lib/catalog's
  # metaErrors); the catalog-site output fetches them.
  inherit ((import ./pins.nix { inherit lib; }).merged userPinsDir) icons;
  catalog = import ./catalog/catalog.nix {
    inherit
      lib
      oci
      priorities
      extraCatalog
      handover
      images
      icons
      ;
    # What `nix run .#fix` computed for the entries whose native package
    # follows their image (pins/lock.json native).
    native = {
      lock = ((import ./pins.nix { inherit lib; }).merged userPinsDir).native;
    };
  };
  # The Gateway API's standard-channel install, by the hash pins/lock.json
  # has for the release pinned in pins/default.nix (releases.gateway-api):
  # a fixed-output fetch, pure-eval safe (the hash, not a download, proves
  # it), so nothing is committed. `nix run .#fix` and the release's own
  # update write the hash; a stale one throws, naming the fix.
  pins.gatewayApiCrds =
    let
      gatewayApi = (import ./pins.nix { inherit lib; }).nixlab.releases.gateway-api;
    in
    builtins.readFile (
      builtins.fetchurl {
        inherit (gatewayApi) url;
        sha256 = gatewayApi.hash;
      }
    );
  leftovers = import ./cluster/leftovers.nix;
  names = import ./helpers/names.nix { inherit lib; };
  net = import ./network/net.nix { inherit lib; };
  attrs = import ./helpers/attrs.nix { inherit lib; };
  strings = import ./helpers/strings.nix { inherit lib; };
  order = import ./helpers/order.nix;
  platformServices = import ./cluster/platform-services.nix;
in
{
  inherit
    nodes
    priorities
    oci
    ddns
    cron
    nativeState
    modulesIn
    handover
    catalog
    images
    imageParts
    hasImages
    pinChartImages
    icons
    pins
    leftovers
    names
    net
    attrs
    strings
    order
    platformServices
    interfaces
    ;
}
// lib.optionalAttrs (userVars != null) (
  import ./apps (
    {
      inherit lib userVars;
    }
    // lib.optionalAttrs (core != null) { inherit core; }
    // lib.optionalAttrs (appHandover != null) { handover = appHandover; }
  )
)
