{
  lib,
  pkgs,
  derived,
  nixidyEnv,
  ...
}:

with lib;
{
  # Finished pods their controller already replaced (after a node restart).
  systemd.services.nixlab-gc-failed-pods = {
    description = "Delete finished pods that were replaced";
    after = [ "k3s.service" ];
    serviceConfig.Type = "oneshot";
    serviceConfig.ExecStart = getExe (import ../failed-pods.nix { inherit pkgs; });
    serviceConfig.TimeoutStartSec = "10min";
  };
  systemd.timers.nixlab-gc-failed-pods = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "15min";
      OnUnitActiveSec = "1h";
    };
  };

  # A workload whose selector the render changed is deleted once, to be
  # created anew (Kubernetes can't update a selector; the GitOps
  # controller would retry forever). At boot and when the render changes.
  systemd.services.nixlab-changed-selectors = {
    description = "Recreate workloads whose selector the render changed";
    after = [ "k3s.service" ];
    wants = [ "k3s.service" ];
    wantedBy = [ "multi-user.target" ];
    restartTriggers = [ nixidyEnv.environmentPackage ];
    environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    script = ''
      until ${pkgs.kubectl}/bin/kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
      exec ${
        getExe (
          import ../changed-selectors.nix {
            inherit pkgs;
            render = nixidyEnv.environmentPackage;
          }
        )
      }
    '';
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # (A switch waits for it: not forever for an API that's down.)
      TimeoutStartSec = "10min";
    };
  };

  # A volume claim whose storage class the render changed can't sync
  # (Kubernetes can't change it, and deleting it would delete its
  # data): said, with how to move it, in the journal and as a metric
  # (VolumeStorageClassChanged). At boot and every 15 minutes, so a
  # moved one clears.
  systemd.services.nixlab-changed-storage-classes = {
    description = "Explain volumes whose storage class the render changed";
    after = [ "k3s.service" ];
    wants = [ "k3s.service" ];
    environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = getExe (
        import ../changed-storage-classes.nix {
          inherit pkgs;
          render = nixidyEnv.environmentPackage;
          metricsDir = lib.optionalString derived.monitoring.enable "/var/lib/nixlab-metrics";
        }
      );
      TimeoutStartSec = "10min";
    };
  };
  systemd.timers.nixlab-changed-storage-classes = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5min";
      OnUnitInactiveSec = "15min";
    };
  };
}
