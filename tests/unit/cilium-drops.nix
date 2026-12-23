# The connections isolation refuses, with Cilium as the pod network and
# monitoring on: the agents' metrics on (network/stacks/cilium/cilium-app.nix), scraped by
# both flavors, the node's firewall letting Prometheus reach them, and
# NetworkPolicyDrops (modules/core/monitoring/rules-isolation.nix, promtool).
# Nothing of it with flannel or without monitoring.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  promtoolRules,
  variants,
}:

let
  withMonitoring =
    flavor:
    mkTestLab (
      lib.recursiveUpdate variants.cilium {
        overrides.monitoring = {
          enable = true;
          inherit flavor;
        };
      }
    );
  light = withMonitoring "light";
  full = withMonitoring "full";

  apps = lab: lab.nixidyEnv.config.applications;
  ciliumValues = lab: (apps lab).cilium.helm.releases.cilium.values;
  find =
    kind: name: objs:
    lib.findFirst (o: o.kind == kind && o.metadata.name == name) null objs;
  agent = lab: find "DaemonSet" "cilium" (apps lab).cilium.objects;
  annotations = lab: (agent lab).spec.template.metadata.annotations or { };
  groupNames =
    lab:
    map (g: g.name)
      (apps lab).monitoring.helm.releases.prometheus.values.serverFiles."alerting_rules.yml".groups;
  fullRule = find "PrometheusRule" "nixlab" (apps full).monitoring.objects;
  monitor = find "ServiceMonitor" "cilium-agent" (apps full).monitoring.objects;
  firewall = lab: (master lab).networking.firewall.extraInputRules;
in
{
  cilium-drops-rules = promtoolRules "cilium-drops-rules" {
    check = true;
    suites = [
      {
        rules = import ../../modules/core/monitoring/rules-isolation.nix;
        tests = import ../promtool/isolation-rules-test.nix;
      }
    ];
  };

  cilium-drops = expect "cilium-drops" [
    (is (
      (ciliumValues light).prometheus == {
        enabled = true;
        metricsService = false;
      }
    ) "Cilium with monitoring: its agents' metrics on")
    (is (
      (annotations light)."prometheus.io/scrape" or null == "true"
      && (annotations light)."prometheus.io/port" or null == "9962"
    ) "the light flavor's Prometheus finds them by the agents' annotations (its kubernetes-pods job)")
    (is (
      (ciliumValues full).prometheus.metricsService
      && find "Service" "cilium-agent" (apps full).cilium.objects != null
      && (annotations full) ? "prometheus.io/scrape"
    ) "the full flavor: a Service in front of them...")
    (is (
      monitor != null
      && monitor.spec.namespaceSelector.matchNames == [ "kube-system" ]
      && (lib.head monitor.spec.endpoints).port == "metrics"
      &&
        (lib.head monitor.spec.endpoints).relabelings == [
          {
            sourceLabels = [ "__meta_kubernetes_pod_node_name" ];
            targetLabel = "node";
          }
        ]
    ) "...scraped by a ServiceMonitor, each sample labelled with its node")
    (is (lib.elem "nixlab.isolation" (groupNames light)) "NetworkPolicyDrops: the light flavor's rules")
    (is (lib.any (g: g.name == "nixlab.isolation") fullRule.spec.groups) "and the full flavor's")
    (is (lib.hasInfix "tcp dport { 9100, 9633, 9962 }" (firewall light)) "the nodes let Prometheus reach the agents' metrics, as the exporters'")
    (is (
      !((ciliumValues labs.cilium) ? prometheus) && !(apps labs.cilium ? monitoring)
    ) "Cilium without monitoring: none of it")
    (is
      (
        !(lib.elem "nixlab.isolation" (groupNames labs.monitoring))
        && lib.hasInfix "tcp dport { 9100, 9633 }" (firewall labs.monitoring)
        && find "ServiceMonitor" "cilium-agent" (apps labs.monitoring-full).monitoring.objects == null
      )
      "flannel with monitoring: no Cilium alert, port or ServiceMonitor (its refusals are in the journal)"
    )
  ];
}
