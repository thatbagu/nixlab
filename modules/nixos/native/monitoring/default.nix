# Monitoring without Kubernetes (kubernetes.enable = false,
# monitoring.enable = true): node-exporter on every node (with nixlab's
# textfile metrics: upgrades, native apps), and on the monitoring node
# (monitoring.node, default the first master) Prometheus and Alertmanager.
# What they alert on, whom they tell and what they scrape is monitoring's,
# the same on Kubernetes (core/monitoring/): here, nixlab's rules that don't
# need Kubernetes plus the nodes' health, the cluster's routes and
# receivers. Alertmanager's notification secrets come from the same
# secrets/k8s/ file, handed to it as systemd credentials.
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  coreMonitoring = import ../../../core/monitoring { inherit lib; };
  mon = coreMonitoring.for {
    inherit derived userVars;
  };
  # (With Kubernetes, the cluster runs it.)
  enable = coreMonitoring.implementations.native.enable derived;
  inherit (mon) exporters;
  nodes = lib.attrValues userVars.nodes;
  byHostname = lib.listToAttrs (map (n: lib.nameValuePair n.hostname n) nodes);
  # Where Prometheus runs (null: nowhere).
  monitor = derived.core.monitoring;
  here = monitor.node == hostname;
  addressOf = nixlab.nodes.addressFrom hostname;

  am = mon.alertmanager;
  secretsFile = secretsDir + "/${derived.namespaces.monitoring}/${mon.secretName}.yaml";

  # An exporter's job: every node's, at its address (localhost here).
  scrapeConfig = exporter: {
    job_name = exporters.${exporter}.job;
    static_configs = [
      {
        targets = map (t: "${addressOf byHostname.${t.node}}:${toString t.port}") (
          lib.filter (t: t.exporter == exporter) mon.targets
        );
      }
    ];
  };
in
{
  config = lib.mkIf enable (
    lib.mkMerge [
      {
        services.prometheus.exporters.node = {
          enable = true;
          enabledCollectors = exporters.node.collectors;
          extraFlags = [ mon.textfileFlag ];
        };
        systemd.tmpfiles.rules = [ "d ${exporters.node.textfileDirectory} 0755 root root -" ];
        # node-exporter and the SMART exporter, scraped by the monitoring
        # node only: from its address, or the LAN when it has none (found by
        # mDNS).
        networking.firewall.extraCommands = lib.mkIf (!here && monitor.node != null) ''
          iptables -A nixos-fw -p tcp -s ${
            if monitor.address != null then monitor.address else userVars.lan.subnet
          } -m multiport --dports ${
            lib.concatMapStringsSep "," (e: toString e.port) (lib.attrValues exporters)
          } -j nixos-fw-accept
        '';
      }
      (lib.mkIf here {
        services.prometheus = {
          enable = true;
          retentionTime = mon.retention;
          globalConfig.scrape_interval = "30s";
          # node-exporter, and disk health (every node's smartctl exporter,
          # base/configuration.nix): what nixlab.disks' alerts read.
          scrapeConfigs = map scrapeConfig [
            "node"
            "smartctl"
          ];
          rules = [ (builtins.toJSON { groups = mon.ruleGroups; }) ];
          alertmanagers = [ { static_configs = [ { targets = [ "127.0.0.1:9093" ]; } ]; } ];
          alertmanager = {
            enable = true;
            listenAddress = "127.0.0.1";
            configuration = am.config;
          };
        };
        sops.secrets = lib.mkIf (secretsDir != null) (
          lib.listToAttrs (
            map (
              key:
              lib.nameValuePair "nixlab-alertmanager-${key}" {
                sopsFile = secretsFile;
                format = "yaml";
                key = "stringData/${key}";
              }
            ) am.secretKeys
          )
        );
        systemd.services.alertmanager.serviceConfig.LoadCredential = map (
          key: "${key}:${config.sops.secrets."nixlab-alertmanager-${key}".path}"
        ) am.secretKeys;
        environment.persistence."/persist".directories = [ "/var/lib/prometheus2" ];
      })
    ]
  );
}
