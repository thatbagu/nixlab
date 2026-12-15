{
  lib,
  charts,
  vars,
  userVars,
  nixlab,
  ...
}:

# Monitoring (see vars.nix "MONITORING"): kube-prometheus-stack (Prometheus,
# Alertmanager, Grafana, node-exporter, kube-state-metrics) tuned for k3s, plus
# nixlab's own alerts (disk flush stalls, backups, Longhorn, certificates,
# Argo CD or Flux) and notification channels whose secrets come from SOPS.
# What it alerts on, whom it tells and what it scrapes on every node is
# monitoring's, the same natively (core/monitoring/); here, how the charts
# run it.
let
  m = vars.monitoring;
  namespace = vars.namespaces.monitoring;

  # The rules, Alertmanager's routes and receivers, the nodes' exporters
  # (core/monitoring/), given the light flavor's own scrape jobs
  # (ScrapeJobMissing).
  mon = (import ../../../core/monitoring { inherit lib; }).for {
    derived = vars;
    inherit userVars;
    scrapeJobs = map (j: j.job_name) lightScrapeConfigs;
  };

  # Alertmanager reads notification secrets from files: the Secret is mounted
  # at /etc/alertmanager/secrets/<name>/<key>, so values never sit in its
  # config (or in git).
  inherit (mon) secretName;
  anyNotifySecret = mon.alertmanager.secretKeys != [ ];
  alertmanagerConfig = mon.alertmanager.config;

  # Each node's last nightly upgrade (modules/nixos/base/auto-upgrade writes
  # it there), for the NixlabUpgradeFailed alert; and the nodes' failed
  # systemd units (NodeSystemdUnitFailed, the full flavor's
  # NodeSystemdServiceFailed): the systemd collector asks systemd over the
  # host's D-Bus socket, through the host's root mounted read-only at
  # /host/root (hostRootFsMount, on by default). (textfile is on by default.)
  nodeExporter = {
    extraArgs = [
      mon.textfileFlag
    ]
    ++ map (c: "--collector.${c}") (lib.remove "textfile" mon.exporters.node.collectors);
    env.DBUS_SYSTEM_BUS_ADDRESS = "unix:path=/host/root/run/dbus/system_bus_socket";
  };

  values = {
    # The chart's own filesystem excludes are its defaultArgs (node-exporter
    # chart 6+); extraArgs come after them: the textfile directory, systemd.
    prometheus-node-exporter = nodeExporter;
    # k3s runs etcd, the scheduler, controller-manager and kube-proxy inside
    # the k3s process without exposed metrics: don't scrape or alert on them.
    kubeEtcd.enabled = false;
    kubeControllerManager.enabled = false;
    kubeScheduler.enabled = false;
    kubeProxy.enabled = false;
    defaultRules.rules = {
      etcd = false;
      kubeControllerManager = false;
      kubeSchedulerAlerting = false;
      kubeSchedulerRecording = false;
      kubeProxy = false;
      windows = false;
    };
    # Replaced by nixlab's (core/monitoring/kubernetes.nix), which forgets a
    # scheduled job's failed run once a later run succeeded.
    defaultRules.disabled.KubeJobFailed = true;
    windowsMonitoring.enabled = false;

    prometheus.prometheusSpec = {
      inherit (mon) retention;
      # Pick up every ServiceMonitor/PodMonitor/PrometheusRule, not only the
      # chart's own.
      serviceMonitorSelectorNilUsesHelmValues = false;
      podMonitorSelectorNilUsesHelmValues = false;
      ruleSelectorNilUsesHelmValues = false;
      probeSelectorNilUsesHelmValues = false;
      additionalScrapeConfigs = [ smartScrape ];
      resources = {
        requests = {
          cpu = "100m";
          memory = "512Mi";
        };
        limits.memory = "2Gi";
      };
      storageSpec.volumeClaimTemplate.spec = {
        storageClassName = vars.storageClass;
        accessModes = [ "ReadWriteOnce" ];
        resources.requests.storage = m.storage;
      };
    };

    alertmanager = {
      config = alertmanagerConfig;
      alertmanagerSpec = {
        secrets = lib.optional anyNotifySecret secretName;
        resources = {
          requests = {
            cpu = "10m";
            memory = "32Mi";
          };
          limits.memory = "128Mi";
        };
      };
    };

    grafana = {
      # No Helm test pod: Argo CD and Flux don't run Helm tests, and the pod
      # only renders a ServiceAccount-less object at sync (chart 94+).
      testFramework.enabled = false;
      admin = {
        existingSecret = "grafana-admin";
        userKey = "admin-user";
        passwordKey = "admin-password";
      };
      # Reached through the gateway (grafanaRoute below).
      ingress.enabled = false;
      # Dashboards and data sources are provisioned; nothing to persist.
      persistence.enabled = false;
      resources = {
        requests = {
          cpu = "20m";
          memory = "128Mi";
        };
        limits.memory = "512Mi";
      };
    };

    kube-state-metrics = gitopsMetrics.kubeStateMetrics;

    prometheusOperator.resources = {
      requests = {
        cpu = "20m";
        memory = "64Mi";
      };
      limits.memory = "256Mi";
    };
  };

  # Scrape the platform's own metrics.
  serviceMonitor =
    {
      name,
      ns,
      selector,
      port,
      path ? "/metrics",
      https ? false,
      relabelings ? [ ],
    }:
    {
      apiVersion = "monitoring.coreos.com/v1";
      kind = "ServiceMonitor";
      metadata = { inherit name namespace; };
      spec = {
        namespaceSelector.matchNames = [ ns ];
        selector.matchLabels = selector;
        endpoints = [
          (
            {
              inherit port path;
              interval = "60s";
            }
            // lib.optionalAttrs https {
              # A self-signed certificate (VolSync's metrics, auth off).
              scheme = "https";
              tlsConfig.insecureSkipVerify = true;
            }
            // lib.optionalAttrs (relabelings != [ ]) { inherit relabelings; }
          )
        ];
      };
    };

  # The GitOps engine's metrics and readiness (gitops/<engine>).
  engine = (import ../../backends/gitops { inherit lib; }).selected vars;
  gitopsMetrics =
    if engine == null then
      {
        objects = [ ];
        scrapeConfigs = [ ];
        kubeStateMetrics = { };
      }
    else
      engine.monitoring { inherit serviceMonitor scrapeService namespace; };

  # Per-app backups (VolSync): its metrics drive AppBackupOutOfSync.
  appBackups = vars.backups.apps.enable;

  # cert-manager's metrics port: the name its chart gives the controller
  # Service's port (tests/unit/monitoring.nix checks it against the render).
  certManagerPort = "http-metrics";

  serviceMonitors = [
    (serviceMonitor {
      name = "longhorn";
      ns = vars.namespaces.longhorn;
      selector.app = "longhorn-manager";
      port = "manager";
    })
    (serviceMonitor {
      name = "cert-manager";
      ns = vars.namespaces.dns;
      selector = {
        "app.kubernetes.io/name" = "cert-manager";
        "app.kubernetes.io/component" = "controller";
      };
      port = certManagerPort;
    })
  ]
  ++ gitopsMetrics.objects
  # Cilium's agents (network/cilium-app.nix: their Service with the full
  # flavor), each sample labelled with its node: NetworkPolicyDrops.
  ++ lib.optional (vars.networkStack == "cilium") (serviceMonitor {
    name = "cilium-agent";
    ns = "kube-system";
    selector."app.kubernetes.io/name" = "cilium-agent";
    port = "metrics";
    relabelings = [
      {
        sourceLabels = [ "__meta_kubernetes_pod_node_name" ];
        targetLabel = "node";
      }
    ];
  })
  ++ lib.optional appBackups (serviceMonitor {
    name = "volsync";
    ns = "volsync-system";
    selector.control-plane = "volsync-controller";
    port = "https";
    https = true;
  });

  # --- light flavor -----------------------------------------------------------
  # prometheus-community/prometheus: a plain Prometheus server (no operator, no
  # Grafana, no sidecars), Alertmanager, node-exporter and kube-state-metrics.
  # Same nixlab alerts and notification channels; the essential standard
  # alerts (and the Watchdog) come from core/monitoring/rules-essential.nix,
  # which also alerts when one of nixlab's scrape jobs finds nothing to
  # scrape.

  # Scrape the platform's metrics endpoints (no ServiceMonitors without the
  # operator): keep the endpoints of one Service port in one namespace.
  scrapeService =
    {
      job,
      ns,
      service,
      port,
      https ? false,
    }:
    {
      job_name = job;
      scrape_interval = "60s";
    }
    // lib.optionalAttrs https {
      # A self-signed certificate (VolSync's metrics, auth off).
      scheme = "https";
      tls_config.insecure_skip_verify = true;
    }
    // {
      kubernetes_sd_configs = [
        {
          role = "endpoints";
          namespaces.names = [ ns ];
        }
      ];
      relabel_configs = [
        {
          source_labels = [
            "__meta_kubernetes_service_name"
            "__meta_kubernetes_endpoint_port_name"
          ];
          regex = "${service};${port}";
          action = "keep";
        }
      ];
    };

  # Disk health (SMART) from every node: smartctl_exporter runs on the nodes
  # themselves (it needs raw disk access; modules/nixos/base/configuration.nix),
  # reached at each node's address (modules/nixos/base/configuration.nix opens
  # its port to the LAN).
  smartScrape = {
    job_name = mon.exporters.smartctl.job;
    scrape_interval = "60s";
    kubernetes_sd_configs = [ { role = "node"; } ];
    relabel_configs = [
      {
        source_labels = [ "__address__" ];
        regex = "([^:]+)(:[0-9]+)?";
        replacement = "$1:${toString mon.exporters.smartctl.port}";
        target_label = "__address__";
      }
      {
        source_labels = [ "__meta_kubernetes_node_name" ];
        target_label = "instance";
      }
    ];
  };

  # (Longhorn's and cert-manager's only with them: ScrapeJobMissing below
  # expects every job to find something.)
  lightScrapeConfigs =
    lib.optional vars.layers.longhorn (scrapeService {
      job = "longhorn";
      ns = vars.namespaces.longhorn;
      service = "longhorn-backend";
      port = "manager";
    })
    ++ lib.optional vars.layers.certManager (scrapeService {
      job = "cert-manager";
      ns = vars.namespaces.dns;
      service = "cert-manager";
      port = certManagerPort;
    })
    ++ [
      smartScrape
      # Alertmanager's own health (AlertmanagerFailedToSendAlerts, ...): the
      # chart doesn't scrape it.
      (scrapeService {
        job = "alertmanager";
        ns = namespace;
        service = "prometheus-alertmanager";
        port = "http";
      })
    ]
    ++ gitopsMetrics.scrapeConfigs
    ++ lib.optional appBackups (scrapeService {
      job = "volsync";
      ns = "volsync-system";
      service = "volsync-metrics";
      port = "https";
      https = true;
    });

  lightValues = {
    server = {
      inherit (mon) retention;
      persistentVolume = {
        enabled = true;
        inherit (vars) storageClass;
        size = m.storage;
      };
      # A 3-node cluster's Prometheus sat at ~660Mi, close to the old 768Mi
      # limit (and it grows while it replays its WAL after a restart).
      resources = {
        requests = {
          cpu = "50m";
          memory = "512Mi";
        };
        limits.memory = "1536Mi";
      };
      # Scrape every 60 s instead of 15 s: a quarter of the samples.
      global = {
        scrape_interval = "60s";
        evaluation_interval = "60s";
      };
    };
    # nixlab's rules (the GitOps controller in use's) and the essentials.
    serverFiles."alerting_rules.yml".groups = mon.ruleGroups;
    # The chart pastes this under scrape_configs: one YAML list item per job
    # (a JSON object is valid YAML).
    extraScrapeConfigs = lib.concatMapStrings (job: "- ${builtins.toJSON job}\n") lightScrapeConfigs;

    alertmanager = {
      enabled = true;
      config = alertmanagerConfig;
      # The notification secrets, where alertmanagerConfig's *_file paths expect them.
      extraSecretMounts = lib.optional anyNotifySecret {
        name = secretName;
        inherit secretName;
        mountPath = "/etc/alertmanager/secrets/${secretName}";
        readOnly = true;
      };
      persistence.size = "1Gi";
      resources = {
        requests = {
          cpu = "10m";
          memory = "32Mi";
        };
        limits.memory = "128Mi";
      };
    };
    kube-state-metrics = gitopsMetrics.kubeStateMetrics // {
      resources = {
        requests = {
          cpu = "10m";
          memory = "48Mi";
        };
        limits.memory = "192Mi";
      };
    };
    prometheus-node-exporter = nodeExporter // {
      resources = {
        requests = {
          cpu = "10m";
          memory = "24Mi";
        };
        limits.memory = "96Mi";
      };
    };
    prometheus-pushgateway.enabled = false;
  };

  prometheusRule = {
    apiVersion = "monitoring.coreos.com/v1";
    kind = "PrometheusRule";
    metadata = {
      name = "nixlab";
      inherit namespace;
    };
    # The full flavor gets kube-prometheus-stack's rules, except KubeJobFailed:
    # nixlab's own replaces it (core/monitoring/kubernetes.nix).
    spec.groups = mon.ruleGroups;
  };
  # https://grafana.<domain> through the gateway (full flavor only), your
  # LAN and the VPN only (lib/apps/common.nix routeFor).
  grafanaRouted = m.flavor != "light" && vars.layers.ingress;
  grafanaRoute = nixlab.routeFor {
    name = "grafana";
    inherit namespace;
    host = "grafana.${vars.domain}";
    backend = {
      name = "kube-prometheus-stack-grafana";
      port = 80;
    };
    exposure = "lan";
    vpnGroups = null;
    setting = null;
  };
