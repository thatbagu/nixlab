# NixOS VM test of monitoring: the real master configuration with monitoring
# on, notifications going to an in-cluster echo server (standing in for
# Telegram/healthchecks.io/...). Checks:
# - Grafana's and Alertmanager's secrets are delivered (decrypted by KSOPS)
# - the whole stack runs: Prometheus, Alertmanager, Grafana, operator,
#   kube-state-metrics, node-exporter
# - nixlab's alert rules load and evaluate without errors
# - the metrics they need (disk flushes, Kubernetes objects) are scraped,
#   and the node's disk-health exporter (SMART) too
# - the Watchdog reaches the dead man's switch, and an alert reaches the
#   notification webhook and ntfy (in ntfy's Alertmanager format), with no
#   failed deliveries
# flavor: "light" (the default) or "full".
{
  pkgs,
  images,
  mkVmLab,
  mkVmTest,
  vmNode,
  flavor ? "light",
}:

let
  light = flavor == "light";
  preloaded = builtins.attrValues images.${if light then "vm-monitoring" else "vm-monitoring-full"};
  ns = "monitoring";
  k = "k3s kubectl -n ${ns}";
  # The pod each flavor's Alertmanager runs in: only for `logs`, which needs
  # no shell inside the container.
  amTarget =
    if light then
      "prometheus-alertmanager-0 -c alertmanager"
    else
      "alertmanager-kube-prometheus-stack-alertmanager-0 -c alertmanager";
  # Prometheus' and Alertmanager's APIs through the Kubernetes API's service
  # proxy: their images may have no shell, wget or amtool (distroless;
  # Alertmanager's default since kube-prometheus-stack 96).
  promService = if light then "prometheus-server:80" else "kube-prometheus-stack-prometheus:9090";
  amServiceName = if light then "prometheus-alertmanager" else "kube-prometheus-stack-alertmanager";
  amService = "${amServiceName}:9093";
  prom =
    path: "k3s kubectl get --raw '/api/v1/namespaces/${ns}/services/${promService}/proxy${path}'";
  amGet = path: "k3s kubectl get --raw '/api/v1/namespaces/${ns}/services/${amService}/proxy${path}'";
  ruleGroups = [
    "nixlab.disks"
    "nixlab.backups"
    "nixlab.storage"
    "nixlab.certificates"
    "nixlab.gitops"
  ]
  ++ pkgs.lib.optionals light [
    "essential.pipeline"
    "essential.nodes"
    "essential.kubernetes"
  ];
  workloads =
    (
      if light then
        [
          "deploy/prometheus-server"
          "statefulset/prometheus-alertmanager"
          "deploy/prometheus-kube-state-metrics"
          "daemonset/prometheus-prometheus-node-exporter"
        ]
      else
        [
          "deploy/kube-prometheus-stack-operator"
          "deploy/kube-prometheus-stack-kube-state-metrics"
          "deploy/kube-prometheus-stack-grafana"
          "daemonset/kube-prometheus-stack-prometheus-node-exporter"
          "statefulset/prometheus-kube-prometheus-stack-prometheus"
          "statefulset/alertmanager-kube-prometheus-stack-alertmanager"
        ]
    )
    ++ [ "deploy/echo" ];

  lab = mkVmLab {
    overrides.monitoring = {
      enable = true;
      inherit flavor;
      # The channels an echo server can stand in for; their URLs (in
      # secrets.yaml) point at it.
      alerts = {
        webhook.enable = true;
        ntfy.enable = true;
        deadMansSwitch.enable = true;
      };
    };
  };
  # The render without image digests: preloaded images keep only their tag
  # (no internet to resolve digests), as stripImageDigests does elsewhere.
  env = pkgs.runCommand "render-by-tag" { } ''
    cp -rL ${lab.nixidyEnv.environmentPackage} $out; chmod -R u+w $out
    find $out -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
  '';
  applySecrets = import ./apply-secrets.nix { inherit pkgs; };

  # No Longhorn in the VM: its "longhorn" storage class is k3s' local-path.
  # The echo server logs every request it gets.
  fixtures = pkgs.writeText "fixtures.json" (
    builtins.toJSON {
      apiVersion = "v1";
      kind = "List";
      items = [
        {
          apiVersion = "storage.k8s.io/v1";
          kind = "StorageClass";
          metadata.name = "longhorn";
          provisioner = "rancher.io/local-path";
          volumeBindingMode = "WaitForFirstConsumer";
        }
        {
          apiVersion = "apps/v1";
          kind = "Deployment";
          metadata = {
            name = "echo";
            namespace = ns;
          };
          spec = {
            selector.matchLabels.app = "echo";
            template = {
              metadata.labels.app = "echo";
              spec.containers = [
                {
                  name = "echo";
                  image = "docker.io/mendhak/http-https-echo:43";
                  env = [
                    {
                      name = "HTTP_PORT";
                      value = "8080";
                    }
                  ];
                  ports = [ { containerPort = 8080; } ];
                }
              ];
            };
          };
        }
        {
          apiVersion = "v1";
          kind = "Service";
          metadata = {
            name = "echo";
            namespace = ns;
          };
          spec = {
            selector.app = "echo";
            ports = [
              {
                port = 80;
                targetPort = 8080;
              }
            ];
          };
        }
      ];
    }
  );
