# What a removed app leaves behind (docs/troubleshooting.md, "After removing
# an app"), tidied up on the primary master, hourly (leftovers-tool.nix):
# - namespaces nixlab made (lib/leftovers.nix) that no app has and that
#   are empty go a day later;
# - a removed app's volumes are reported (the OrphanedVolume alert) and,
#   with cleanup.volumes.delete, deleted once a final backup succeeded;
# - Longhorn's backups of deleted volumes are reported (RemovedAppBackups)
#   and, with cleanup.backups.delete, deleted (per-app restic repositories:
#   the backup maintenance, backup-safety.nix);
# - Pi-hole's records of names no route has any more go.
{
  config,
  lib,
  pkgs,
  nixlab,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  ...
}:

let
  b = derived.backups;
  cleanup = userVars.cleanup;
  apps = removeAttrs nixidyEnv.config.applications [ "__bootstrap" ];
  primary = nixlab.nodes.primaryMaster userVars;
  here = config.modules.k8s.enable && primary != null && primary.hostname == hostname;

  # Every namespace the render has: the apps', the Namespace objects', the
  # objects'; and the native apps' (their backups are named after them).
  renderedNamespaces = lib.unique (
    lib.concatMap (
      app:
      [ app.namespace ]
      ++ lib.concatMap (
        o:
        if o.kind == "Namespace" then
          [ o.metadata.name ]
        else
          lib.optional ((o.metadata.namespace or null) != null) o.metadata.namespace
      ) app.objects
    ) (lib.attrValues apps)
    ++ map (a: a.namespace) (lib.attrValues nixidyEnv.config.nixlab.nativeApps)
  );

  stateDir = "/var/lib/nixlab-leftovers";
  tools = import ./leftovers-tool.nix {
    inherit pkgs lib stateDir;
    rendered = {
      apps = lib.attrNames apps;
      namespaces = renderedNamespaces;
    };
    engine = if derived.layers.gitops then derived.gitopsEngine else "";
    volumes = { inherit (cleanup.volumes) delete afterDays; };
    finalBackup =
      if b.apps.enable && b.appsRepository != null then
        {
          repoBase = b.appsRepository.base;
          mover = nixidyEnv.config.nixlab.backupMover;
        }
      else
        null;
    longhornBackups =
      if derived.layers.longhorn && b.enable then
        {
          inherit (cleanup.backups) delete afterDays;
          immutable = b.immutable.days > 0;
        }
      else
        null;
    dns = {
      namespace = derived.namespaces.pihole;
      # nixlab's names: the lab's domains, and Pi-hole's own (pihole.home).
      domains = [
        derived.domain
        "home"
        "test"
      ]
      ++ userVars.edge.domains;
      routes = derived.layers.ingress;
    };
    metricsDir = lib.optionalString derived.monitoring.enable "/var/lib/nixlab-metrics";
  };
  dnsHere = here && nixidyEnv.config.applications ? externaldns-pihole;

  unit = description: script: {
    inherit description;
    after = [ "k3s.service" ];
    wants = [ "k3s.service" ];
    environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe script;
    };
  };
  hourly = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "30min";
      OnUnitActiveSec = "1h";
    };
  };
in
{
  options.nixlab.renderedNamespaces = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    internal = true;
    readOnly = true;
    default = renderedNamespaces;
    description = "Every namespace the render has (an app's backups are named after its namespace: backup-safety.nix).";
  };

  config = lib.mkMerge [
    (lib.mkIf here {
      environment.systemPackages = [ tools.leftovers ];
      systemd.services.nixlab-leftovers = unit "Tidy up after removed apps" tools.leftovers;
      systemd.timers.nixlab-leftovers = hourly;
    })
    (lib.mkIf dnsHere {
      systemd.services.nixlab-dns-records = unit "Remove Pi-hole's records of names no route has" tools.dnsRecords;
      systemd.timers.nixlab-dns-records = hourly;
      # The names nixlab published (only those are ever removed).
      environment.persistence."/persist".directories = [ stateDir ];
    })
  ];
}
