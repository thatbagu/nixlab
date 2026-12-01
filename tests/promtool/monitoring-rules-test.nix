# promtool unit tests for modules/k8s/platform/core/monitoring-rules.nix
# (run by `nix flake check`): synthetic series in, expected alerts out.
# `values` use promtool's expanding notation: "0+60x30" = 0, 60, 120, ...
# (31 samples, one per interval).
let
  # input_series from { "<series>" = "<values>"; } (promtool loads them all
  # before evaluating: their order doesn't matter).
  series = s: builtins.attrValues (builtins.mapAttrs (series: values: { inherit series values; }) s);
  # A rule test expecting one alert, with these labels and annotations.
  fires = eval_time: alertname: exp_labels: exp_annotations: {
    inherit eval_time alertname;
    exp_alerts = [ { inherit exp_labels exp_annotations; } ];
  };
in
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1m";
  tests = [
    {
      # SMART: a failing disk, an NVMe warning, new bad sectors, wear, heat
      # and an unreachable exporter fire; a healthy disk on "ok" doesn't.
      interval = "1m";
      input_series = series {
        "smartctl_device_smart_status{instance=\"bad\",device=\"sda\"}" = "0x60";
        "smartctl_device_smart_status{instance=\"ok\",device=\"sda\"}" = "1x60";
        "smartctl_device_critical_warning{instance=\"bad\",device=\"nvme0\"}" = "4x60";
        "smartctl_device_critical_warning{instance=\"ok\",device=\"nvme0\"}" = "0x60";
        "smartctl_device_attribute{instance=\"bad\",device=\"sdb\",attribute_name=\"Reallocated_Sector_Ct\",attribute_value_type=\"raw\"}" =
          "8+1x1500";
        "smartctl_device_attribute{instance=\"ok\",device=\"sdb\",attribute_name=\"Reallocated_Sector_Ct\",attribute_value_type=\"raw\"}" =
          "8x1500";
        "smartctl_device_percentage_used{instance=\"bad\",device=\"nvme0\"}" = "93x60";
        "smartctl_device_percentage_used{instance=\"ok\",device=\"nvme0\"}" = "12x60";
        "smartctl_device_temperature{instance=\"bad\",device=\"nvme0\",temperature_type=\"current\"}" =
          "71x60";
        "smartctl_device_temperature{instance=\"ok\",device=\"nvme0\",temperature_type=\"current\"}" =
          "41x60";
        "up{job=\"smartctl\",instance=\"bad\"}" = "0x60";
        "up{job=\"smartctl\",instance=\"ok\"}" = "1x60";
        "node_zfs_zpool_state{instance=\"bad\",zpool=\"tank\",state=\"degraded\"}" = "1x60";
        "node_zfs_zpool_state{instance=\"bad\",zpool=\"tank\",state=\"online\"}" = "0x60";
        "node_zfs_zpool_state{instance=\"ok\",zpool=\"tank\",state=\"online\"}" = "1x60";
        "node_zfs_zpool_state{instance=\"ok\",zpool=\"tank\",state=\"degraded\"}" = "0x60";
      };
      alert_rule_test = [
        (fires "40m" "DiskSmartFailing"
          {
            severity = "critical";
            instance = "bad";
            device = "sda";
          }
          {
            summary = "Disk sda on bad reports that it is failing";
            description = "Its SMART self-assessment failed. Make sure backups are current and replace the disk soon: Longhorn keeps replicas on other nodes, but this node's local data is at risk.";
          }
        )
        (fires "40m" "DiskCriticalWarning"
          {
            severity = "critical";
            instance = "bad";
            device = "nvme0";
          }
          {
            summary = "Disk nvme0 on bad raised an NVMe critical warning";
            description = "Check it with: sudo smartctl -a /dev/nvme0 on the node.";
          }
        )
        (fires "25h" "DiskSectorsGrowing"
          {
            severity = "warning";
            instance = "bad";
            device = "sdb";
            attribute_name = "Reallocated_Sector_Ct";
            attribute_value_type = "raw";
          }
          {
            summary = "Disk sdb on bad has new bad sectors or media errors";
            description = "Its count of bad sectors or media errors grew in the last day. One-offs happen; if it keeps growing, replace the disk.";
          }
        )
        (fires "40m" "DiskWornOut"
          {
            severity = "warning";
            instance = "bad";
            device = "nvme0";
          }
          {
            summary = "Disk nvme0 on bad has used 93% of its rated endurance";
            description = "SSDs wear out with writes. Plan its replacement.";
          }
        )
        (fires "40m" "DiskHot"
          {
            severity = "warning";
            instance = "bad";
            device = "nvme0";
            temperature_type = "current";
          }
          {
            summary = "Disk nvme0 on bad is at 71°C";
            description = "Over 60°C for 30 minutes: check the machine's airflow. Heat shortens a disk's life and can throttle it.";
          }
        )
        (fires "40m" "ZfsPoolUnhealthy"
          {
            severity = "critical";
            instance = "bad";
            zpool = "tank";
            state = "degraded";
          }
          {
            summary = "ZFS pool tank on bad is degraded";
            description = "A disk is missing or failing. Check: sudo zpool status tank on the node, then replace the disk (docs: NAS).";
          }
        )
        (fires "40m" "DiskHealthUnknown"
          {
            severity = "warning";
            instance = "bad";
            job = "smartctl";
          }
          {
            summary = "Disk health of bad is unknown";
            description = "Prometheus can't reach the node's smartctl exporter. Check: systemctl status prometheus-smartctl-exporter on the node.";
          }
        )
      ];
    }
    {
      # 2 s per flush (the real failure mode) fires; 5 ms per flush doesn't.
      interval = "1m";
      input_series = series {
        "node_disk_flush_requests_time_seconds_total{instance=\"slow:9100\",device=\"sda\"}" = "0+120x30";
        "node_disk_flush_requests_total{instance=\"slow:9100\",device=\"sda\"}" = "0+60x30";
        "node_disk_flush_requests_time_seconds_total{instance=\"fast:9100\",device=\"nvme0n1\"}" =
          "0+0.3x30";
        "node_disk_flush_requests_total{instance=\"fast:9100\",device=\"nvme0n1\"}" = "0+60x30";
      };
      alert_rule_test = [
        (fires "25m" "NodeDiskFlushSlow"
          {
            severity = "warning";
            instance = "slow:9100";
            device = "sda";
          }
          {
            summary = "Disk sda on slow:9100 takes 2s per cache flush";
            description = "Average flush latency has been over 500 ms for 15 minutes. Everything that fsyncs on this node (k3s, databases) stalls; consider replacing the disk.";
          }
        )
      ];
    }
    {
      # Last success 27 h ago: fires. Recent success: doesn't. Unrelated
      # CronJobs: don't. (Series start at t=0, i.e. Unix time 0; values are
      # timestamps. Sampled every minute: a series is stale 5 min after its
      # last sample, which would reset `for`.)
      interval = "1m";
      input_series = series {
        "kube_cronjob_status_last_successful_time{namespace=\"longhorn-system\",cronjob=\"backup-offsite-copy\"}" =
          "0x1700";
        "kube_cronjob_status_last_successful_time{namespace=\"longhorn-system\",cronjob=\"backup-daily\"}" =
          "0+60x1700";
        "kube_cronjob_status_last_successful_time{namespace=\"other\",cronjob=\"unrelated\"}" = "0x1700";
      };
      alert_rule_test = [
        (fires "27h" "BackupNotRecent"
          {
            severity = "critical";
            namespace = "longhorn-system";
            cronjob = "backup-offsite-copy";
          }
          {
            summary = "backup-offsite-copy hasn't succeeded for 1d 3h 0m 0s";
            description = "The last successful run of longhorn-system/backup-offsite-copy is more than 26 hours old. Check: kubectl -n longhorn-system get jobs";
          }
        )
      ];
    }
    {
      # Created 27 h ago and never succeeded: fires; one that succeeded doesn't.
      interval = "1m";
      input_series = series {
        "kube_cronjob_created{namespace=\"longhorn-system\",cronjob=\"backup-daily\"}" = "0x1700";
        "kube_cronjob_created{namespace=\"longhorn-system\",cronjob=\"backup-offsite-copy\"}" = "0x1700";
        "kube_cronjob_status_last_successful_time{namespace=\"longhorn-system\",cronjob=\"backup-offsite-copy\"}" =
          "0+60x1700";
      };
      alert_rule_test = [
        (fires "27h" "BackupNeverSucceeded" {
          severity = "critical";
          namespace = "longhorn-system";
          cronjob = "backup-daily";
        } { summary = "backup-daily has existed for over a day without a successful run"; })
      ];
    }
    {
      # Robustness: 1 healthy, 2 degraded, 3 faulted.
      interval = "1m";
      input_series = series {
        "longhorn_volume_robustness{volume=\"pvc-a\",pvc=\"data\",pvc_namespace=\"myapp\"}" = "2x30";
        "longhorn_volume_robustness{volume=\"pvc-b\",pvc=\"db\",pvc_namespace=\"myapp\"}" = "3x30";
        "longhorn_volume_robustness{volume=\"pvc-c\",pvc=\"ok\",pvc_namespace=\"myapp\"}" = "1x30";
      };
      alert_rule_test = [
        (fires "20m" "LonghornVolumeDegraded"
          {
            severity = "warning";
            volume = "pvc-a";
            pvc = "data";
            pvc_namespace = "myapp";
          }
          {
            summary = "Longhorn volume pvc-a (myapp/data) is degraded";
            description = "It has fewer healthy replicas than configured. Longhorn rebuilds them if a node has room; check the Longhorn UI.";
          }
        )
        (fires "5m" "LonghornVolumeFaulted" {
          severity = "critical";
          volume = "pvc-b";
          pvc = "db";
          pvc_namespace = "myapp";
        } { summary = "Longhorn volume pvc-b (myapp/db) is faulted: no healthy replica"; })
      ];
    }
    {
      # Expires in 10 days (fires) vs 60 days (doesn't). t=0 is Unix time 0.
      interval = "1m";
      input_series = series {
        "certmanager_certificate_expiration_timestamp_seconds{namespace=\"wireguard-system\",name=\"sso-tls\"}" =
          "864000x200";
        "certmanager_certificate_expiration_timestamp_seconds{namespace=\"signal-proxy\",name=\"signal-proxy-tls\"}" =
          "5184000x200";
      };
      alert_rule_test = [
        (fires "2h" "CertificateExpiringSoon" {
          severity = "warning";
          namespace = "wireguard-system";
          name = "sso-tls";
        } { summary = "Certificate wireguard-system/sso-tls expires in 9d 22h 0m 0s"; })
      ];
    }
    {
      # Longhorn OutOfSync is expected (manual sync); other apps alert.
      interval = "1m";
      input_series = series {
        "argocd_app_info{name=\"longhorn\",sync_status=\"OutOfSync\",health_status=\"Healthy\"}" = "1x60";
        "argocd_app_info{name=\"pihole\",sync_status=\"OutOfSync\",health_status=\"Healthy\"}" = "1x60";
        "argocd_app_info{name=\"nextcloud\",sync_status=\"Synced\",health_status=\"Degraded\"}" = "1x60";
      };
      alert_rule_test = [
        (fires "40m" "ArgoAppOutOfSync" {
          severity = "warning";
          name = "pihole";
          sync_status = "OutOfSync";
          health_status = "Healthy";
        } { summary = "Argo CD app pihole has been OutOfSync for 30 minutes"; })
        (fires "20m" "ArgoAppDegraded" {
          severity = "warning";
          name = "nextcloud";
          sync_status = "Synced";
          health_status = "Degraded";
        } { summary = "Argo CD app nextcloud is Degraded"; })
      ];
    }
    {
      # A comparison error (sync Unknown) alerts after 30 minutes, Longhorn
      # included; Progressing alerts after an hour, not before.
      interval = "1m";
      input_series = series {
        "argocd_app_info{name=\"longhorn\",sync_status=\"Unknown\",health_status=\"Healthy\"}" = "1x90";
        "argocd_app_info{name=\"pihole\",sync_status=\"Synced\",health_status=\"Progressing\"}" = "1x90";
      };
      alert_rule_test = [
        {
          eval_time = "20m";
          alertname = "ArgoAppSyncUnknown";
          exp_alerts = [ ];
        }
        (fires "40m" "ArgoAppSyncUnknown" {
          severity = "warning";
          name = "longhorn";
          sync_status = "Unknown";
          health_status = "Healthy";
        } { summary = "Argo CD can't tell whether app longhorn is in sync (a comparison error?)"; })
        {
          eval_time = "50m";
          alertname = "ArgoAppProgressingTooLong";
          exp_alerts = [ ];
        }
        (fires "70m" "ArgoAppProgressingTooLong" {
          severity = "warning";
          name = "pihole";
          sync_status = "Synced";
          health_status = "Progressing";
        } { summary = "Argo CD app pihole has been Progressing for an hour"; })
      ];
    }
    {
      # Flux: a failing app and unreadable git alert; a suspended Longhorn
      # and a ready app don't.
      interval = "1m";
      input_series = series {
        "gotk_resource_info{customresource_kind=\"Kustomization\",name=\"longhorn\",ready=\"True\",suspended=\"true\"}" =
          "1x60";
        "gotk_resource_info{customresource_kind=\"Kustomization\",name=\"pihole\",ready=\"True\",suspended=\"false\"}" =
          "1x60";
        "gotk_resource_info{customresource_kind=\"Kustomization\",name=\"nextcloud\",ready=\"False\",suspended=\"false\"}" =
          "1x60";
        "gotk_resource_info{customresource_kind=\"GitRepository\",name=\"nixlab\",ready=\"False\"}" =
          "1x60";
      };
      alert_rule_test = [
        {
          eval_time = "20m";
          alertname = "FluxNotReady";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                customresource_kind = "Kustomization";
                name = "nextcloud";
                ready = "False";
                suspended = "false";
              };
              exp_annotations.summary = "Flux Kustomization nextcloud isn't ready";
            }
            {
              exp_labels = {
                severity = "warning";
                customresource_kind = "GitRepository";
                name = "nixlab";
                ready = "False";
              };
              exp_annotations.summary = "Flux GitRepository nixlab isn't ready";
            }
          ];
        }
      ];
    }
    {
      # Node a's last upgrade failed and ran at t=0 (4 days before eval);
      # node b's succeeded recently. t=0 is Unix time 0.
      interval = "1h";
      input_series = series {
        "nixlab_upgrade_success{instance=\"a\"}" = "0x100";
        "nixlab_upgrade_success{instance=\"b\"}" = "1x100";
        "nixlab_upgrade_last_run_timestamp_seconds{instance=\"a\"}" = "0x100";
        "nixlab_upgrade_last_run_timestamp_seconds{instance=\"b\"}" = "300000x100";
        # Node c deploys continuously: no commit for 4 days isn't a stall.
        "nixlab_upgrade_last_run_timestamp_seconds{instance=\"c\",mode=\"continuous\"}" = "0x100";
      };
      alert_rule_test = [
        (fires "1h" "NixlabUpgradeFailed" {
          severity = "warning";
          instance = "a";
        } { summary = "The nightly upgrade failed on a (journalctl -u nixos-upgrade)"; })
        (fires "96h" "NixlabUpgradeNotRunning" {
          severity = "warning";
          instance = "a";
        } { summary = "a hasn't run its nightly upgrade for 3 days"; })
      ];
    }
    {
      # The gated rollout: node h is held (an earlier node failed), node s
      # has skipped 3 runs in a row, node w skipped twice, node ok is fine.
      interval = "1h";
      input_series = [
        {
          series = ''nixlab_upgrade_held{instance="h"}'';
          values = "1x10";
        }
        {
          series = ''nixlab_upgrade_held{instance="ok"}'';
          values = "0x10";
        }
        {
          series = ''nixlab_upgrade_skipped_runs{instance="s"}'';
          values = "3x10";
        }
        {
          series = ''nixlab_upgrade_skipped_runs{instance="w"}'';
          values = "2x10";
        }
        {
          series = ''nixlab_upgrade_skipped_runs{instance="ok"}'';
          values = "0x10";
        }
      ];
      alert_rule_test = [
        {
          eval_time = "1h";
          alertname = "NixlabUpgradeHeld";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                instance = "h";
              };
              exp_annotations = {
                summary = "The nightly upgrade is held on h: a node before it failed its upgrade";
                description = "Later nodes don't upgrade until it succeeds. Fix the failing node (NixlabUpgradeFailed, journalctl -u nixos-upgrade), or upgrade anyway: nixlab upgrade --force.";
              };
            }
          ];
        }
        {
          eval_time = "1h";
          alertname = "NixlabUpgradeSkipped";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                instance = "s";
              };
              exp_annotations = {
                summary = "s has skipped its nightly upgrade 3 times in a row";
                description = "It waited too long for the nodes before it (not Ready, still upgrading), or its pods couldn't leave before a reboot. journalctl -u nixos-upgrade says which.";
              };
            }
          ];
        }
      ];
    }
    {
      # Per-app backups: an out-of-sync volume fires after an hour; a synced
      # one, and one out of sync for only half an hour, don't.
      interval = "1m";
      input_series = series {
        "volsync_volume_out_of_sync{method=\"restic\",obj_name=\"data\",obj_namespace=\"bad\",role=\"source\"}" =
          "1x90";
        "volsync_volume_out_of_sync{method=\"restic\",obj_name=\"data\",obj_namespace=\"ok\",role=\"source\"}" =
          "0x90";
        "volsync_volume_out_of_sync{method=\"restic\",obj_name=\"data\",obj_namespace=\"brief\",role=\"source\"}" =
          "0x60 1x30";
      };
      alert_rule_test = [
        (fires "80m" "AppBackupOutOfSync"
          {
            severity = "critical";
            method = "restic";
            obj_name = "data";
            obj_namespace = "bad";
            role = "source";
          }
          {
            summary = "The per-app backup of bad/data is out of date";
            description = "Its last scheduled backup failed or didn't finish in time. Check: kubectl -n bad describe replicationsource data";
          }
        )
      ];
    }
    # A NixOS image the node doesn't have yet (ErrImageNeverPull).
    {
      interval = "1m";
      input_series = series {
        "kube_pod_container_status_waiting_reason{namespace=\"nextcloud\",pod=\"nextcloud-1\",container=\"nextcloud\",reason=\"ErrImageNeverPull\"}" =
          "1x30";
        "kube_pod_container_status_waiting_reason{namespace=\"web\",pod=\"web-1\",container=\"web\",reason=\"ContainerCreating\"}" =
          "1x30";
      };
      alert_rule_test = [
        (fires "25m" "NixlabCatalogImageMissing"
          {
            severity = "warning";
            namespace = "nextcloud";
            pod = "nextcloud-1";
            container = "nextcloud";
            reason = "ErrImageNeverPull";
          }
          {
            summary = "nextcloud/nextcloud-1: its catalog image isn't on its node yet: run nix run .#upgrade (or wait for the nightly upgrade)";
          }
        )
      ];
    }
    {
      # Longhorn: a backup in state Error (4) fires right away, a completed
      # one (3) doesn't; a disk 90% full fires after 30 minutes, one half
      # full doesn't. cert-manager: a certificate not ready for an hour
      # fires, a ready one doesn't. A native app down for 5 minutes fires,
      # a running one doesn't.
      interval = "1m";
      input_series = series {
        "longhorn_backup_state{backup=\"backup-bad\",volume=\"pvc-1\"}" = "4x90";
        "longhorn_backup_state{backup=\"backup-ok\",volume=\"pvc-2\"}" = "3x90";
        "longhorn_disk_usage_bytes{node=\"n1\",disk=\"default-disk\"}" = "90x90";
        "longhorn_disk_capacity_bytes{node=\"n1\",disk=\"default-disk\"}" = "100x90";
        "longhorn_disk_usage_bytes{node=\"n2\",disk=\"default-disk\"}" = "50x90";
        "longhorn_disk_capacity_bytes{node=\"n2\",disk=\"default-disk\"}" = "100x90";
        "certmanager_certificate_ready_status{namespace=\"web\",name=\"bad-tls\",condition=\"False\"}" =
          "1x90";
        "certmanager_certificate_ready_status{namespace=\"web\",name=\"ok-tls\",condition=\"False\"}" =
          "0x90";
        "certmanager_certificate_ready_status{namespace=\"web\",name=\"ok-tls\",condition=\"True\"}" =
          "1x90";
        "nixlab_native_app_up{instance=\"box\",app=\"kuma\",unit=\"podman-kuma.service\"}" = "0x90";
        "nixlab_native_app_up{instance=\"box\",app=\"jelly\",unit=\"jelly.service\"}" = "1x90";
      };
      alert_rule_test = [
        (fires "1m" "LonghornBackupFailed" {
          severity = "warning";
          backup = "backup-bad";
          volume = "pvc-1";
        } { summary = "Longhorn backup backup-bad of volume pvc-1 is in state Error"; })
        {
          eval_time = "20m";
          alertname = "LonghornDiskAlmostFull";
          exp_alerts = [ ];
        }
        (fires "40m" "LonghornDiskAlmostFull" {
          severity = "warning";
          node = "n1";
          disk = "default-disk";
        } { summary = "Longhorn disk on n1 is 90% full"; })
        {
          eval_time = "50m";
          alertname = "CertificateNotReady";
          exp_alerts = [ ];
        }
        (fires "70m" "CertificateNotReady" {
          severity = "warning";
          namespace = "web";
          name = "bad-tls";
          condition = "False";
        } { summary = "Certificate web/bad-tls isn't ready"; })
        {
          eval_time = "3m";
          alertname = "NixlabNativeAppDown";
          exp_alerts = [ ];
        }
        (fires "10m" "NixlabNativeAppDown" {
          severity = "critical";
          instance = "box";
          app = "kuma";
          unit = "podman-kuma.service";
        } { summary = "Native app kuma isn't running on box (systemctl status podman-kuma.service)"; })
      ];
    }
  ];
}
