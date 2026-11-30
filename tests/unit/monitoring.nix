# Monitoring: without Kubernetes, the status page and the alert rules.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  pkgs,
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
}
