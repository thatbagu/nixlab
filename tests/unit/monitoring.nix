# Monitoring: on the cluster, without Kubernetes, the status page and the alert
# rules.
{
  expect,
  hasApp,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  secretsScript,
  variants,
}:

{
  # The status page: a monitor per app route, from the render.
  status-page =
    let
      lab = labs.status-page;
      cm = lib.findFirst (o: o.kind == "ConfigMap") null lab.nixidyEnv.config.applications.status.objects;
      cfg = builtins.fromJSON cm.data."config.yaml";
      ep = n: lib.findFirst (e: e.name == n) null cfg.endpoints;
    in
    expect "status-page" [
      (is (
        (ep "whoami.yourdomain.example.com").url == "http://whoami.myapp.svc:80/"
      ) "a native app is checked through its Service (the node behind it)")
      (is (
        (ep "k8sapp.yourdomain.example.com").url == "http://k8sapp.k8sapp.svc:80/"
      ) "a Kubernetes app, at /")
      (is (
        (ep "checked.yourdomain.example.com").url == "http://checked.checked.svc:80/health"
      ) "an app's healthcheck path is used")
      (is (lib.elem "[CONNECTED] == true" (ep "k8sapp.yourdomain.example.com").conditions) "an app that doesn't answer counts as down (status 0 is below 400 too)")
      (is (
        ep "status.yourdomain.example.com" == null
        && lib.elem "status.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.hosts
      ) "the page itself is at status.<domain>, not monitoring itself")
      (is (
        let
          route =
            l: lib.findFirst (o: o.kind == "HTTPRoute") null l.nixidyEnv.config.applications.status.objects;
        in
        (route lab).metadata.annotations."nixlab.dev/exposure" == "lan"
        &&
          (route (
            mkTestLab (lib.recursiveUpdate variants.status-page { overrides.statusPage.exposure = "public"; })
          )).metadata.annotations."nixlab.dev/exposure" == "public"
      ) "exposure: the page is lan by default, statusPage.exposure changes it")
      (is (!(labs.default.nixidyEnv.config.applications ? status)) "off by default")
    ];

  # Monitoring without Kubernetes: Prometheus and Alertmanager on the master.
  native-monitoring =
    let
      lab = mkTestLab {
        overrides = {
          profile = "single";
          kubernetes.enable = false;
          monitoring = {
            enable = true;
            alerts = {
              telegram = {
                enable = true;
                chatId = 42;
              };
              deadMansSwitch.enable = true;
            };
          };
        };
        replace.nodes.tmaster = {
          hostname = "tmaster";
          master = true;
          disk = "/dev/vda";
          tags = [
            "homelab"
            "master"
          ];
          address = "192.168.1.10";
        };
      };
      m = master lab;
      rules = builtins.fromJSON (lib.head m.services.prometheus.rules);
      alertNames = lib.concatMap (g: map (r: r.alert) g.rules) rules.groups;
      am = m.services.prometheus.alertmanager.configuration;
    in
    expect "native-monitoring" [
      (is (
        m.services.prometheus.enable && m.services.prometheus.exporters.node.enable
      ) "Prometheus and node-exporter on the master")
      (is (
        lib.any (
          c: c.job_name == "smartctl" && (lib.head c.static_configs).targets == [ "127.0.0.1:9633" ]
        ) m.services.prometheus.scrapeConfigs
        && m.services.prometheus.exporters.smartctl.enable
      ) "disk health is scraped (nixlab.disks' alerts have data)")
      (is (
        lib.all (a: lib.elem a alertNames) [
          "NixlabNativeAppDown"
          "NixlabUpgradeFailed"
          "NodeDown"
          "NodeSystemdUnitFailed"
          "Watchdog"
        ]
        && !(lib.elem "BackupNotRecent" alertNames)
        && lib.elem "systemd" m.services.prometheus.exporters.node.enabledCollectors
      ) "nixlab's rules that don't need Kubernetes, plus node health (failed units included)")
      (is (
        (lib.head (lib.findFirst (r: r.name == "notify") null am.receivers).telegram_configs).bot_token_file
        == "/run/credentials/alertmanager.service/telegram-bot-token"
      ) "the cluster's receivers, reading their secrets as systemd credentials")
      (is (
        lib.elem "telegram-bot-token:${m.sops.secrets.nixlab-alertmanager-telegram-bot-token.path}" m.systemd.services.alertmanager.serviceConfig.LoadCredential
        && lib.hasSuffix "monitoring/alertmanager-notifications.yaml" (
          toString m.sops.secrets.nixlab-alertmanager-telegram-bot-token.sopsFile
        )
      ) "from the same encrypted file as the cluster's")
      (is (lib.elem "--collector.textfile.directory=/var/lib/nixlab-metrics" m.services.prometheus.exporters.node.extraFlags) "nixlab's textfile metrics (upgrades, native apps)")
      (is (
        !((master labs.default).services.prometheus.enable or false)
      ) "not with Kubernetes (the cluster runs monitoring)")
    ];

  # The monitoring alerts (nixlab's, and the light flavor's essentials): valid
  # PromQL, and promtool unit tests (synthetic metrics in, expected alerts out).
  monitoring-rules =
    pkgs.runCommand "monitoring-rules"
      {
        nativeBuildInputs = [ pkgs.prometheus.cli ];
        rules = builtins.toJSON (import ../../modules/k8s/platform/core/monitoring-rules.nix);
        tests = builtins.toJSON (import ../promtool/monitoring-rules-test.nix);
        essentialRules = builtins.toJSON (
          import ../../modules/k8s/platform/core/monitoring-rules-essential.nix {
            scrapeJobs = [
              "longhorn"
              "cert-manager"
            ];
          }
        );
        essentialTests = builtins.toJSON (import ../promtool/monitoring-rules-essential-test.nix);
        passAsFile = [
          "rules"
          "tests"
          "essentialRules"
          "essentialTests"
        ];
      }
      ''
        mkdir nixlab essential
        cp "$rulesPath" nixlab/rules.yaml; cp "$testsPath" nixlab/tests.yaml
        cp "$essentialRulesPath" essential/rules.yaml; cp "$essentialTestsPath" essential/tests.yaml
        for d in nixlab essential; do
          promtool check rules $d/rules.yaml
          (cd $d && promtool test rules tests.yaml)
        done
        touch $out
      '';

  # Monitoring on the cluster: both flavors, what they scrape, their alerts and
  # secrets, and what the nodes run for them.
  monitoring = expect "monitoring" [
    (is (!hasApp labs.default.nixidyEnv "monitoring") "monitoring is off by default")
    (is (hasApp labs.monitoring.nixidyEnv "monitoring") "monitoring on: monitoring app")
    (is (
      labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases ? prometheus
    ) "the light flavor (default) is plain Prometheus")
    (is (
      labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases ? kube-prometheus-stack
    ) "the full flavor is kube-prometheus-stack")
    (is (
      let
        lab = mkTestLab {
          overrides = {
            monitoring.enable = true;
            backups = {
              target = "s3://homelab-backup@auto/longhorn";
              s3Endpoint = "https://r2.example.com";
              apps.enable = true;
            };
          };
        };
        scrape =
          lab.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs;
      in
      lib.hasInfix "\"job_name\":\"volsync\"" scrape
      && lib.hasInfix "insecure_skip_verify" scrape
      && !(lib.hasInfix "volsync" labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs)
    ) "monitoring: VolSync's metrics are scraped (AppBackupOutOfSync) when per-app backups are on")
    (is
      (
        let
          lightApp = labs.monitoring.nixidyEnv.config.applications.monitoring;
          light = lightApp.helm.releases.prometheus.values;
          full = labs.monitoring-full.nixidyEnv.config.applications.monitoring.objects;
          # A rendered Service's port names, and the light flavor scraping one.
          ports = app: name: map (p: p.name) (object labs.monitoring app "Service" name).spec.ports;
          scraped =
            job: service: port:
            lib.hasInfix ''"job_name":"${job}"'' light.extraScrapeConfigs
            && lib.hasInfix ''"regex":"${service};${port}"'' light.extraScrapeConfigs
            && lib.elem port (ports (if job == "alertmanager" then "monitoring" else job) service);
          monitorPort =
            name:
            (lib.head
              (lib.findFirst (o: o.kind == "ServiceMonitor" && o.metadata.name == name) null full).spec.endpoints
            ).port;
        in
        scraped "cert-manager" "cert-manager" (monitorPort "cert-manager")
        && scraped "longhorn" "longhorn-backend" (monitorPort "longhorn")
        && scraped "alertmanager" "prometheus-alertmanager" "http"
      )
      "monitoring: cert-manager, Longhorn and Alertmanager are scraped at ports their Services have (both flavors)"
    )
    (is
      (
        let
          rules =
            lib.concatMap (g: g.rules)
              labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.serverFiles."alerting_rules.yml".groups;
          missing = (lib.findFirst (r: (r.alert or "") == "ScrapeJobMissing") { expr = ""; } rules).expr;
        in
        lib.all (job: lib.hasInfix ''absent(up{job="${job}"})'' missing) [
          "longhorn"
          "cert-manager"
          "smartctl"
          "alertmanager"
          "argocd"
        ]
        && lib.any (r: (r.alert or "") == "AlertmanagerFailedToSendAlerts") rules
        && lib.any (r: (r.alert or "") == "NodeSystemdUnitFailed") rules
      )
      "monitoring (light): an alert for each of nixlab's scrape jobs that finds nothing, and for the pipeline's own failures"
    )
    (is
      (
        let
          np = lab: object lab "longhorn-monitoring" "NetworkPolicy" "longhorn-manager-metrics";
          chartNp = lab: object lab "longhorn" "NetworkPolicy" "longhorn-manager";
          prometheusLabels =
            (object labs.monitoring "monitoring" "Deployment" "prometheus-server")
            .spec.template.metadata.labels;
          allowsPrometheus =
            lab:
            let
              p = np lab;
            in
            p.metadata.namespace == "longhorn-system"
            # The pods the chart's own policy selects: longhorn-manager's.
            && p.spec.podSelector == (chartNp lab).spec.podSelector
            &&
              p.spec.ingress == [
                {
                  from = [
                    {
                      namespaceSelector.matchLabels."kubernetes.io/metadata.name" = "monitoring";
                      podSelector.matchLabels."app.kubernetes.io/name" = "prometheus";
                    }
                  ];
                  ports = [
                    {
                      protocol = "TCP";
                      port = 9500;
                    }
                  ];
                }
              ];
          app = labs.monitoring.nixidyEnv.config.applications.longhorn-monitoring;
          kustomization =
            name:
            (builtins.fromJSON
              labs.flux-monitoring.nixidyEnv.config.nixidy.extraFiles."flux-apps/Kustomization-${name}.yaml".text
            ).spec;
        in
        allowsPrometheus labs.monitoring
        && allowsPrometheus labs.monitoring-full
        && allowsPrometheus labs.flux-monitoring
        && (chartNp labs.monitoring).spec.podSelector.matchLabels == { app = "longhorn-manager"; }
        && prometheusLabels."app.kubernetes.io/name" == "prometheus"
        # Synced by itself, after Longhorn, unlike Longhorn's own app.
        && app.syncPolicy.autoSync.enable
        && app.syncWave > labs.monitoring.nixidyEnv.config.applications.longhorn.syncWave
        && !labs.monitoring.nixidyEnv.config.applications.longhorn.syncPolicy.autoSync.enable
        # One source of truth: the chart's policy no longer lists Prometheus.
        &&
          lib.all (r: !(lib.any (p: p.port == 9500) (r.ports or [ ])))
            (chartNp labs.monitoring).spec.ingress
        # Flux: its own Kustomization, not Longhorn's suspended one.
        && !((kustomization "longhorn-monitoring").suspend or false)
        && (kustomization "longhorn-monitoring").path == "./longhorn-monitoring"
        && (kustomization "longhorn").suspend
        && !hasApp labs.default.nixidyEnv "longhorn-monitoring"
        && !hasApp
          (mkTestLab {
            overrides = {
              monitoring.enable = true;
              longhorn.enable = false;
            };
          }).nixidyEnv
          "longhorn-monitoring"
      )
      "monitoring: Prometheus may reach longhorn-manager's metrics through nixlab's own NetworkPolicy, in an app that syncs by itself (Longhorn's waits for a manual sync), only with monitoring and Longhorn on"
    )
    (is (lib.all (o: !(o.spec ? minReadySeconds)) (
      lib.filter (
        o: o.kind == "StatefulSet"
      ) labs.monitoring.nixidyEnv.config.applications.monitoring.objects
    )) "monitoring: no minReadySeconds: 0 (the API server drops it, so Argo CD would never be in sync)")
    (is (
      labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.server.resources.limits.memory
      == "1536Mi"
    ) "monitoring: Prometheus has room above a 3-node cluster's ~660Mi")
    (is (lib.elem "/spec/volumeClaimTemplates" labs.monitoring.nixidyEnv.config.applications.monitoring.ignoreDifferences.statefulset-claim-templates.jsonPointers) "monitoring: Argo CD ignores the StatefulSets' claim templates (filled in by the API server)")
    (is (lib.hasInfix "alertmanager-notifications" (secretsScript labs.monitoring)) "monitoring on: notification secrets are pushed")
    (is (lib.hasInfix "grafana-admin" (secretsScript labs.monitoring)) "monitoring on: Grafana's admin secret is pushed")
    (is (
      lib.hasInfix "monitoring_ntfy_url" (secretsScript labs.monitoring)
      && !lib.hasInfix "monitoring_ntfy_url" (secretsScript labs.default)
    ) "ntfy on: its URL is delivered (and only then)")
    (is (
      let
        am =
          labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.alertmanager.config;
        notify = lib.findFirst (r: r.name == "notify") { } am.receivers;
      in
      map (w: w.url_file) notify.webhook_configs == [
        "/etc/alertmanager/secrets/alertmanager-notifications/webhook-url"
        "/etc/alertmanager/secrets/alertmanager-notifications/ntfy-url"
      ]
    ) "the webhook and ntfy channels are both kept")
    (is (
      lib.hasInfix ''"job_name":"smartctl"'' labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs
      &&
        lib.any (c: c.job_name == "smartctl")
          labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases.kube-prometheus-stack.values.prometheus.prometheusSpec.additionalScrapeConfigs
    ) "both flavors scrape disk health")
    (is (
      (master labs.monitoring).services.prometheus.exporters.smartctl.enable
      && !(master labs.monitoring).services.prometheus.exporters.smartctl.openFirewall
      && !(master labs.default).services.prometheus.exporters.smartctl.enable
    ) "monitoring on: nodes run the SMART exporter, not open to the LAN")
    (is
      (
        lib.hasInfix "--dports 9100,9633" labs.monitoring.nixosConfigurations.tworker.config.networking.firewall.extraCommands
        && !(lib.hasInfix "9100" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands)
      )
      "monitoring: every node's exporters are reachable from the other nodes (here the LAN: no fixed addresses), only with monitoring"
    )
    # Workers turned into masters next to an existing one ("zmaster", sorted
    # last): it must stay the one that founds the cluster.
    (is
      (
        let
          rule =
            lab:
            lib.findFirst (r: (r.alert or "") == "KubeJobFailed") null (
              lib.concatMap (g: g.rules) (object lab "monitoring" "PrometheusRule" "nixlab").spec.groups
            );
          full =
            labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases.kube-prometheus-stack.values;
        in
        rule labs.monitoring-full != null
        && lib.hasInfix "kube_cronjob_status_last_successful_time" (rule labs.monitoring-full).expr
        && full.defaultRules.disabled.KubeJobFailed
      )
      "monitoring (full): nixlab's KubeJobFailed, which forgets a scheduled job's failure once a later run succeeded, replaces the chart's"
    )
    (is
      (
        let
          daemonSet =
            lab:
            lib.findFirst (
              o: o.kind == "DaemonSet" && lib.hasSuffix "node-exporter" o.metadata.name
            ) null lab.nixidyEnvs.homelab.config.applications.monitoring.objects;
          args = lab: lib.concatLists (map (c: c.args or [ ]) (daemonSet lab).spec.template.spec.containers);
          textfile =
            lab: lib.elem "--collector.textfile.directory=/host/root/var/lib/nixlab-metrics" (args lab);
          # The systemd collector, talking to the host's D-Bus.
          systemd =
            lab:
            lib.elem "--collector.systemd" (args lab)
            && lib.elem {
              name = "DBUS_SYSTEM_BUS_ADDRESS";
              value = "unix:path=/host/root/run/dbus/system_bus_socket";
            } (lib.concatMap (c: c.env or [ ]) (daemonSet lab).spec.template.spec.containers);
        in
        textfile labs.monitoring
        && textfile labs.monitoring-full
        && systemd labs.monitoring
        && systemd labs.monitoring-full
        && lib.any (lib.hasPrefix "--collector.filesystem.fs-types-exclude=") (args labs.monitoring-full)
        && labs.monitoring.nixosConfigurations.tworker.config.systemd.services.nixos-upgrade.serviceConfig
        ? ExecStopPost
        # (Without monitoring, ExecStopPost only records the result on the
        # Node object: no metrics.)
        && !labs.default.nixosConfigurations.tworker.config.modules.autoUpgrade.gate.args.metrics
      )
      "monitoring: each node's nightly-upgrade result and failed units reach node-exporter (both flavors, chart's excludes kept)"
    )
  ];
}
