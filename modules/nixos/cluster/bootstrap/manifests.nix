{
  lib,
  pkgs,
  derived,
  nixidyEnv,
  appManifests,
  manifestOf,
  manifestDir,
  restoreJobOf,
  gated,
  renderedApps,
  ...
}:

with lib;
mkMerge [
  {
    # No GitOps: k3s deploys nixlab's manifests from its auto-deploy directory.
    services.k3s.manifests = mkIf (!derived.layers.gitops) appManifests;
  }

  {
    # ... but a gated app's (above): its gate applies its takeover's
    # manifest, and puts its own there once the takeover's Job is complete, so its
    # workload never starts before its data is in place (and never empty
    # while it's elsewhere). Until then k3s keeps the manifest it had
    # (e.g. the retire step's, while it ran natively). A new manifest
    # (restartTriggers) waits for its Job again; a done one goes at once.
    # (Not a oneshot: a switch doesn't wait for it.)
    systemd.services = mkIf (!derived.layers.gitops) (
      mapAttrs' (
        name: app:
        let
          job = restoreJobOf name;
          manifest = manifestOf name app;
          takeover = manifestOf "${name}-handover" renderedApps."${name}-handover";
        in
        nameValuePair "nixlab-handover-gate-${name}" {
          description = "nixlab: deploy ${name} once its data is taken over";
          after = [ "k3s.service" ];
          wants = [ "k3s.service" ];
          wantedBy = [ "multi-user.target" ];
          restartTriggers = [
            manifest
            takeover
          ];
          path = [ pkgs.kubectl ];
          environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
          serviceConfig = {
            Type = "simple";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = 30;
          };
          script = ''
            until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
            # (Server-side, as k3s applies: its claims and Job.)
            until kubectl apply --server-side --field-manager=nixlab-handover --force-conflicts -f ${takeover} >/dev/null; do sleep 10; done
            until [ "$(kubectl -n ${escapeShellArg job.namespace} get job ${escapeShellArg job.name} -o jsonpath='{.status.succeeded}' 2>/dev/null)" = 1 ]; do
              sleep 10
            done
            ln -sfn ${manifest} ${manifestDir}/nixlab-${name}.yaml
            echo "${name}'s data is taken over: its manifest is in place"
          '';
        }
      ) gated
      # An app now native whose takeover's manifest is still there (k3s
      # doesn't delete what a removed manifest made): it goes, and its
      # Job with it (not its claims), so a later switch back runs a new
      # takeover instead of finding the old one done.
      // mapAttrs' (
        name: e:
        nameValuePair "nixlab-handover-ungate-${name}" {
          description = "nixlab: forget ${name}'s takeover on Kubernetes (it runs natively)";
          after = [ "k3s.service" ];
          wants = [ "k3s.service" ];
          wantedBy = [ "multi-user.target" ];
          path = [ pkgs.kubectl ];
          environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = 30;
          };
          script = ''
            rm -f ${manifestDir}/nixlab-${name}-handover.yaml
            until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
            kubectl -n ${escapeShellArg e.namespace} delete job -l nixlab.dev/app=${escapeShellArg name},nixlab.dev/handover=take-over --ignore-not-found
          '';
        }
      ) (filterAttrs (_: e: e.runtime == "native") (nixidyEnv.config.nixlab.handovers or { }))
    );
  }
]
