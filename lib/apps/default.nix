{ lib, userVars }:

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
  vars = import ../../modules/vars/derive.nix userVars;
  common = import ./common.nix { inherit lib vars; };
  nativeSettings = import ./native-settings.nix { inherit lib; };
  isolate = import ./isolation.nix { inherit lib vars; };
  handover = import ./handover.nix { inherit lib vars; };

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
      handover
      ;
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
  # (For the tests.)
  inherit nativeSettings;
  # The runtime switch's platform side (handover.nix): the catalog's image
  # entries use it directly.
  appHandover = handover;
  inherit (common) exposeRoute;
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
