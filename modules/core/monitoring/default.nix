# Monitoring (monitoring.*), one interface for both runtimes: the core
# services' pattern (docs/architecture.md, "Core services behind one
# interface"). What monitoring alerts on, whom it tells and what it scrapes
# is decided here, once, from the evaluated settings; each runtime only says
# how its Prometheus and Alertmanager run:
#   kubernetes.nix  the monitoring namespace's charts
#                   (modules/k8s/platform/core/monitoring.nix): the light
#                   flavor's prometheus chart or kube-prometheus-stack,
#                   node-exporter as a DaemonSet
#   native.nix      Prometheus and Alertmanager on monitoring.node,
#                   node-exporter on every node (./prometheus, the native
#                   NixOS module, moved in from modules/nixos/native/
#                   monitoring)
#
# The data, next to this file (plain, so promtool tests it as is:
# tests/promtool/):
#   rules.nix            nixlab's own alert groups; which runtime loads
#                        which is `runtimesOf` below
#   rules-leftovers.nix  more of them: what removed apps left behind
#   rules-isolation.nix  what isolation refuses, on Kubernetes with Cilium
#                        and networkPolicies on
#   rules-essential.nix  the light flavor's essentials ({ scrapeJobs }), the
#                        native nodes' failed-unit alert among them
#   alertmanager.nix     Alertmanager's routing and receivers
#   alerts-page.nix      docs/alerts.md, from every group here (each alert's
#                        summary, description and when annotations)
#
# Every implementation provides (a test checks each does):
#   name        what it's called in messages
#   runtime     "kubernetes" or "native": the groups of rules.nix it loads
#               (runtimesOf)
#   enable      derived -> whether monitoring runs on this runtime
#   secretFile  key -> where Alertmanager reads a notification secret (by its
#               key in the Secret alertmanager-notifications)
#   hostRoot    where node-exporter sees the host's root ("" on the host)
#   keepRule    derived -> rule -> whether a rule of its rules.nix groups
#               applies (on Kubernetes: the GitOps controller in use's)
#   ownGroups   { derived, scrapeJobs } -> the rule groups only this runtime
#               has, after rules.nix's
#
# `for` puts the shared values together (the interface's other side: what
# both runtimes' monitoring is given):
#   enable, retention  whether it runs; how long Prometheus keeps samples
#   alertmanager       { config; secretKeys; }: the routes (the Watchdog to
#                      the dead man's switch, or nowhere), the receivers
#                      (monitoring.alerts: Telegram, Discord, email,
#                      webhook, ntfy), the inhibitions; the Secret's keys
#                      they read
#   secretName         that Secret's name (natively: the same SOPS file)
#   sharedGroups       the rule groups both runtimes load, the same on both
#   ruleGroups         every group this runtime's Prometheus loads
#   exporters          what runs on every node: node-exporter (failed units,
#                      and nixlab's textfile metrics: upgrades, native apps'
#                      health, backups) and smartctl_exporter (disk health)
#   textfileFlag       node-exporter's flag for nixlab's textfile metrics,
#                      where this runtime's node-exporter sees them
#   targets            [{ node; exporter; port; }]: every node's exporters,
#                      what Prometheus scrapes, logically (each runtime finds
#                      them its way)
#   apps               [{ app; node; }]: the native apps whose health
#                      (nixlab_native_app_up) reaches their node's
#                      node-exporter, NixlabNativeAppDown's data
# (scrapeJobs: the light flavor's own scrape jobs, for ScrapeJobMissing;
# Kubernetes only.)
{ lib }:

