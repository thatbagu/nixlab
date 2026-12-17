# The GitOps controller in use (gitops.engine): Argo CD's or Flux's own
# state, from kube-state-metrics. Plain data, a group of nixlab's rules
# like rules-leftovers.nix's (rules.nix puts them together); promtool
# tests it (tests/promtool/monitoring-rules-test.nix,
# sync-timeouts-rules-test.nix).
{
  groups = [
    {
      name = "nixlab.gitops";
      rules = [
        {
          alert = "ArgoAppDegraded";
          expr = ''argocd_app_info{health_status=~"Degraded|Missing"} == 1'';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD app {{ $labels.name }} is {{ $labels.health_status }}";
            description = "Something it deploys isn't healthy (a pod crash-looping, a rollout stuck) or doesn't exist. Which: kubectl -n argocd get application <name> -o yaml (status.resources), then that resource's events and logs (docs/troubleshooting.md).";
            when = "An Argo CD app is Degraded or Missing, for 15 minutes.";
          };
        }
        {
          # Longhorn is manual-sync on purpose (OutOfSync there just means
          # "press Sync"), so it's left out.
          alert = "ArgoAppOutOfSync";
          expr = ''argocd_app_info{sync_status="OutOfSync", name!="longhorn"} == 1'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD app {{ $labels.name }} has been OutOfSync for 30 minutes";
            description = "What's in git isn't applied: its sync fails, or hasn't started. Why: kubectl -n argocd get application <name> -o jsonpath='{.status.operationState.message}' (ArgoAppSyncFailed comes with it once Argo CD gives up; docs/troubleshooting.md).";
            when = "An Argo CD app (but Longhorn) is OutOfSync, for 30 minutes.";
          };
        }
        {
          # Argo CD can't even compare the app with git (a ComparisonError:
          # a manifest that doesn't render, a repo it can't read), Longhorn
          # included.
          alert = "ArgoAppSyncUnknown";
          expr = ''argocd_app_info{sync_status="Unknown"} == 1'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD can't tell whether app {{ $labels.name }} is in sync (a comparison error?)";
            description = "It can't compare the app with git: a manifest that doesn't render, or a repository it can't read. The error: kubectl -n argocd get application <name> -o jsonpath='{.status.conditions}' (docs/troubleshooting.md).";
            when = "Argo CD can't tell whether an app is in sync, for 30 minutes.";
          };
        }
        {
          # Stuck coming up: a rollout that never becomes ready, a PVC that
          # never binds.
          alert = "ArgoAppProgressingTooLong";
          expr = ''argocd_app_info{health_status="Progressing"} == 1'';
          for = "1h";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD app {{ $labels.name }} has been Progressing for an hour";
            description = "Something it deploys never becomes ready: pods that don't start, a volume that never binds. In its namespace: kubectl -n <namespace> get pods,pvc, then the stuck one's events (kubectl describe).";
            when = "An Argo CD app is Progressing, for an hour.";
          };
        }
        {
          # Its sync ran out of retries (an hour of attempts) or of time (2
          # hours: controller.sync.timeout.seconds), from kube-state-metrics
          # (gitops/argocd). It stays so until the next commit (or a sync by
          # hand) starts a new one.
          alert = "ArgoAppSyncFailed";
          expr = ''nixlab_argocd_app_operation{phase=~"Failed|Error"} == 1'';
          for = "5m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD gave up syncing app {{ $labels.name }} ({{ $labels.phase }})";
            description = "Its last sync failed after its retries, or ran too long and was stopped. Why: kubectl -n argocd get application {{ $labels.name }} -o jsonpath='{.status.operationState.message}'. Fix it and push (a new commit syncs again), or sync it by hand (docs/troubleshooting.md).";
            when = "Argo CD's last sync of an app ended Failed or Error (out of retries, or stopped after 2 hours), for 5 minutes.";
          };
        }
        {
          # A sync still going after 30 minutes: retrying something that
          # keeps failing, or waiting for a hook or a resource that never
          # becomes healthy. Nothing else syncs this app meanwhile.
          alert = "ArgoAppSyncRunningTooLong";
          expr = ''nixlab_argocd_app_operation{phase="Running"} == 1'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Argo CD has been syncing app {{ $labels.name }} for 30 minutes";
            description = "Later commits wait for it. Argo CD stops it after 2 hours (then ArgoAppSyncFailed). What it waits for: kubectl -n argocd get application {{ $labels.name }} -o jsonpath='{.status.operationState.message}' (docs/troubleshooting.md).";
            when = "An Argo CD sync of an app is still running after 30 minutes.";
          };
        }
        {
          # Flux (gitops.engine = "flux"): an app that doesn't apply or come
          # up healthy, or git that can't be read. Suspended ones (Longhorn,
          # on purpose) are left out. From kube-state-metrics.
          alert = "FluxNotReady";
          expr = ''gotk_resource_info{customresource_kind=~"Kustomization|GitRepository", ready!="True", suspended!="true"} == 1'';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Flux {{ $labels.customresource_kind }} {{ $labels.name }} isn't ready";
            description = "An app that doesn't apply or come up healthy, or git that can't be read. Why: flux get kustomizations (or flux get sources git), then kubectl -n flux-system describe kustomization <name> (docs/troubleshooting.md).";
            when = "With Flux: a Kustomization or the GitRepository (not suspended) isn't Ready, for 15 minutes.";
          };
        }
      ];
    }
  ];
}
