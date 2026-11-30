{
  lib,
  charts,
  vars,
  ...
}:

{
  # Longhorn - distributed storage. Manual sync only: a bad push must never
  # reach storage without someone pressing Sync.
  applications.longhorn = lib.mkIf vars.layers.longhorn {
    # Turning Longhorn off leaves it in place: removing storage from under
    # existing volumes would strand their data (nixidy.nix: finalizer).
    finalizer = "non-cascading";
    namespace = vars.namespaces.longhorn;
    syncWave = 0;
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
        # The chart's NetworkPolicies (1.13+) let only Longhorn's own pods
        # reach longhorn-manager: let Prometheus (either flavor's pods are
        # app.kubernetes.io/name=prometheus) scrape its metrics too.
        networkPolicies.metricsScrapeSources = lib.optional vars.monitoring.enable {
          namespaceSelector.matchLabels."kubernetes.io/metadata.name" = vars.namespaces.monitoring;
          podSelector.matchLabels."app.kubernetes.io/name" = "prometheus";
        };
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
        };
      };
    };
  };
}