in
{
  config = lib.mkMerge [
    {
      docs.services.monitoring.summary = "Prometheus and Alertmanager on Kubernetes: the light flavor, or full (with Grafana).";
    }
    (lib.mkIf (m.enable && vars.kube) {
      nixlab.gateway.exposures = lib.optionalAttrs grafanaRouted grafanaRoute.gateway.exposures;
      applications.monitoring = {
        inherit namespace;
        # After Longhorn (Prometheus' volume), before the apps whose metrics it
        # scrapes; its CRDs (ServiceMonitor, ...) must exist early.
        syncWave = 1;
        # The operator's CRDs are too big for client-side apply.
        syncPolicy.syncOptions.serverSideApply = true;
      }
      // (
        if m.flavor == "light" then
          {
            # The API server fills in the StatefulSets' claim templates (apiVersion,
            # kind, volumeMode, status), which server-side diff reports as drift
            # forever. They can't change after creation anyway.
            ignoreDifferences.statefulset-claim-templates = {
              group = "apps";
              kind = "StatefulSet";
              jsonPointers = [ "/spec/volumeClaimTemplates" ];
            };
            helm.releases.prometheus = {
              chart = charts.prometheus-community.prometheus;
              values = lightValues;
              # The chart writes Alertmanager's minReadySeconds: 0, which the API
              # server drops (it's the default): Argo CD would show it OutOfSync
              # forever.
              transformer = map (
                obj:
                if obj.kind == "StatefulSet" && (obj.spec.minReadySeconds or null) == 0 then
                  obj // { spec = removeAttrs obj.spec [ "minReadySeconds" ]; }
                else
                  obj
              );
            };
          }
        else
          {
            helm.releases.kube-prometheus-stack = {
              chart = charts.prometheus-community.kube-prometheus-stack;
              inherit values;
            };
            yamls = map builtins.toJSON (
              serviceMonitors ++ [ prometheusRule ] ++ lib.optionals grafanaRouted grafanaRoute.objects
            );
          }
      );
    })
  ];
}
