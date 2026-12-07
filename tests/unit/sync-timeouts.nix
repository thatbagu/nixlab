# Nothing automatic hangs silently: GitOps syncs retry with backoff and give
# up after a while (Argo CD: a retry limit and the controller's sync
# timeout; Flux: each attempt's timeout, retried), every Job nixlab renders
# goes some time after it finished, and the alerts for what gives up
# (promtool).
{
  expect,
  is,
  labs,
  lib,
  pkgs,
}:

let
  apps = lab: lab.nixidyEnv.config.applications;
  objectsOf = lab: app: (apps lab).${app}.objects;
  find =
    kind: name: objs:
    lib.findFirst (o: o.kind == kind && o.metadata.name == name) null objs;
  # The root Application (the app-of-apps), as the bootstrap applies it.
  root = find "Application" "apps" (objectsOf labs.default "__bootstrap");
  child = find "Application" "metallb" (objectsOf labs.default "apps");
  bounded =
    retry:
    retry.limit == 60
    &&
      retry.backoff == {
        duration = "15s";
        factor = 2;
        maxDuration = "1m";
      };
  params = (find "ConfigMap" "argocd-cmd-params-cm" (objectsOf labs.default "argocd")).data;
  ksm = (apps labs.monitoring).monitoring.helm.releases.prometheus.values.kube-state-metrics;
  fluxKs =
    name:
    builtins.fromJSON
      labs.flux.nixidyEnv.config.nixidy.extraFiles."flux-apps/Kustomization-${name}.yaml".text;
in
{
  sync-timeouts = expect "sync-timeouts" [
    (is (
      root != null && bounded root.spec.syncPolicy.retry
    ) "Argo CD: the app-of-apps retries a failed sync every minute at most, 60 times (not forever)")
    (is (child != null && bounded child.spec.syncPolicy.retry) "and so does every app")
    (is (
      (apps labs.default).longhorn.syncPolicy.retry.limit == 60
    ) "Longhorn too in the render (its gated sync asks for 3: longhorn-update-tool.nix)")
    (is (
      params."controller.sync.timeout.seconds" == "7200"
    ) "a sync still running after 2 hours is stopped (one that never ends would hold its app)")
    (is
      (
        lib.elem {
          apiGroups = [ "argoproj.io" ];
          resources = [ "applications" ];
          verbs = [
            "list"
            "watch"
          ];
        } ksm.rbac.extraRules
        && (lib.head ksm.customResourceState.config.spec.resources).metricNamePrefix == "nixlab_argocd_app"
      )
      "kube-state-metrics shows each Application's sync operation (nixlab_argocd_app_operation), for the alerts"
    )
    (is (
      let
        ks = fluxKs "metallb";
      in
      ks.spec.timeout == "5m" && ks.spec.retryInterval == "2m"
    ) "Flux: each attempt gives up after 5 minutes, and is tried again 2 minutes later")
    (is (
      let
        ks = fluxKs "apps";
      in
      ks.spec.timeout == "5m" && ks.spec.retryInterval == "2m"
    ) "its root Kustomization too")
    (is (
      let
        job =
          (find "CronJob" "cloudflare-ddns" (objectsOf labs.default "cloudflare-ddns")).spec.jobTemplate.spec;
      in
      job.ttlSecondsAfterFinished == 3 * 86400
    ) "a CronJob's runs go 3 days after they finished (the render checks check every Job)")
  ];

  # The alerts: Argo CD giving up or syncing too long, the image switch
  # failing.
  sync-timeouts-rules =
    pkgs.runCommand "sync-timeouts-rules"
      {
        nativeBuildInputs = [ pkgs.prometheus.cli ];
        rules = builtins.toJSON (import ../../modules/core/monitoring/rules.nix);
        tests = builtins.toJSON (import ../promtool/sync-timeouts-rules-test.nix);
        passAsFile = [
          "rules"
          "tests"
        ];
      }
      ''
        cp "$rulesPath" rules.yaml; cp "$testsPath" tests.yaml
        promtool test rules tests.yaml
        touch $out
      '';
}
