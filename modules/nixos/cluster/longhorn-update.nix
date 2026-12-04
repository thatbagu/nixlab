# Longhorn's gated sync (longhorn.autoUpdate, docs/services.md "Longhorn
# upgrades"): on the primary master, every 10 minutes, nixlab-longhorn-update
# (longhorn-update-tool.nix) applies a new Longhorn render when it's a safe
# step. On the host, with the admin kubeconfig the master's bootstrap already
# uses: it reads Longhorn's volumes and syncs one GitOps object, and its
# textfile metrics reach node-exporter like the upgrades' (no image, no
# credentials in the cluster).
{
  config,
  lib,
  pkgs,
  nixlab,
  hostname,
  userVars,
  derived,
  ...
}:

let
  gitops = import ../../k8s/backends/gitops { inherit lib; };
  engine = gitops.selected derived;
  primary = nixlab.nodes.primaryMaster userVars;
  here =
    config.modules.k8s.enable
    && engine != null
    && derived.layers.longhorn
    && userVars.longhorn.autoUpdate
    && primary != null
    && primary.hostname == hostname;
  stateDir = "/var/lib/nixlab-longhorn-update";
  tool = import ./longhorn-update-tool.nix {
    inherit pkgs stateDir;
    engine = derived.gitopsEngine;
    metricsDir = lib.optionalString derived.monitoring.enable "/var/lib/nixlab-metrics";
  };
in
{
  config = lib.mkIf here {
    environment.systemPackages = [ tool ];
    systemd.services.nixlab-longhorn-update = {
      description = "Apply a new Longhorn render when it's a safe step";
      after = [ "k3s.service" ];
      wants = [ "k3s.service" ];
      environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      # It may wait for a sync it started: a switch mustn't stop it.
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe tool;
        # (Its own wait for a sync is 30 minutes.)
        TimeoutStartSec = "45min";
      };
    };
    systemd.timers.nixlab-longhorn-update = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "15min";
        OnUnitInactiveSec = "10min";
      };
    };
    # The last render it tried, and how that went.
    environment.persistence."/persist".directories = [ stateDir ];
  };
}
