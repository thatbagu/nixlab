# What a removed app leaves behind (docs/troubleshooting.md, "After removing
# an app"), tidied up on the primary master, hourly (leftovers-tool.nix):
# - namespaces nixlab made (lib/leftovers.nix) that no app has and that
#   are empty go a day later;
# - a removed app's volumes are reported (the OrphanedVolume alert) and,
#   with cleanup.volumes.delete, deleted once a final backup succeeded;
# - Longhorn's backups of deleted volumes are reported (RemovedAppBackups)
#   and, with cleanup.backups.delete, deleted (per-app restic repositories:
#   the backup maintenance, backup-safety.nix);
# - the DNS server's records of names no route has any more go (those
#   nixlab published, and older ones at an address only nixlab serves),
#   with a server that keeps ExternalDNS' records (core/dns recordsCleanup:
#   Pi-hole's).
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
  inherit (userVars) cleanup;
  apps = removeAttrs nixidyEnv.config.applications [ "__bootstrap" ];
  primary = nixlab.nodes.primaryMaster userVars;
  here = config.modules.k8s.enable && primary != null && primary.hostname == hostname;
  # The lab's DNS (core/dns/).
  labDns = nixlab.core.dns.for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
  };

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

  # Records from before nixlab remembered the names it publishes: one of a
  # name no route has is nixlab's too when it points at an address only
  # nixlab serves, the targets ExternalDNS writes (a name there that the
  # gateway doesn't serve gets a 404 or no certificate: no use to anyone).
  # Never a node's own address (one machine: the gateway's is the node's,
  # which may serve your SSH too), nor the edge proxy's while it forwards
  # raw TCP ports (edge.tcp: a name of yours may be for one of them).
  dnsAdoption =
    let
      lab = labDns;
      nodeAddresses = lib.catAttrs "address" (lib.attrValues userVars.nodes);
      candidates =
        lib.optional (derived.layers.ingress && derived.edge.tcp == { }) {
          ip = derived.ipPools.nginxExternal;
          what = if derived.edge.enable then "the edge proxy" else "the gateway";
        }
        ++ lib.optional derived.layers.ingress {
          ip = derived.ipPools.lanGateway;
          what = "the lan apps' gateway";
        }
        ++ lib.optional derived.layers.vpn {
          ip = lab.vpnAddress;
          what = "the VPN's proxy";
        };
    in
    {
      addresses = lib.listToAttrs (
        map (c: lib.nameValuePair c.ip c.what) (
          lib.filter (c: c.ip != null && !lib.elem c.ip nodeAddresses) candidates
        )
      );
      # Names served without a route: TLS passed through, the VPN-only ones,
      # the VPN's endpoint and the Signal and Telegram proxies'.
      keep =
        nixidyEnv.config.nixlab.gateway.passthroughHosts
        ++ lab.vpnOnly
        ++ nixlab.core.gateway.ownPublicNames derived;
    };

  stateDir = "/var/lib/nixlab-leftovers";
  tools = import ./leftovers-tool.nix {
    inherit
      pkgs
      lib
      nixlab
      stateDir
      ;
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
      # (Only read with a server to clean up: dnsHere.)
      inherit (labDns.recordsCleanup) namespace;
      # nixlab's names: the lab's domains, and Pi-hole's own (pihole.home).
      domains = [
        derived.domain
        "home"
        "test"
      ]
      ++ userVars.edge.domains;
      routes = derived.layers.ingress;
      inherit (dnsAdoption) addresses keep;
    };
    metricsDir = lib.optionalString derived.monitoring.enable "/var/lib/nixlab-metrics";
  };
  # A DNS server that keeps ExternalDNS' records after their route goes
  # (core/dns recordsCleanup), running.
  dnsHere = here && derived.layers.pihole && labDns.recordsCleanup != null;

  unit = description: script: {
    inherit description;
    after = [ "k3s.service" ];
    wants = [ "k3s.service" ];
    environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe script;
      # Hourly: an API that hangs mustn't hold the timer.
      TimeoutStartSec = "30min";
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
  options.nixlab.dnsAdoption = lib.mkOption {
    type = lib.types.raw;
    internal = true;
    readOnly = true;
    default = dnsAdoption;
    description = "The addresses only nixlab serves (Pi-hole's records there of names no route has are nixlab's), and the names served without a route.";
  };

  config = lib.mkMerge [
    (lib.mkIf here {
      environment.systemPackages = [ tools.leftovers ];
      systemd.services.nixlab-leftovers = unit "Tidy up after removed apps" tools.leftovers;
      systemd.timers.nixlab-leftovers = hourly;
    })
    (lib.mkIf dnsHere {
      systemd.services.nixlab-dns-records = unit "Remove ${labDns.title}'s records of names no route has" tools.dnsRecords;
      systemd.timers.nixlab-dns-records = hourly;
      # The names nixlab published (only those are ever removed).
      environment.persistence."/persist".directories = [ stateDir ];
    })
  ];
}
