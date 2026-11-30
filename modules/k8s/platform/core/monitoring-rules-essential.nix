# Essential alerts for the light monitoring flavor. The full flavor gets these
# (and many more) from kube-prometheus-stack's default rules. Plain data like
# monitoring-rules.nix, given the scrape jobs nixlab configures (job names,
# for ScrapeJobMissing); `nix flake check` runs their unit tests too.
{ scrapeJobs }:
{
  groups = [
    {
      name = "essential.pipeline";
      rules = [
        {
          # Always firing: Alertmanager forwards it to the dead man's switch.
          alert = "Watchdog";
          expr = "vector(1)";
          labels.severity = "none";
          annotations.summary = "Alerting works (feeds the dead man's switch)";
        }
        {
          alert = "TargetDown";
          expr = "up == 0";
          for = "10m";
          labels.severity = "warning";
          annotations.summary = "{{ $labels.job }} on {{ $labels.instance }} can't be scraped";
        }
      ]
      # A scrape job that finds no target at all has no `up` series, so
      # TargetDown (and the alerts on its metrics) stay silent: e.g. a
      # Service port renamed by a chart upgrade.
      ++ (
        if scrapeJobs == [ ] then
          [ ]
        else
          [
            {
              alert = "ScrapeJobMissing";
              expr = builtins.concatStringsSep " or " (map (j: ''absent(up{job="${j}"})'') scrapeJobs);
              for = "15m";
              labels.severity = "warning";
              annotations.summary = "Prometheus finds nothing to scrape for {{ $labels.job }} (its alerts can't fire)";
            }
          ]
      )
      ++ [
        {
          # Alertmanager can't deliver to a channel (a revoked bot token, a
          # dead webhook, SMTP refusing it). The other channels still get it.
          alert = "AlertmanagerFailedToSendAlerts";
          expr = ''
            sum by (integration) (rate(alertmanager_notifications_failed_total[15m]))
              / sum by (integration) (rate(alertmanager_notifications_total[15m])) > 0.01
          '';
          for = "15m";
          labels.severity = "warning";
          annotations.summary = "Alertmanager fails to send {{ $value | humanizePercentage }} of its {{ $labels.integration }} notifications";
        }
        {
          # A rule that doesn't evaluate never fires.
          alert = "PrometheusRuleFailures";
          expr = "increase(prometheus_rule_evaluation_failures_total[5m]) > 0";
          for = "15m";
          labels.severity = "critical";
          annotations.summary = "Prometheus fails to evaluate rules in {{ $labels.rule_group }}";
        }
        {
          alert = "PrometheusConfigReloadFailed";
          expr = "max_over_time(prometheus_config_last_reload_successful[5m]) == 0";
          for = "10m";
          labels.severity = "warning";
          annotations.summary = "Prometheus can't load its new configuration (it keeps the old one)";
        }
        {
          alert = "AlertmanagerConfigReloadFailed";
          expr = "max_over_time(alertmanager_config_last_reload_successful[5m]) == 0";
          for = "10m";
          labels.severity = "warning";
          annotations.summary = "Alertmanager can't load its new configuration (it keeps the old one)";
        }
      ];
    }
    {
      name = "essential.nodes";
      rules = [
        {
          alert = "NodeFilesystemAlmostFull";
          expr = ''
            node_filesystem_avail_bytes{fstype!~"tmpfs|ramfs|squashfs|overlay"}
              / node_filesystem_size_bytes{fstype!~"tmpfs|ramfs|squashfs|overlay"} < 0.10
          '';
          for = "30m";
          labels.severity = "warning";
          annotations.summary = "{{ $labels.mountpoint }} on {{ $labels.instance }} has {{ $value | humanizePercentage }} left";
        }
        {
          alert = "NodeMemoryAlmostFull";
          expr = "node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes < 0.05";
          for = "15m";
          labels.severity = "warning";
          annotations.summary = "{{ $labels.instance }} has {{ $value | humanizePercentage }} of its memory left";
        }
        {
          # Any failed unit: services, and the timers' jobs (restic backups
          # natively, DDNS, ...). Also used without Kubernetes
          # (modules/nixos/native/monitoring).
          alert = "NodeSystemdUnitFailed";
          expr = ''node_systemd_unit_state{state="failed"} == 1'';
          for = "15m";
          labels.severity = "warning";
          annotations.summary = "{{ $labels.name }} failed on {{ $labels.instance }} (systemctl status {{ $labels.name }})";
        }
      ];
    }
    {
      name = "essential.kubernetes";
      rules = [
        {
          alert = "KubeNodeNotReady";
          expr = ''kube_node_status_condition{condition="Ready",status="true"} == 0'';
          for = "15m";
          labels.severity = "critical";
          annotations.summary = "Node {{ $labels.node }} isn't Ready";
        }
        {
          alert = "KubePodCrashLooping";
          expr = ''max_over_time(kube_pod_container_status_waiting_reason{reason="CrashLoopBackOff"}[5m]) >= 1'';
          for = "15m";
          labels.severity = "warning";
          annotations.summary = "{{ $labels.namespace }}/{{ $labels.pod }} ({{ $labels.container }}) is crash-looping";
        }
        {
          alert = "KubeJobFailed";
          # Not a scheduled job's run that a later run of the same CronJob
          # succeeded after: Kubernetes keeps the last failed run, so one
          # hiccup would otherwise keep this firing for good.
          expr = ''
            kube_job_failed > 0
            unless on(namespace, job_name)
            ((kube_job_status_start_time * on(namespace, job_name) group_left(owner_name) kube_job_owner{owner_kind="CronJob"})
              < on(namespace, owner_name) group_left()
              label_replace(kube_cronjob_status_last_successful_time, "owner_name", "$1", "cronjob", "(.*)"))
          '';
          for = "15m";
          labels.severity = "warning";
          annotations.summary = "Job {{ $labels.namespace }}/{{ $labels.job_name }} failed";
        }
        {
          alert = "KubePersistentVolumeAlmostFull";
          expr = "kubelet_volume_stats_available_bytes / kubelet_volume_stats_capacity_bytes < 0.10";
          for = "30m";
          labels.severity = "warning";
          annotations.summary = "Volume {{ $labels.namespace }}/{{ $labels.persistentvolumeclaim }} has {{ $value | humanizePercentage }} left";
        }
      ];
    }
  ];
}
