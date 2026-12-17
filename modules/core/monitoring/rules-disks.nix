# Every node's disks: node-exporter's own metrics and SMART data from
# smartctl_exporter (both run on every node with monitoring on). Plain
# data, a group of nixlab's rules like rules-leftovers.nix's (rules.nix
# puts them together); promtool tests it (tests/promtool/
# monitoring-rules-test.nix).
{
  groups = [
    {
      name = "nixlab.disks";
      rules = [
        {
          # Slow cache flushes stall every fsync on the node (etcd/k3s
          # included) long before the disk "fails". Seen in practice on
          # consumer SSDs: ~2 s per flush brought k3s down.
          alert = "NodeDiskFlushSlow";
          expr = ''
            rate(node_disk_flush_requests_time_seconds_total[5m])
              / rate(node_disk_flush_requests_total[5m]) > 0.5
          '';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} takes {{ $value | humanizeDuration }} per cache flush";
            description = "Average flush latency has been over 500 ms for 15 minutes. Everything that fsyncs on this node (k3s, databases) stalls; consider replacing the disk.";
            when = "A disk's average cache flush takes over 500 ms, for 15 minutes.";
          };
        }
        # SMART, from smartctl_exporter on every node (job "smartctl").
        {
          # The disk's own verdict.
          alert = "DiskSmartFailing";
          expr = "smartctl_device_smart_status == 0";
          for = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} reports that it is failing";
            description = "Its SMART self-assessment failed. Make sure backups are current and replace the disk soon: Longhorn keeps replicas on other nodes, but this node's local data is at risk.";
            when = "A disk's SMART self-assessment fails, for 5 minutes.";
          };
        }
        {
          # NVMe: spare space low, temperature, read-only mode, ...
          alert = "DiskCriticalWarning";
          expr = "smartctl_device_critical_warning > 0";
          for = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} raised an NVMe critical warning";
            description = "Check it with: sudo smartctl -a /dev/{{ $labels.device }} on the node.";
            when = "An NVMe disk raises a critical warning (spare space low, too hot, read-only), for 5 minutes.";
          };
        }
        {
          # Bad sectors are normal in small numbers; new ones mean it's degrading.
          alert = "DiskSectorsGrowing";
          expr = ''
            delta(smartctl_device_attribute{attribute_value_type="raw", attribute_name=~"Reallocated_Sector_Ct|Current_Pending_Sector|Offline_Uncorrectable|Reported_Uncorrect"}[1d]) > 0
              or delta(smartctl_device_media_errors[1d]) > 0
          '';
          labels.severity = "warning";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} has new bad sectors or media errors";
            description = "Its count of bad sectors or media errors grew in the last day. One-offs happen; if it keeps growing, replace the disk.";
            when = "A disk's count of bad sectors (reallocated, pending, uncorrectable) or media errors grew in the last day.";
          };
        }
        {
          alert = "DiskWornOut";
          expr = "smartctl_device_percentage_used >= 90";
          labels.severity = "warning";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} has used {{ $value }}% of its rated endurance";
            description = "SSDs wear out with writes. Plan its replacement.";
            when = "An SSD has used 90% or more of its rated write endurance.";
          };
        }
        {
          alert = "DiskHot";
          expr = ''smartctl_device_temperature{temperature_type="current"} > 60'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Disk {{ $labels.device }} on {{ $labels.instance }} is at {{ $value }}°C";
            description = "Over 60°C for 30 minutes: check the machine's airflow. Heat shortens a disk's life and can throttle it.";
            when = "A disk is over 60°C, for 30 minutes.";
          };
        }
        {
          # The NAS pool (docs/nas.md): a disk missing or failing.
          alert = "ZfsPoolUnhealthy";
          expr = ''node_zfs_zpool_state{state!="online"} == 1'';
          for = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "ZFS pool {{ $labels.zpool }} on {{ $labels.instance }} is {{ $labels.state }}";
            description = "A disk is missing or failing. Check: sudo zpool status {{ $labels.zpool }} on the node, then replace the disk (docs: NAS).";
            when = "The NAS's ZFS pool is in any state but online, for 5 minutes.";
          };
        }
        {
          alert = "DiskHealthUnknown";
          expr = ''up{job="smartctl"} == 0'';
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Disk health of {{ $labels.instance }} is unknown";
            description = "Prometheus can't reach the node's smartctl exporter. Check: systemctl status prometheus-smartctl-exporter on the node.";
            when = "Prometheus can't scrape a node's smartctl exporter, for 30 minutes.";
          };
        }
      ];
    }
  ];
}
