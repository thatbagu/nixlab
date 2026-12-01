# promtool unit tests for modules/k8s/platform/core/monitoring-rules-essential.nix
# (given the scrape jobs "longhorn" and "cert-manager": tests/unit/monitoring.nix).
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
      interval = "1m";
      input_series = series {
        "up{job=\"node-exporter\",instance=\"a:9100\"}" = "0x30";
        "up{job=\"node-exporter\",instance=\"b:9100\"}" = "1x30";
        "node_filesystem_avail_bytes{instance=\"a\",mountpoint=\"/persist\",fstype=\"btrfs\"}" = "5x60";
        "node_filesystem_size_bytes{instance=\"a\",mountpoint=\"/persist\",fstype=\"btrfs\"}" = "100x60";
        "node_filesystem_avail_bytes{instance=\"a\",mountpoint=\"/run\",fstype=\"tmpfs\"}" = "1x60";
        "node_filesystem_size_bytes{instance=\"a\",mountpoint=\"/run\",fstype=\"tmpfs\"}" = "100x60";
        "kube_node_status_condition{node=\"w1\",condition=\"Ready\",status=\"true\"}" = "0x30";
        "kube_job_failed{namespace=\"myapp\",job_name=\"dump-1\"}" = "1x30";
      };
      alert_rule_test = [
        (fires "5m" "Watchdog" { severity = "none"; } {
          summary = "Alerting works (feeds the dead man's switch)";
        })
        (fires "15m" "TargetDown" {
          severity = "warning";
          job = "node-exporter";
          instance = "a:9100";
        } { summary = "node-exporter on a:9100 can't be scraped"; })
        (fires "40m" "NodeFilesystemAlmostFull" {
          severity = "warning";
          instance = "a";
          mountpoint = "/persist";
          fstype = "btrfs";
        } { summary = "/persist on a has 5% left"; })
        (fires "20m" "KubeNodeNotReady" {
          severity = "critical";
          node = "w1";
          condition = "Ready";
          status = "true";
        } { summary = "Node w1 isn't Ready"; })
        (fires "20m" "KubeJobFailed" {
          severity = "warning";
          namespace = "myapp";
          job_name = "dump-1";
        } { summary = "Job myapp/dump-1 failed"; })
      ];
    }
    {
      # Scheduled jobs: ddns-1 failed (started t=60), and the CronJob
      # succeeded later (t=600): no alert. backup-1 failed (t=60), its
      # CronJob last succeeded before that (t=10): alert.
      interval = "1m";
      input_series = series {
        "kube_job_failed{namespace=\"dns\",job_name=\"ddns-1\"}" = "1x30";
        "kube_job_status_start_time{namespace=\"dns\",job_name=\"ddns-1\"}" = "60x30";
        "kube_job_owner{namespace=\"dns\",job_name=\"ddns-1\",owner_kind=\"CronJob\",owner_name=\"ddns\"}" =
          "1x30";
        "kube_cronjob_status_last_successful_time{namespace=\"dns\",cronjob=\"ddns\"}" = "600x30";
        "kube_job_failed{namespace=\"b\",job_name=\"backup-1\"}" = "1x30";
        "kube_job_status_start_time{namespace=\"b\",job_name=\"backup-1\"}" = "60x30";
        "kube_job_owner{namespace=\"b\",job_name=\"backup-1\",owner_kind=\"CronJob\",owner_name=\"backup\"}" =
          "1x30";
        "kube_cronjob_status_last_successful_time{namespace=\"b\",cronjob=\"backup\"}" = "10x30";
      };
      alert_rule_test = [
        (fires "20m" "KubeJobFailed" {
          severity = "warning";
          namespace = "b";
          job_name = "backup-1";
        } { summary = "Job b/backup-1 failed"; })
      ];
    }
    {
      # The pipeline's own health: cert-manager's scrape job finds nothing
      # (longhorn's does), Telegram fails half its notifications (the
      # webhook none), a rule group fails, Prometheus can't reload its
      # configuration (Alertmanager can); a node's backup unit failed.
      interval = "1m";
      input_series = series {
        "up{job=\"longhorn\",instance=\"10.42.0.5:9500\"}" = "1x30";
        "alertmanager_notifications_total{job=\"alertmanager\",integration=\"telegram\"}" = "0+10x30";
        "alertmanager_notifications_failed_total{job=\"alertmanager\",integration=\"telegram\",reason=\"clientError\"}" =
          "0+5x30";
        "alertmanager_notifications_total{job=\"alertmanager\",integration=\"webhook\"}" = "0+10x30";
        "alertmanager_notifications_failed_total{job=\"alertmanager\",integration=\"webhook\",reason=\"clientError\"}" =
          "0x30";
        "prometheus_rule_evaluation_failures_total{job=\"prometheus\",rule_group=\"nixlab.gitops\"}" =
          "0+1x30";
        "prometheus_config_last_reload_successful{job=\"prometheus\",instance=\"localhost:9090\"}" = "0x30";
        "alertmanager_config_last_reload_successful{job=\"alertmanager\",instance=\"am:9093\"}" = "1x30";
        "node_systemd_unit_state{instance=\"a\",name=\"restic-backups-nas.service\",state=\"failed\",type=\"simple\"}" =
          "1x30";
        "node_systemd_unit_state{instance=\"a\",name=\"sshd.service\",state=\"failed\",type=\"simple\"}" =
          "0x30";
      };
      alert_rule_test = [
        (fires "20m" "ScrapeJobMissing" {
          severity = "warning";
          job = "cert-manager";
        } { summary = "Prometheus finds nothing to scrape for cert-manager (its alerts can't fire)"; })
        (fires "20m" "AlertmanagerFailedToSendAlerts" {
          severity = "warning";
          integration = "telegram";
        } { summary = "Alertmanager fails to send 50% of its telegram notifications"; })
        (fires "20m" "PrometheusRuleFailures" {
          severity = "critical";
          job = "prometheus";
          rule_group = "nixlab.gitops";
        } { summary = "Prometheus fails to evaluate rules in nixlab.gitops"; })
        (fires "20m" "PrometheusConfigReloadFailed" {
          severity = "warning";
          job = "prometheus";
          instance = "localhost:9090";
        } { summary = "Prometheus can't load its new configuration (it keeps the old one)"; })
        {
          eval_time = "20m";
          alertname = "AlertmanagerConfigReloadFailed";
          exp_alerts = [ ];
        }
        {
          eval_time = "10m";
          alertname = "NodeSystemdUnitFailed";
          exp_alerts = [ ];
        }
        (fires "20m" "NodeSystemdUnitFailed"
          {
            severity = "warning";
            instance = "a";
            name = "restic-backups-nas.service";
            state = "failed";
            type = "simple";
          }
          {
            summary = "restic-backups-nas.service failed on a (systemctl status restic-backups-nas.service)";
          }
        )
      ];
    }
    {
      # Node a's memory is 4% free for 20 minutes (b's half); a pod
      # crash-loops; a volume is 5% free for 40 minutes (another half).
      interval = "1m";
      input_series = series {
        "node_memory_MemAvailable_bytes{instance=\"a\"}" = "4x60";
        "node_memory_MemTotal_bytes{instance=\"a\"}" = "100x60";
        "node_memory_MemAvailable_bytes{instance=\"b\"}" = "50x60";
        "node_memory_MemTotal_bytes{instance=\"b\"}" = "100x60";
        "kube_pod_container_status_waiting_reason{namespace=\"web\",pod=\"api-1\",container=\"api\",reason=\"CrashLoopBackOff\"}" =
          "1x60";
        "kube_pod_container_status_waiting_reason{namespace=\"web\",pod=\"ok-1\",container=\"ok\",reason=\"CrashLoopBackOff\"}" =
          "0x60";
        "kubelet_volume_stats_available_bytes{namespace=\"web\",persistentvolumeclaim=\"full\"}" = "5x60";
        "kubelet_volume_stats_capacity_bytes{namespace=\"web\",persistentvolumeclaim=\"full\"}" = "100x60";
        "kubelet_volume_stats_available_bytes{namespace=\"web\",persistentvolumeclaim=\"roomy\"}" = "50x60";
        "kubelet_volume_stats_capacity_bytes{namespace=\"web\",persistentvolumeclaim=\"roomy\"}" = "100x60";
      };
      alert_rule_test = [
        {
          eval_time = "10m";
          alertname = "NodeMemoryAlmostFull";
          exp_alerts = [ ];
        }
        (fires "20m" "NodeMemoryAlmostFull" {
          severity = "warning";
          instance = "a";
        } { summary = "a has 4% of its memory left"; })
        {
          eval_time = "10m";
          alertname = "KubePodCrashLooping";
          exp_alerts = [ ];
        }
        (fires "20m" "KubePodCrashLooping" {
          severity = "warning";
          namespace = "web";
          pod = "api-1";
          container = "api";
          reason = "CrashLoopBackOff";
        } { summary = "web/api-1 (api) is crash-looping"; })
        {
          eval_time = "20m";
          alertname = "KubePersistentVolumeAlmostFull";
          exp_alerts = [ ];
        }
        (fires "40m" "KubePersistentVolumeAlmostFull" {
          severity = "warning";
          namespace = "web";
          persistentvolumeclaim = "full";
        } { summary = "Volume web/full has 5% left"; })
      ];
    }
  ];
}