rec {
  implementations = {
    kubernetes = import ./kubernetes.nix { inherit lib; };
    native = import ./native.nix { inherit lib; };
  };
  # The native Prometheus/Alertmanager/node-exporter module (vars.nix
  # kubernetes.enable = false): one line for modules/nixos/base/node.nix,
  # no provider listing of its own to keep in sync (monitoring has only
  # the one native implementation; unlike core/dns's providers, it isn't
  # selectable).
  nixosModules = [ ./prometheus ];
  interface = [
    "name"
    "runtime"
    "enable"
    "secretFile"
    "hostRoot"
    "keepRule"
    "ownGroups"
  ];

  # Prose for docs generated from this interface later
  # (tests/unit/docs-fields.nix checks it has both).
  docs = {
    summary = "What monitoring alerts on and scrapes, decided once; Prometheus and Alertmanager on Kubernetes or natively.";
    switch = {
      # Which implementation runs follows kubernetes.enable, the same as
      # every core service (docs/choices.md, Kubernetes, or not): off
      # needs every app native first, so it isn't a single live step.
      kind = "downtime";
      how = "turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, the native services stop and the Kubernetes ones take over at the next deploy.";
      test = null;
    };
  };

  selected = derived: implementations.${if derived.kube then "kubernetes" else "native"};

  # nixlab's alert groups (rules.nix, rules-leftovers.nix), by the runtimes
  # that load them.
  rules = {
    groups = (import ./rules.nix).groups ++ (import ./rules-leftovers.nix).groups;
  };
  runtimesOf =
    let
      both = [
        "kubernetes"
        "native"
      ];
      kubernetes = [ "kubernetes" ];
    in
    {
      # Every node's disks (smartctl_exporter, node-exporter).
      "nixlab.disks" = both;
      # Longhorn's and the off-site copy's CronJobs, VolSync, and the
      # cluster's master's backup maintenance and etcd snapshots
      # (modules/nixos/cluster/backup-safety.nix).
      "nixlab.backups" = kubernetes;
      "nixlab.storage" = kubernetes;
      "nixlab.certificates" = kubernetes;
      "nixlab.gitops" = kubernetes;
      # Every node's nightly upgrade (textfile metrics).
      "nixlab.upgrades" = both;
      # Native apps run next to Kubernetes too.
      "nixlab.native-apps" = both;
      # Switching an app between Kubernetes and native needs Kubernetes.
      "nixlab.handover" = kubernetes;
      # What removed apps left behind: volumes (Kubernetes), backups (per-app
      # ones natively too).
      "nixlab.leftovers" = both;
    };
  groupsOn = runtime: lib.filter (g: lib.elem runtime runtimesOf.${g.name}) rules.groups;
  sharedGroups = lib.filter (g: lib.length runtimesOf.${g.name} == 2) rules.groups;

  secretName = "alertmanager-notifications";

  # What runs on every node (the firewall opens their ports to Prometheus).
  exporters = {
    node = {
      # (Natively; on Kubernetes the chart names its job.)
      job = "node";
      port = 9100;
      # Failed units (NodeSystemdUnitFailed) and nixlab's textfile metrics.
      collectors = [
        "systemd"
        "textfile"
      ];
      # Where nixlab writes them (auto-upgrade, native apps, backups).
      textfileDirectory = "/var/lib/nixlab-metrics";
    };
    smartctl = {
      # What nixlab.disks' DiskHealthUnknown reads.
      job = "smartctl";
      port = 9633;
    };
  };

  # The shared values, for the settings (derived: the evaluated settings'
  # _nixlab.derived; userVars: the typed settings) and the render (nixidy:
  # its evaluated config, for the native apps).
  for =
    {
      derived,
      nixidy ? null,
      userVars,
      scrapeJobs ? [ ],
    }:
    let
      impl = selected derived;
      nodes = lib.attrValues userVars.nodes;
      inherit (exporters) node;
    in
    {
      inherit (impl) name;
      inherit secretName exporters sharedGroups;
      enable = impl.enable derived;
      inherit (derived.monitoring) retention;
      alertmanager = import ./alertmanager.nix {
        inherit lib;
        inherit (derived.monitoring) alerts;
        inherit (impl) secretFile;
      };
      ruleGroups =
        map (g: g // { rules = lib.filter (impl.keepRule derived) g.rules; }) (groupsOn impl.runtime)
        ++ lib.optionals (
          impl.runtime == "kubernetes" && derived.networkStack == "cilium" && derived.networkPolicies
        ) (import ./rules-isolation.nix).groups
        ++ impl.ownGroups { inherit derived scrapeJobs; };
      textfileFlag = "--collector.textfile.directory=${impl.hostRoot}${node.textfileDirectory}";
      targets = lib.concatMap (
        n:
        lib.mapAttrsToList (exporter: e: {
          node = n.hostname;
          inherit exporter;
          inherit (e) port;
        }) exporters
      ) nodes;
      apps =
        if nixidy == null then
          [ ]
        else
          map (a: {
            app = a.name;
            inherit (a) node;
          }) (lib.attrValues nixidy.nixlab.nativeApps);
    };
}
