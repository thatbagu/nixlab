{
  lib,
  userVars,
  # modules/core/ (dns, gateway, monitoring, status, vpn), given once
  # (lib/default.nix). Callers that import lib/apps directly without one
  # (tests/unit/network-policies.nix) get their own, same as lib/default.nix's
  # own fallback.
  core ? import ../../modules/core { inherit lib; },
  # The runtime switch's platform side (modules/apps/handover/app.nix),
  # given once (lib/default.nix, from lib/build/mk-nixlab.nix). Callers
  # that import lib/apps directly without one (tests/unit/network-policies.nix)
  # get their own, same as `core` above.
  handover ? import ../../modules/apps/handover/app.nix {
    inherit lib;
    vars = userVars._nixlab.derived;
  },
}:

# Helpers for app modules in apps/, available to them as the `nixlab`
# argument:
#
#   { nixlab, ... }:
#   nixlab.webApp { name = "uptime-kuma"; image = "..."; port = 3001; }
#
# (`nixlab` is a special argument, not a module argument, so a whole module can
# be built from it.) One file per helper; nixlab.app and nixlab.composeApp
# are built on nixlab.webApp, and the natively runnable ones check their
# settings with nativeSettings.
let
  vars = userVars._nixlab.derived;
  common = import ./common.nix { inherit lib vars core; };
  nativeSettings = import ./native-settings.nix { inherit lib; };
  isolate = import ./isolation.nix { inherit lib vars; };

  webApp = import ./web-app.nix {
    inherit
      lib
      vars
      common
      isolate
      ;
  };
  chartApp = import ./chart-app.nix {
    inherit
      lib
      vars
      common
      isolate
      ;
  };
  database = import ./database.nix { inherit lib vars isolate; };
  app = import ./app.nix {
    inherit
      lib
      vars
      common
      nativeSettings
      webApp
      ;
    platformHandover = handover;
  };
  composeApp = import ./compose-app.nix {
    inherit
      lib
      vars
      common
      nativeSettings
      webApp
      ;
  };
in
{
  inherit vars;
  # The runtime switch's platform side (modules/apps/handover/app.nix): the catalog's image
  # entries use it directly.
  appHandover = handover;
  inherit (common) exposeRoute routeFor;
  # Pod affinity that prefers worker nodes (common.nix).
  preferWorkers = common.workerAffinity;
  inherit
    webApp
    chartApp
    database
    app
    composeApp
    ;
}