in
mkVmTest {
  name = "nixlab-monitoring-${flavor}";
  inherit lab;

  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 6144;
        cores = 4;
        diskSize = 8192;
        persist = 24576;
        images = preloaded;
      })
    ];

    # Keep k3s' local-path storage (Longhorn's stand-in here).
    modules.k3s.disable = [
      "servicelb"
      "traefik"
    ];

    # Argo CD isn't part of this test.
    modules.k8s.bootstrap = false;
    environment.systemPackages = [
      pkgs.jq
      pkgs.curl
    ];
  };

  onFailure = [
    "${k} get secret alertmanager-notifications -o jsonpath='{.data.deadmans-switch-url}' | base64 -d | od -c | head -3"
    "${amGet "/api/v2/alerts"} | jq -c '[.[] | {name: .labels.alertname, status: .status.state}]'"
    "${k} logs ${amTarget} --tail=60"
    "${k} logs deploy/echo --tail=40"
    "${prom "/api/v1/alerts"}"
    "${k} get pods -o wide"
    # The rules: which groups Prometheus loaded, and what the operator says.
    "${prom "/api/v1/rules"} | jq -c '[.data.groups[].name]'"
    "${k} get prometheusrules"
    "${k} logs -l app.kubernetes.io/name=kube-prometheus-stack-prometheus-operator --tail=40 || ${k} logs deploy/kube-prometheus-stack-operator --tail=40"
    "${k} logs ${
      if light then "deploy/prometheus-server" else "prometheus-kube-prometheus-stack-prometheus-0"
    } --all-containers --tail=20"
  ];

  subtests = [
    {
      name = "k3s comes up";
      steps = [
        # k3s first imports the stack's ~2.5 GB of preloaded images.
        {
          waitForUnit = "k3s.service";
          timeout = 900;
        }
        {
          waitUntil = "k3s kubectl get nodes | grep -w Ready";
          timeout = 900;
        }
      ];
    }
    {
      name = "Grafana's and Alertmanager's secrets are delivered";
      steps = [
        { waitForUnit = "nixlab-age-key.service"; }
        # Argo CD would sync this from git (unreachable here): build it as
        # its repo server does (KSOPS).
        { succeed = "${applySecrets}/bin/apply-secrets ${env}/nixlab-secrets"; }
        {
          desc = "the enabled channels' secrets (the file may hold more: secrets/k8s is yours)";
          succeed = "${k} get secret alertmanager-notifications -o json | jq -e '.data | has(\"deadmans-switch-url\") and has(\"ntfy-url\") and has(\"webhook-url\")'";
        }
        { succeed = "${k} get secret grafana-admin"; }
      ];
    }
    {
      name = "the monitoring app is accepted by the API server";
      steps = [
        { succeed = "k3s kubectl apply -f ${fixtures}"; }
        {
          desc = "as Argo CD applies it: CRDs first, then everything, server-side";
          succeed = "for f in ${env}/monitoring/CustomResourceDefinition-*.yaml; do [ -e $f ] || continue; k3s kubectl apply --server-side -f $f; done";
        }
        { succeed = "k3s kubectl wait --for=condition=Established crd --all --timeout=120s"; }
        {
          succeed = "for f in ${env}/monitoring/*.yaml; do case $f in */CustomResourceDefinition-*|*/HTTPRoute-*|*/Middleware-*) continue;; esac; k3s kubectl apply --server-side --force-conflicts -f $f; done";
        }
      ];
    }
    {
      name = "the stack runs";
      steps =
        # The operator creates these from the Prometheus/Alertmanager objects.
        pkgs.lib.optional (!light) {
          waitUntil = "${k} get statefulset prometheus-kube-prometheus-stack-prometheus alertmanager-kube-prometheus-stack-alertmanager";
        }
        ++ map (w: {
          waitUntil = "${k} rollout status ${w} --timeout=10s";
          timeout = 600;
        }) workloads;
    }
    {
      name = "nixlab's alert rules load without errors";
      steps = [
        {
          desc = "all nixlab rule groups are loaded";
          waitUntil = "${prom "/api/v1/rules"} | jq -e '[.data.groups[].name] | contains(${builtins.toJSON ruleGroups})'";
        }
        {
          desc = "no rule fails to evaluate";
          succeed = "${prom "/api/v1/rules"} | jq -e '[.data.groups[].rules[] | select(.health == \"err\")] | length == 0'";
        }
      ];
    }
    {
      name = "the metrics the rules need are scraped";
      steps =
        map
          (query: {
            desc = "Prometheus has ${query}";
            waitUntil = "${prom "/api/v1/query?query=${query}"} | jq -e '.data.result | length > 0'";
          })
          [
            "node_disk_flush_requests_total"
            "kube_pod_info"
          ];
    }
    {
      name = "the node's disk health is scraped";
      steps = [
        { waitForUnit = "prometheus-smartctl-exporter.service"; }
        {
          desc = "the firewall opens it to the LAN subnet only (Prometheus on another node), never to everyone";
          succeed = "rules=$(nft list chain inet nixos-fw input-allow | grep 9633) && grep -c 'ip saddr ' <<<\"$rules\" >/dev/null && [ \"$(grep -vc 'ip saddr ' <<<\"$rules\")\" = 0 ]";
        }
        {
          desc = "Prometheus scrapes it over the pod network";
          waitUntil = "${prom "/api/v1/query?query=up%7Bjob%3D%22smartctl%22%7D"} | jq -e '.data.result[0].value[1] == \"1\"'";
          timeout = 300;
        }
      ];
    }
    {
      name = "the Watchdog reaches the dead man's switch";
      steps = [
        {
          waitUntil = "${k} logs deploy/echo | grep -c deadmans-switch >/dev/null";
          timeout = 600;
        }
      ];
    }
    {
      name = "an alert reaches the notification webhook";
      steps = [
        {
          desc = "inject a test alert via Alertmanager's own API: the API server's service proxy (used below) is GET-only, and the image has no shell or amtool to exec `amtool alert add` into, so this POSTs straight to the Service's cluster IP, as other VM tests reach in-cluster services";
          succeed = ''
            ip=$(${k} get svc ${amServiceName} -o jsonpath='{.spec.clusterIP}')
            curl -sf -H 'Content-Type: application/json' -d '[{"labels":{"alertname":"NixlabVmTest","severity":"warning"},"annotations":{"summary":"test"}}]' "http://$ip:9093/api/v2/alerts"
          '';
        }
        { waitUntil = "${k} logs deploy/echo | grep -c NixlabVmTest >/dev/null"; }
        {
          desc = "ntfy gets it too, asking for its Alertmanager template";
          waitUntil = "${k} logs deploy/echo | grep -F nixlab-test-topic | grep -cF template=alertmanager >/dev/null";
        }
        {
          desc = "Alertmanager counts no failed webhook deliveries";
          succeed = "${amGet "/metrics"} | awk '/^alertmanager_notifications_failed_total\\{.*integration=\"webhook\"/ {n += $2} END {exit n > 0}'";
        }
      ];
    }
  ];
}
