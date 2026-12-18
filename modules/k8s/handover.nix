# The declarative runtime switch (modules/apps/handover, modules/apps/handover/app.nix):
# every app whose data goes between its runtimes, for the nodes
# (modules/nixos/native/apps), the tools and the tests, and its Kubernetes
# side, the same for an image, a NixOS image or a chart:
# - running on Kubernetes: its claims and its takeover Job, before its
#   workload exists. With Argo CD in the app itself, a sync wave before the
#   rest (Argo CD applies an app wave by wave, each once the one before is
#   healthy: the Job complete). With Flux, and without GitOps, as an app of
#   their own, <app>-handover: Flux's Kustomization of the app depends on it
#   (handoverFor: backends/gitops/flux/app.nix), and without GitOps the
#   master writes the app's manifest once its takeover is done
#   (modules/nixos/cluster/bootstrap/manifests.nix).
# - running natively: its retire step, next to its native objects
#   (native-apps.nix): its kept claims and a Job handing their data over.
{
  lib,
  config,
  nixlab,
  vars,
  ...
}:

let
  ho = nixlab.appHandover;
  native = lib.filterAttrs (_: e: e.runtime == "native") config.nixlab.handovers;
  onKube = lib.filterAttrs (_: e: e.runtime == "kubernetes") config.nixlab.handovers;
  # The takeover in the app itself (Argo CD's waves), else an app of its
  # own.
  inApp = vars.argocd;
in
{
  options.nixlab.handovers = lib.mkOption {
    type = lib.types.attrsOf lib.types.raw;
    default = { };
    internal = true;
    description = "Apps whose data is handed over when their runtime changes (modules/apps/handover/app.nix entryOf), by name.";
  };

  options.nixlab.chartClaims = lib.mkOption {
    type = lib.types.attrsOf (lib.types.listOf lib.types.str);
    default = { };
    internal = true;
    description = "Each chart app's claims nixlab makes (nixlab.chartApp volumes), by app: its render is checked against them (chartClaimErrors).";
  };
  options.nixlab.chartClaimErrors = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    internal = true;
    readOnly = true;
    description = "What's wrong with a chart app's render: a workload not mounting nixlab's claims, or a claim of the chart's own (modules/apps/handover chartClaimErrors). The nodes refuse to build while there's one (modules/nixos/native/apps).";
  };

  config.nixlab.chartClaimErrors = lib.concatLists (
    lib.mapAttrsToList (
      name: claims:
      nixlab.handover.chartClaimErrors {
        inherit name claims;
        inherit (config.applications.${name}) objects;
      }
    ) config.nixlab.chartClaims
  );

  config.applications =
    lib.mapAttrs (_: e: {
      yamls = map builtins.toJSON (ho.retireObjects e);
      # The app's pod goes before the Job runs (its wave), not after.
      syncPolicy.syncOptions.pruneLast = false;
    }) native
    # On Kubernetes, in the app: its takeover with Argo CD (a wave before
    # the rest); without GitOps, its claims (k3s deletes what a manifest
    # no longer has: the claims, which the retire step's had while it ran
    # natively, and nothing protects a volume from it); and its
    # takeover.after hook's Job.
    // lib.filterAttrs (_: a: a.yamls != [ ]) (
      lib.mapAttrs (_: e: {
        yamls = map builtins.toJSON (
          (if inApp then ho.restoreObjects e else lib.optionals (!vars.flux) (ho.claimObjects e))
          ++ ho.afterObjects e
        );
      }) onKube
    )
    // lib.optionalAttrs (!inApp) (
      lib.mapAttrs' (
        name: e:
        lib.nameValuePair "${name}-handover" {
          inherit (e) namespace;
          syncWave = config.applications.${name}.syncWave or 4;
          handoverFor = name;
          yamls = map builtins.toJSON (ho.restoreObjects e);
        }
      ) onKube
    );
}
