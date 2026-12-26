{
  lib,
  config,
  charts,
  vars,
  nixlab,
  ...
}:

let
  # What this render deploys, for the master's gated sync
  # (modules/nixos/cluster/longhorn-update.nix): Longhorn's version (its
  # manager's chart label, the chart held back in chartsDir too) and a
  # digest of its objects (a new one is a change to apply). Their images
  # as deployed: pinned by digest the way nixidy.nix's pin-chart-images
  # transform pins them, so a change to that pinning alone (a digest, or
  # an image no longer pinned) is a new render too, not "tried already".
  # (Not every transform's output: some read all the applications, this
  # annotation included.)
  objects = map (o: if nixlab.hasImages o then nixlab.pinChartImages o else o) (
    config.applications.longhorn.objects or [ ]
  );
  manager = lib.findFirst (
    o: o.kind == "DaemonSet" && o.metadata.name == "longhorn-manager"
  ) null objects;
in
{
  docs.services.longhorn.summary = "Replicated storage for every volume: a node dies, the volume is still there.";

  # Longhorn - distributed storage. Never synced by Argo CD on its own (nor
  # by Flux: suspended): the master syncs it once the change is a safe step
  # and every volume is healthy (storage.longhorn.autoUpdate), or you do.
  applications.longhorn = lib.mkIf vars.layers.storage {
    # Turning Longhorn off leaves it in place: removing storage from under
    # existing volumes would strand their data (nixidy.nix: finalizer).
    finalizer = "non-cascading";
    namespace = vars.namespaces.longhorn;
    syncWave = 0;
    annotations = {
      "nixlab.dev/longhorn-version" =
        if manager == null then "" else manager.metadata.labels."app.kubernetes.io/version" or "";
      "nixlab.dev/longhorn-render" = builtins.substring 0 16 (
        builtins.hashString "sha256" (builtins.toJSON objects)
      );
    };
    syncPolicy.autoSync = {
      enable = false;
      prune = false;
      selfHeal = false;
    };
    helm.releases.longhorn = {
      chart = charts.longhorn.longhorn;
      # Drop the chart's pre-delete uninstall Job so no Argo operation can ever
      # run it against live volumes.
      transformer = lib.filter (obj: !(obj.kind == "Job" && obj.metadata.name == "longhorn-uninstall"));
      values = {
        # The chart's pre-upgrade check is an Argo CD PreSync hook that needs
        # Longhorn's service account, which only the sync itself creates: on a
        # fresh cluster the first sync waits for it forever. Longhorn's docs
        # turn it off under Argo CD.
        preUpgradeChecker.jobEnabled = false;
        persistence = {
          defaultClass = true;
          defaultClassReplicaCount = 3;
        };
        defaultSettings = {
          createDefaultDiskLabeledNodes = true;
          defaultDataPath = "/var/lib/longhorn";
          backupstorePollInterval = 300;
          replicaSoftAntiAffinity = true;
          replicaAutoBalance = "best-effort";
          # Back up volumes that are detached at backup time too: a
          # database's dumps volume (nixlab.database) is attached only while
          # the dump job runs, so without this its dumps never reach the
          # backup target.
          allowRecurringJobWhileVolumeDetached = true;
          # A node that dies (hangs, loses power) keeps its volumes attached,
          # so their apps can't start anywhere else until someone force-deletes
          # the pods. Longhorn does that itself once the node is down.
          nodeDownPodDeletionPolicy = "delete-both-statefulset-and-deployment-pod";
          # A node draining itself before an upgrade's reboot
          # (modules/nixos/base/auto-upgrade/gate.nix) waits while it holds
          # the last healthy replica of a volume; if that doesn't change
          # within autoUpgrade.drainMinutes, it doesn't reboot. Longhorn's
          # default, set here so it stays what the drain expects.
          nodeDrainPolicy = "block-if-contains-last-replica";
        };
      };
    };
  };

  # The chart's NetworkPolicies (1.13+) let only Longhorn's own pods reach
  # longhorn-manager. Prometheus (either flavor's pods are
  # app.kubernetes.io/name=prometheus) may scrape its metrics through a
  # policy of nixlab's own (policies add up), in an app that syncs by
  # itself: anything in the Longhorn app waits for someone to press Sync
  # (under Flux, for its Kustomization to be resumed), so the chart's
  # networkPolicies.metricsScrapeSources never reached upgraded labs.
  applications.longhorn-monitoring = lib.mkIf (vars.layers.storage && vars.monitoring.enable) {
    namespace = vars.namespaces.longhorn;
    # After Longhorn (wave 0), with Prometheus (monitoring: wave 1).
    syncWave = 1;
    yamls = [
      (builtins.toJSON {
        apiVersion = "networking.k8s.io/v1";
        kind = "NetworkPolicy";
        metadata = {
          name = "longhorn-manager-metrics";
          namespace = vars.namespaces.longhorn;
        };
        spec = {
          podSelector.matchLabels.app = "longhorn-manager";
          policyTypes = [ "Ingress" ];
          ingress = [
            {
              from = [
                {
                  namespaceSelector.matchLabels."kubernetes.io/metadata.name" = vars.namespaces.monitoring;
                  podSelector.matchLabels."app.kubernetes.io/name" = "prometheus";
                }
              ];
              ports = [
                {
                  protocol = "TCP";
                  port = 9500;
                }
              ];
            }
          ];
        };
      })
    ];
  };
}
