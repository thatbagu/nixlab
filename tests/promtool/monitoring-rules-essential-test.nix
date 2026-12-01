# promtool unit tests for modules/k8s/platform/core/monitoring-rules-essential.nix
# (given the scrape jobs "longhorn" and "cert-manager": tests/unit/monitoring.nix).
{
  rule_files = [ "rules.yaml" ];
  evaluation_interval = "1m";
  tests = [
    {
      interval = "1m";
      input_series = [
        {
          series = ''up{job="node-exporter",instance="a:9100"}'';
          values = "0x30";
        }
        {
          series = ''up{job="node-exporter",instance="b:9100"}'';
          values = "1x30";
        }
        {
          series = ''node_filesystem_avail_bytes{instance="a",mountpoint="/persist",fstype="btrfs"}'';
          values = "5x60";
        }
        {
          series = ''node_filesystem_size_bytes{instance="a",mountpoint="/persist",fstype="btrfs"}'';
          values = "100x60";
        }
        {
          series = ''node_filesystem_avail_bytes{instance="a",mountpoint="/run",fstype="tmpfs"}'';
          values = "1x60";
        }
        {
          series = ''node_filesystem_size_bytes{instance="a",mountpoint="/run",fstype="tmpfs"}'';
          values = "100x60";
        }
        {
          series = ''kube_node_status_condition{node="w1",condition="Ready",status="true"}'';
          values = "0x30";
        }
        {
          series = ''kube_job_failed{namespace="myapp",job_name="dump-1"}'';
          values = "1x30";
        }
      ];
      alert_rule_test = [
        {
          eval_time = "5m";
          alertname = "Watchdog";
          exp_alerts = [
            {
              exp_labels.severity = "none";
              exp_annotations.summary = "Alerting works (feeds the dead man's switch)";
            }
          ];
        }
        {
          eval_time = "15m";
          alertname = "TargetDown";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                job = "node-exporter";
                instance = "a:9100";
              };
              exp_annotations.summary = "node-exporter on a:9100 can't be scraped";
            }
          ];
        }
        {
          eval_time = "40m";
          alertname = "NodeFilesystemAlmostFull";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                instance = "a";
                mountpoint = "/persist";
                fstype = "btrfs";
              };
              exp_annotations.summary = "/persist on a has 5% left";
            }
          ];
        }
        {
          eval_time = "20m";
          alertname = "KubeNodeNotReady";
          exp_alerts = [
            {
              exp_labels = {
                severity = "critical";
                node = "w1";
                condition = "Ready";
                status = "true";
              };
              exp_annotations.summary = "Node w1 isn't Ready";
            }
          ];
        }
        {
          eval_time = "20m";
          alertname = "KubeJobFailed";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                namespace = "myapp";
                job_name = "dump-1";
              };
              exp_annotations.summary = "Job myapp/dump-1 failed";
            }
          ];
        }
      ];
    }
    {
      # Scheduled jobs: ddns-1 failed (started t=60), and the CronJob
      # succeeded later (t=600): no alert. backup-1 failed (t=60), its
      # CronJob last succeeded before that (t=10): alert.
      interval = "1m";
      input_series = [
        {
          series = ''kube_job_failed{namespace="dns",job_name="ddns-1"}'';
          values = "1x30";
        }
        {
          series = ''kube_job_status_start_time{namespace="dns",job_name="ddns-1"}'';
          values = "60x30";
        }
        {
          series = ''kube_job_owner{namespace="dns",job_name="ddns-1",owner_kind="CronJob",owner_name="ddns"}'';
          values = "1x30";
        }
        {
          series = ''kube_cronjob_status_last_successful_time{namespace="dns",cronjob="ddns"}'';
          values = "600x30";
        }
        {
          series = ''kube_job_failed{namespace="b",job_name="backup-1"}'';
          values = "1x30";
        }
        {
          series = ''kube_job_status_start_time{namespace="b",job_name="backup-1"}'';
          values = "60x30";
        }
        {
          series = ''kube_job_owner{namespace="b",job_name="backup-1",owner_kind="CronJob",owner_name="backup"}'';
          values = "1x30";
        }
        {
          series = ''kube_cronjob_status_last_successful_time{namespace="b",cronjob="backup"}'';
          values = "10x30";
        }
      ];
      alert_rule_test = [
        {
          eval_time = "20m";
          alertname = "KubeJobFailed";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                namespace = "b";
                job_name = "backup-1";
              };
              exp_annotations.summary = "Job b/backup-1 failed";
            }
          ];
        }
      ];
    }
    {
      # The pipeline's own health: cert-manager's scrape job finds nothing
      # (longhorn's does), Telegram fails half its notifications (the
      # webhook none), a rule group fails, Prometheus can't reload its
      # configuration (Alertmanager can); a node's backup unit failed.
      interval = "1m";
      input_series = [
        {
          series = ''up{job="longhorn",instance="10.42.0.5:9500"}'';
          values = "1x30";
        }
        {
          series = ''alertmanager_notifications_total{job="alertmanager",integration="telegram"}'';
          values = "0+10x30";
        }
        {
          series = ''alertmanager_notifications_failed_total{job="alertmanager",integration="telegram",reason="clientError"}'';
          values = "0+5x30";
        }
        {
          series = ''alertmanager_notifications_total{job="alertmanager",integration="webhook"}'';
          values = "0+10x30";
        }
        {
          series = ''alertmanager_notifications_failed_total{job="alertmanager",integration="webhook",reason="clientError"}'';
          values = "0x30";
        }
        {
          series = ''prometheus_rule_evaluation_failures_total{job="prometheus",rule_group="nixlab.gitops"}'';
          values = "0+1x30";
        }
        {
          series = ''prometheus_config_last_reload_successful{job="prometheus",instance="localhost:9090"}'';
          values = "0x30";
        }
        {
          series = ''alertmanager_config_last_reload_successful{job="alertmanager",instance="am:9093"}'';
          values = "1x30";
        }
        {
          series = ''node_systemd_unit_state{instance="a",name="restic-backups-nas.service",state="failed",type="simple"}'';
          values = "1x30";
        }
        {
          series = ''node_systemd_unit_state{instance="a",name="sshd.service",state="failed",type="simple"}'';
          values = "0x30";
        }
      ];
      alert_rule_test = [
        {
          eval_time = "20m";
          alertname = "ScrapeJobMissing";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                job = "cert-manager";
              };
              exp_annotations.summary = "Prometheus finds nothing to scrape for cert-manager (its alerts can't fire)";
            }
          ];
        }
        {
          eval_time = "20m";
          alertname = "AlertmanagerFailedToSendAlerts";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                integration = "telegram";
              };
              exp_annotations.summary = "Alertmanager fails to send 50% of its telegram notifications";
            }
          ];
        }
        {
          eval_time = "20m";
          alertname = "PrometheusRuleFailures";
          exp_alerts = [
            {
              exp_labels = {
                severity = "critical";
                job = "prometheus";
                rule_group = "nixlab.gitops";
              };
              exp_annotations.summary = "Prometheus fails to evaluate rules in nixlab.gitops";
            }
          ];
        }
        {
          eval_time = "20m";
          alertname = "PrometheusConfigReloadFailed";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                job = "prometheus";
                instance = "localhost:9090";
              };
              exp_annotations.summary = "Prometheus can't load its new configuration (it keeps the old one)";
            }
          ];
        }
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
        {
          eval_time = "20m";
          alertname = "NodeSystemdUnitFailed";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                instance = "a";
                name = "restic-backups-nas.service";
                state = "failed";
                type = "simple";
              };
              exp_annotations.summary = "restic-backups-nas.service failed on a (systemctl status restic-backups-nas.service)";
            }
          ];
        }
      ];
    }
    {
      # Node a's memory is 4% free for 20 minutes (b's half); a pod
      # crash-loops; a volume is 5% free for 40 minutes (another half).
      interval = "1m";
      input_series = [
        {
          series = ''node_memory_MemAvailable_bytes{instance="a"}'';
          values = "4x60";
        }
        {
          series = ''node_memory_MemTotal_bytes{instance="a"}'';
          values = "100x60";
        }
        {
          series = ''node_memory_MemAvailable_bytes{instance="b"}'';
          values = "50x60";
        }
        {
          series = ''node_memory_MemTotal_bytes{instance="b"}'';
          values = "100x60";
        }
        {
          series = ''kube_pod_container_status_waiting_reason{namespace="web",pod="api-1",container="api",reason="CrashLoopBackOff"}'';
          values = "1x60";
        }
        {
          series = ''kube_pod_container_status_waiting_reason{namespace="web",pod="ok-1",container="ok",reason="CrashLoopBackOff"}'';
          values = "0x60";
        }
        {
          series = ''kubelet_volume_stats_available_bytes{namespace="web",persistentvolumeclaim="full"}'';
          values = "5x60";
        }
        {
          series = ''kubelet_volume_stats_capacity_bytes{namespace="web",persistentvolumeclaim="full"}'';
          values = "100x60";
        }
        {
          series = ''kubelet_volume_stats_available_bytes{namespace="web",persistentvolumeclaim="roomy"}'';
          values = "50x60";
        }
        {
          series = ''kubelet_volume_stats_capacity_bytes{namespace="web",persistentvolumeclaim="roomy"}'';
          values = "100x60";
        }
      ];
      alert_rule_test = [
        {
          eval_time = "10m";
          alertname = "NodeMemoryAlmostFull";
          exp_alerts = [ ];
        }
        {
          eval_time = "20m";
          alertname = "NodeMemoryAlmostFull";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                instance = "a";
              };
              exp_annotations.summary = "a has 4% of its memory left";
            }
          ];
        }
        {
          eval_time = "10m";
          alertname = "KubePodCrashLooping";
          exp_alerts = [ ];
        }
        {
          eval_time = "20m";
          alertname = "KubePodCrashLooping";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                namespace = "web";
                pod = "api-1";
                container = "api";
                reason = "CrashLoopBackOff";
              };
              exp_annotations.summary = "web/api-1 (api) is crash-looping";
            }
          ];
        }
        {
          eval_time = "20m";
          alertname = "KubePersistentVolumeAlmostFull";
          exp_alerts = [ ];
        }
        {
          eval_time = "40m";
          alertname = "KubePersistentVolumeAlmostFull";
          exp_alerts = [
            {
              exp_labels = {
                severity = "warning";
                namespace = "web";
                persistentvolumeclaim = "full";
              };
              exp_annotations.summary = "Volume web/full has 5% left";
            }
          ];
        }
      ];
    }
  ];
}
