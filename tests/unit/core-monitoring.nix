# Monitoring behind one interface (modules/core/monitoring): what it alerts
# on, whom it tells and what it scrapes is computed once, and each runtime
# provides the interface. Parity: a lab rendered on Kubernetes and the same
# lab natively give Alertmanager the same routes and receivers, load the
# same shared rule groups, and scrape every node's exporters.
{
  allChannels,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  variants,
}:

let
  coreMonitoring = import ../../modules/core/monitoring { inherit lib; };
  monitoringOf =
    lab:
    coreMonitoring.for (
      {
        inherit (lab.vars._nixlab) derived;
        nixidy = lab.nixidyEnv.config;
        userVars = lab.vars;
      }
      # On Kubernetes, given the light flavor's scrape jobs, as the chart is.
      // lib.optionalAttrs (lab.nixidyEnv.config.applications ? monitoring) {
        scrapeJobs = map (j: j.job_name) (kubeScrapes lab);
      }
    );

  # The pairs, as for the lab's DNS and status page (core-dns.nix,
  # core-status.nix): one lab natively and on Kubernetes
  # (kubernetes.enable flipped), here with monitoring and every channel on.
  # The catalog's apps on one machine...
  withMonitoring = lib.recursiveUpdate {
    overrides.monitoring = {
      enable = true;
      alerts = allChannels;
    };
  };
  catalogApps = [
    "jellyfin"
    "uptime-kuma"
    "vaultwarden"
  ];
  catalogNative = mkTestLab (withMonitoring variants.catalog);
  catalogKube = mkTestLab (
    withMonitoring (
      lib.recursiveUpdate variants.catalog {
        overrides = {
          kubernetes.enable = true;
          apps = lib.genAttrs catalogApps (_: {
            nixosImage = true;
            fresh = true;
          });
        };
      }
    )
  );
  # ...and two machines' native apps (one on the worker): native on both
  # sides, so their health is reported the same way.
  multiNative = mkTestLab (withMonitoring variants.no-kubernetes-multi);
  multiKube = mkTestLab (
    withMonitoring (
      lib.recursiveUpdate variants.no-kubernetes-multi { overrides.kubernetes.enable = true; }
    )
  );
  pairs = {
    catalog = {
      native = catalogNative;
      kube = catalogKube;
      sameApps = false;
    };
    multi = {
      native = multiNative;
      kube = multiKube;
      sameApps = true;
    };
  };

  nodesOf = lab: lib.attrValues lab.vars.nodes;
  nodeConfig = lab: n: lab.nixosConfigurations.${n.hostname}.config;

  # What each runtime is given, read from the render: natively the
  # monitoring node's (the master in these labs), on Kubernetes the light
  # flavor's chart values and rendered objects.
  nativeProm = lab: (master lab).services.prometheus;
  kubeValues = lab: lab.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values;
  kubeObjects = lab: lab.nixidyEnv.config.applications.monitoring.objects;
  nativeGroups = lab: (builtins.fromJSON (lib.head (nativeProm lab).rules)).groups;
  kubeGroups = lab: (kubeValues lab).serverFiles."alerting_rules.yml".groups;
  kubeScrapes =
    lab:
    map builtins.fromJSON (
      map (lib.removePrefix "- ") (
        lib.filter (l: l != "") (lib.splitString "\n" (kubeValues lab).extraScrapeConfigs)
      )
    );
  nodeExporterSet = lib.findFirst (
    o: o.kind == "DaemonSet" && lib.hasSuffix "node-exporter" o.metadata.name
  ) null;
  named = name: lib.findFirst (g: g.name == name) null;

  # Alertmanager's configuration without where each side keeps the secret
  # files (the routes and receivers themselves).
  unfile =
    prefix: v:
    if builtins.isAttrs v then
      lib.mapAttrs (_: unfile prefix) v
    else if builtins.isList v then
      map (unfile prefix) v
    else if builtins.isString v then
      lib.removePrefix prefix v
    else
      v;
  kubeSecrets = "/etc/alertmanager/secrets/alertmanager-notifications/";
  nativeSecrets = "/run/credentials/alertmanager.service/";

  parity =
    name:
    {
      native,
      kube,
      sameApps,
    }:
    let
      n = monitoringOf native;
      k = monitoringOf kube;
      sharedNames = map (g: g.name) coreMonitoring.sharedGroups;
      kubeOnly = lib.filter (g: !(lib.elem "native" coreMonitoring.runtimesOf.${g})) (
        lib.attrNames coreMonitoring.runtimesOf
      );
      nativeAm = (nativeProm native).alertmanager.configuration;
      kubeAm = (kubeValues kube).alertmanager.config;
      # Natively: every node's exporter, at its address from the master.
      nativeTargets =
        job:
        (lib.head
          (lib.findFirst (c: c.job_name == job) null (nativeProm native).scrapeConfigs).static_configs
        ).targets;
      addressFromMaster = n': if n'.hostname == "tmaster" then "127.0.0.1" else n'.address;
      ds = nodeExporterSet (kubeObjects kube);
      dsArgs = lib.concatMap (c: c.args or [ ]) ds.spec.template.spec.containers;
      dsPorts = lib.concatMap (c: c.ports or [ ]) ds.spec.template.spec.containers;
      smartJob = lib.findFirst (j: j.job_name == "smartctl") null (kubeScrapes kube);
    in
    [
      (is (n.enable && k.enable) "${name}: monitoring runs on both sides")
      (is (n.name != k.name) "${name}: each side has its runtime's implementation")

      # Alertmanager: the same routes (the Watchdog to the dead man's
      # switch) and receivers, the secrets each side's way.
      (is (
        n.alertmanager.secretKeys == k.alertmanager.secretKeys
      ) "${name}: the same notification secrets")
      (is (
        unfile nativeSecrets nativeAm == unfile kubeSecrets kubeAm
        && nativeAm == n.alertmanager.config
        && kubeAm == k.alertmanager.config
      ) "${name}: Alertmanager gets the same routes, receivers and inhibitions on both sides")
      (is (
        map (r: r.name) nativeAm.receivers == [
          "null"
          "notify"
          "deadmans-switch"
        ]
        &&
          (lib.findFirst (r: r.matchers == [ "alertname = Watchdog" ]) null nativeAm.route.routes).receiver
          == "deadmans-switch"
        &&
          lib.attrNames (lib.findFirst (r: r.name == "notify") null nativeAm.receivers) == [
            "discord_configs"
            "email_configs"
            "name"
            "telegram_configs"
            "webhook_configs"
          ]
      ) "${name}: every channel's receiver, and the Watchdog feeds the dead man's switch")
      (is
        (
          lib.all (
            key: lib.hasInfix "${nativeSecrets}${key}" (builtins.toJSON nativeAm)
          ) n.alertmanager.secretKeys
          && lib.all (
            key: lib.hasInfix "${kubeSecrets}${key}" (builtins.toJSON kubeAm)
          ) k.alertmanager.secretKeys
        )
        "${name}: each side reads every secret where it keeps them (systemd credentials, the mounted Secret)"
      )

      # The rules.
      (is (
        sharedNames != [ ]
        && lib.all (g: named g (nativeGroups native) == named g (kubeGroups kube)) sharedNames
        && lib.all (g: named g (nativeGroups native) == named g coreMonitoring.sharedGroups) sharedNames
      ) "${name}: the shared rule groups are loaded on both sides, identically")
      (is (
        lib.all (g: named g (nativeGroups native) == null) kubeOnly
        && lib.all (g: named g (kubeGroups kube) != null) kubeOnly
      ) "${name}: the groups that need Kubernetes only on Kubernetes")
      (is (
        nativeGroups native == n.ruleGroups && kubeGroups kube == k.ruleGroups
      ) "${name}: each Prometheus loads exactly its runtime's groups")
      (is (
        let
          failed =
            g:
            lib.findFirst (r: (r.alert or "") == "NodeSystemdUnitFailed") null (lib.concatMap (x: x.rules) g);
        in
        failed (nativeGroups native) != null && failed (nativeGroups native) == failed (kubeGroups kube)
      ) "${name}: the essentials' failed-unit alert, the same natively")

      # Every node's exporters, scraped on both sides.
      (is (lib.all
        (
          n':
          let
            c = nodeConfig native n';
            ck = nodeConfig kube n';
          in
          c.services.prometheus.exporters.node.enable
          && c.services.prometheus.exporters.smartctl.enable
          && ck.services.prometheus.exporters.smartctl.enable
          # (In the cluster node-exporter is a DaemonSet, and nothing of
          # native monitoring runs.)
          && !ck.services.prometheus.exporters.node.enable
          && !ck.services.prometheus.enable
          && !(lib.elem "d /var/lib/nixlab-metrics 0755 root root -" ck.systemd.tmpfiles.rules)
        )
        (nodesOf native)
      ) "${name}: every node runs its exporters, natively or (node-exporter) in the cluster")
      (is (
        lib.sort lib.lessThan (nativeTargets "node")
        == lib.sort lib.lessThan (map (n': "${addressFromMaster n'}:9100") (nodesOf native))
        &&
          lib.sort lib.lessThan (nativeTargets "smartctl")
          == lib.sort lib.lessThan (map (n': "${addressFromMaster n'}:9633") (nodesOf native))
        &&
          map (t: t.node) (lib.filter (t: t.exporter == "node") n.targets)
          == map (n': n'.hostname) (nodesOf native)
      ) "${name}: natively, every node's node-exporter and smartctl exporter at its address")
      (is (
        ds != null
        && lib.any (p: p.containerPort == 9100) dsPorts
        && ds.spec.template.spec.hostNetwork
        && lib.any (t: (t.operator or "") == "Exists" && !(t ? key)) (
          ds.spec.template.spec.tolerations or [ ]
        )
        && smartJob != null
        && smartJob.kubernetes_sd_configs == [ { role = "node"; } ]
        && (lib.head smartJob.relabel_configs).replacement == "$1:9633"
        && k.targets == n.targets
      ) "${name}: on Kubernetes, node-exporter on every node and every node's smartctl exporter")
      (is (
        lib.elem n.textfileFlag (nodeConfig native (lib.head (nodesOf native)))
        .services.prometheus.exporters.node.extraFlags
        && lib.elem k.textfileFlag dsArgs
        && lib.hasSuffix coreMonitoring.exporters.node.textfileDirectory n.textfileFlag
        && lib.hasSuffix coreMonitoring.exporters.node.textfileDirectory k.textfileFlag
        && lib.elem "--collector.systemd" dsArgs
      ) "${name}: nixlab's textfile metrics and failed units reach node-exporter on both sides")
      (is (
        lib.all (
          a:
          lib.any (t: t.node == a.node) n.targets
          && (nodeConfig native { hostname = a.node; }).systemd.services ? nixlab-native-apps-metrics
        ) n.apps
        && lib.all (
          a:
          lib.any (t: t.node == a.node) k.targets
          && (nodeConfig kube { hostname = a.node; }).systemd.services ? nixlab-native-apps-metrics
        ) k.apps
        && (!sameApps || (n.apps == k.apps && n.apps != [ ]))
      ) "${name}: a native app's health is written on its node, whose node-exporter is scraped")
      (is (n.retention == k.retention) "${name}: the same retention")
    ];
in
{
  core-monitoring = expect "core-monitoring" (
    [
      (is (lib.all (impl: lib.all (f: impl ? ${f}) coreMonitoring.interface) (
        lib.attrValues coreMonitoring.implementations
      )) "every monitoring implementation provides the whole interface (core/monitoring/default.nix)")
      (is (
        (monitoringOf labs.monitoring).name == coreMonitoring.implementations.kubernetes.name
        && (monitoringOf labs.no-kubernetes-multi).name == coreMonitoring.implementations.native.name
      ) "the runtime picks the implementation: Kubernetes, or natively")
      (is (
        !(monitoringOf labs.default).enable && !(monitoringOf labs.no-kubernetes).enable
      ) "off by default, on both runtimes")
      (is (
        lib.sort lib.lessThan (map (g: g.name) coreMonitoring.rules.groups)
        == lib.sort lib.lessThan (lib.attrNames coreMonitoring.runtimesOf)
      ) "every group of rules.nix says which runtimes load it")
      (is (
        map (g: g.name) coreMonitoring.sharedGroups == [
          "nixlab.disks"
          "nixlab.upgrades"
          "nixlab.native-apps"
          "nixlab.leftovers"
        ]
      ) "the disks', upgrades', native apps' and removed apps' alerts on both runtimes")
      (is
        (
          let
            full = labs.monitoring-full.nixidyEnv.config.applications.monitoring.objects;
            rule = lib.findFirst (o: o.kind == "PrometheusRule") null full;
            groups = map (g: g.name) rule.spec.groups;
            flux = map (g: g.name) (kubeGroups labs.flux-monitoring);
            alerts = lab: lib.concatMap (g: map (r: r.alert or "") g.rules) (kubeGroups lab);
          in
          lib.last groups == "nixlab.jobs"
          && !(lib.elem "essential.pipeline" groups)
          && lib.elem "essential.pipeline" flux
          && lib.elem "FluxNotReady" (alerts labs.flux-monitoring)
          && !(lib.elem "ArgoAppDegraded" (alerts labs.flux-monitoring))
          && lib.elem "ArgoAppDegraded" (alerts labs.monitoring)
          && !(lib.elem "FluxNotReady" (alerts labs.monitoring))
        )
        "Kubernetes: the full flavor gets the chart's rules but nixlab's KubeJobFailed, the light one the essentials; the GitOps controller in use's alerts only"
      )
    ]
    ++ lib.concatLists (lib.mapAttrsToList parity pairs)
  );
}
