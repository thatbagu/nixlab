# Monitoring without Kubernetes (modules/core/monitoring/prometheus):
# Prometheus and Alertmanager on monitoring.node (default the first master),
# node-exporter and smartctl_exporter on every node, scraped at their
# addresses. Alertmanager reads its notification secrets as systemd
# credentials (from the same SOPS file as the cluster's Secret). Of
# nixlab's rules, the groups that don't need Kubernetes, plus the nodes'
# own health.
{ lib }:

let
  essential = import ./rules-essential.nix { scrapeJobs = [ ]; };
in
{
  name = "Prometheus natively";
  runtime = "native";

  enable = derived: !derived.kube && derived.monitoring.enable;

  secretFile = key: "/run/credentials/alertmanager.service/${key}";
  hostRoot = "";

  keepRule = _: _: true;

  # (The cluster has node-exporter's chart rules or the essentials for
  # these.)
  ownGroups = _: [
    {
      name = "nixlab.nodes";
      rules = [
        {
          alert = "NodeDown";
          expr = ''up{job="node"} == 0'';
          "for" = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "{{ $labels.instance }} isn't answering (is it on?)";
            description = "The node is off or unreachable, or node-exporter stopped. Is it on? On it: systemctl status prometheus-node-exporter.";
            when = "Prometheus can't scrape a node's node-exporter, for 5 minutes.";
          };
        }
        {
          alert = "NodeFilesystemAlmostFull";
          expr = ''node_filesystem_avail_bytes{fstype!~"tmpfs|ramfs"} / node_filesystem_size_bytes < 0.1'';
          "for" = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.instance }}: {{ $labels.mountpoint }} is over 90% full";
            description = "Full disks stop databases and k3s. What grew: sudo du -xhd1 <mountpoint> | sort -h on the node; old NixOS generations go with sudo nix-collect-garbage -d.";
            when = "A node's filesystem is over 90% full, for 15 minutes.";
          };
        }
      ]
      # Failed units (restic backups and DDNS included): the light flavor's.
      ++ lib.filter (r: (r.alert or "") == "NodeSystemdUnitFailed") (
        lib.concatMap (g: g.rules) essential.groups
      )
      ++ [
        # Always firing while the pipeline works (the dead man's switch).
        {
          alert = "Watchdog";
          expr = "vector(1)";
          labels.severity = "none";
          annotations = {
            summary = "The alerting pipeline works";
            description = "Not a problem: Alertmanager sends it to the dead man's switch (monitoring.alerts.deadMansSwitch) every minute, never to your channels. When those pings stop, that outside service tells you alerting is down (docs/monitoring.md).";
            when = "Always, while Prometheus and Alertmanager work.";
          };
        }
      ];
    }
  ];
}
