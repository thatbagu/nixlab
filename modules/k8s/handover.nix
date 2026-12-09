# The declarative runtime switch (modules/apps/handover, modules/apps/handover/app.nix):
# every app whose data goes between its runtimes, for the nodes
# (modules/nixos/native/apps), the tools and the tests; and for an app now
# running natively, its Kubernetes side's retire step, next to its native
# objects (native-apps.nix): its kept volumes and a Job handing their data
# over.
{
  lib,
  config,
  nixlab,
  ...
}:

let
  native = lib.filterAttrs (_: e: e.runtime == "native") config.nixlab.handovers;
in
{
  options.nixlab.handovers = lib.mkOption {
    type = lib.types.attrsOf lib.types.raw;
    default = { };
    internal = true;
    description = "Apps whose data is handed over when their runtime changes (modules/apps/handover/app.nix entryOf), by name.";
  };

  config.applications = lib.mapAttrs (_: e: {
    yamls = map builtins.toJSON (nixlab.appHandover.retireObjects e);
    # The app's pod goes before the Job runs (its wave), not after.
    syncPolicy.syncOptions.pruneLast = false;
  }) native;
}
