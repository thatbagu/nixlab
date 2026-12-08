# Essential alerts for the light monitoring flavor. The full flavor gets these
# (and many more) from kube-prometheus-stack's default rules. Plain data like
# rules.nix, given the scrape jobs nixlab configures (job names, for
# ScrapeJobMissing); `nix flake check` runs their unit tests too.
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
          annotations = {
            summary = "Alerting works (feeds the dead man's switch)";
            description = "Not a problem: Alertmanager sends it to the dead man's switch (monitoring.alerts.deadMansSwitch) every minute, never to your channels. When those pings stop, that outside service tells you alerting is down (docs/monitoring.md).";
            when = "Always, while Prometheus and Alertmanager work.";
          };
        }
        {
          alert = "TargetDown";
          expr = "up == 0";
          for = "10m";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.job }} on {{ $labels.instance }} can't be scraped";
            description = "Its metrics are missing, so the alerts on them can't fire. Prometheus' Targets page says why (is its pod or node up?).";
            when = "Something Prometheus scrapes doesn't answer, for 10 minutes.";
          };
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
              annotations = {
                summary = "Prometheus finds nothing to scrape for {{ $labels.job }} (its alerts can't fire)";
                description = "Usually a chart upgrade renamed a Service or its port. Until it's fixed, that job's alerts can't fire. Prometheus' Service Discovery page shows what it finds.";
                when = "One of nixlab's scrape jobs finds no target at all, for 15 minutes.";
              };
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
          annotations = {
            summary = "Alertmanager fails to send {{ $value | humanizePercentage }} of its {{ $labels.integration }} notifications";
            description = "A revoked bot token, a dead webhook, SMTP refusing it; the other channels still get alerts. Alertmanager's log says why; set the channel's secret again with nixlab secrets set (docs/monitoring.md, \"Notifications\").";
            when = "Over 1% of a channel's notifications fail, for 15 minutes.";
          };
        }
        {
          # A rule that doesn't evaluate never fires.
          alert = "PrometheusRuleFailures";
          expr = "increase(prometheus_rule_evaluation_failures_total[5m]) > 0";
          for = "15m";
          labels.severity = "critical";
          annotations = {
            summary = "Prometheus fails to evaluate rules in {{ $labels.rule_group }}";
            description = "A rule that doesn't evaluate never fires. Prometheus' Rules page shows the error.";
            when = "Prometheus failed to evaluate a rule in the last 5 minutes, for 15 minutes.";
          };
        }
        {
          alert = "PrometheusConfigReloadFailed";
          expr = "max_over_time(prometheus_config_last_reload_successful[5m]) == 0";
          for = "10m";
          labels.severity = "warning";
          annotations = {
            summary = "Prometheus can't load its new configuration (it keeps the old one)";
            description = "It keeps running with the old configuration. Its log says what's wrong with the new one.";
            when = "Prometheus' last configuration reload failed, for 10 minutes.";
          };
        }
        {
          alert = "AlertmanagerConfigReloadFailed";
          expr = "max_over_time(alertmanager_config_last_reload_successful[5m]) == 0";
          for = "10m";
          labels.severity = "warning";
          annotations = {
            summary = "Alertmanager can't load its new configuration (it keeps the old one)";
            description = "It keeps running with the old configuration. Its log says what's wrong with the new one.";
            when = "Alertmanager's last configuration reload failed, for 10 minutes.";
          };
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
          annotations = {
            summary = "{{ $labels.mountpoint }} on {{ $labels.instance }} has {{ $value | humanizePercentage }} left";
            description = "Full disks stop databases and k3s. What grew: sudo du -xhd1 <mountpoint> | sort -h on the node; old NixOS generations go with sudo nix-collect-garbage -d.";
            when = "A node's filesystem has under 10% of its space left, for 30 minutes.";
          };
        }
        {
          alert = "NodeMemoryAlmostFull";
          expr = "node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes < 0.05";
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.instance }} has {{ $value | humanizePercentage }} of its memory left";
            description = "The kernel soon starts killing processes. What uses it: kubectl top pods -A, or top on the node; set memory limits, or move apps to other nodes.";
            when = "A node has under 5% of its memory available, for 15 minutes.";
          };
        }
        {
          # Any failed unit: services, and the timers' jobs (restic backups
          # natively, DDNS, ...). Also used without Kubernetes
          # (core/monitoring/native.nix).
          alert = "NodeSystemdUnitFailed";
          expr = ''node_systemd_unit_state{state="failed"} == 1'';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.name }} failed on {{ $labels.instance }} (systemctl status {{ $labels.name }})";
            description = "A service, or a timer's job (restic backups natively, DDNS, ...). Why: systemctl status and journalctl -u for that unit on the node; once fixed, systemctl reset-failed clears it.";
            when = "A systemd unit on a node is failed, for 15 minutes.";
          };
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
          annotations = {
            summary = "Node {{ $labels.node }} isn't Ready";
            description = "Kubernetes moves its pods to other nodes. Is it on and reachable? On it: systemctl status k3s, journalctl -u k3s.";
            when = "A Kubernetes node isn't Ready, for 15 minutes.";
          };
        }
        {
          alert = "KubePodCrashLooping";
          expr = ''max_over_time(kube_pod_container_status_waiting_reason{reason="CrashLoopBackOff"}[5m]) >= 1'';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.namespace }}/{{ $labels.pod }} ({{ $labels.container }}) is crash-looping";
            description = "It keeps exiting soon after it starts. Why: kubectl -n <namespace> logs <pod> -c <container> --previous.";
            when = "A container is in CrashLoopBackOff, for 15 minutes.";
          };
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
          annotations = {
            summary = "Job {{ $labels.namespace }}/{{ $labels.job_name }} failed";
            description = "Why: kubectl -n <namespace> logs job/<job>. Once fixed, deleting the failed Job clears it: kubectl -n <namespace> delete job <job>.";
            when = "A Job failed, unless a later run of its CronJob succeeded, for 15 minutes.";
          };
        }
        {
          alert = "KubePersistentVolumeAlmostFull";
          expr = "kubelet_volume_stats_available_bytes / kubelet_volume_stats_capacity_bytes < 0.10";
          for = "30m";
          labels.severity = "warning";
          annotations = {
            summary = "Volume {{ $labels.namespace }}/{{ $labels.persistentvolumeclaim }} has {{ $value | humanizePercentage }} left";
            description = "Its app fails once it's full. Free space in the app, or give the volume more room (Longhorn volumes can grow).";
            when = "A volume has under 10% of its space left, for 30 minutes.";
          };
        }
      ];
    }
  ];
}
