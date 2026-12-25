# Blocky in the cluster (dns.provider = "blocky", dns.enable): the lab's
# DNS server at dns.address, the address Pi-hole would have (core/dns/
# blocky.nix has its config). Stateless: a DaemonSet (one on each node)
# reading its ConfigMap, with every name the lab serves as a record of its
# own (no ExternalDNS: Blocky has no provider for it), Steven Black's list
# downloaded from its URL, and the upstream. Ready once its HTTP API
# answers; Prometheus' /metrics on the same port (the blocky-http Service).
{
  lib,
  config,
  vars,
  nixlab,
  ...
}:

let
  # What the lab's DNS serves (core/dns/): every routed name at the
  # gateway, the VPN-only ones at the VPN's proxy, the upstream, the lists.
  dns = nixlab.core.dns.for {
    derived = vars;
    nixidy = config;
  };
  inherit (nixlab.core.dns.providers) blocky;
  on = vars.layers.dns && vars.dnsProvider == "blocky";
  namespace = vars.namespaces.dns;
  labels."app.kubernetes.io/name" = "blocky";
  # Its fixed LAN address, the network stack's way (k8s/backends/network/),
  # shared by its UDP and TCP Services (as Pi-hole's are).
  lb = nixlab.network.lbService {
    ip = dns.server;
    sharingKey = "${dns.provider}-svc";
  };

  settings = blocky.settings {
    inherit dns;
    lists = map (l: l.url) dns.blocklists;
    dnsPort = blocky.ports.podDns;
    httpPort = blocky.ports.http;
  };
  # (YAML takes JSON as it is.)
  configText = builtins.toJSON settings;

  configMap = {
    apiVersion = "v1";
    kind = "ConfigMap";
    metadata = {
      name = "blocky";
      inherit namespace labels;
    };
    data."config.yml" = configText;
  };

  httpGet = {
    path = "/api/blocking/status";
    port = "http";
  };
  daemonSet = {
    apiVersion = "apps/v1";
    kind = "DaemonSet";
    metadata = {
      name = "blocky";
      inherit namespace labels;
    };
    spec = {
      selector.matchLabels = labels;
      template = {
        metadata = {
          inherit labels;
          # It reads its config at start: a new one rolls the pods.
          annotations."checksum/config" = builtins.hashString "sha256" configText;
        };
        spec = {
          containers = [
            {
              name = "blocky";
              image = nixlab.images.blocky;
              imagePullPolicy = "IfNotPresent";
              env = [
                {
                  name = "BLOCKY_CONFIG_FILE";
                  value = "/app/config/config.yml";
                }
              ];
              ports = [
                {
                  name = "dns-udp";
                  containerPort = blocky.ports.podDns;
                  protocol = "UDP";
                }
                {
                  name = "dns-tcp";
                  containerPort = blocky.ports.podDns;
                  protocol = "TCP";
                }
                {
                  name = "http";
                  containerPort = blocky.ports.http;
                  protocol = "TCP";
                }
              ];
              readinessProbe = {
                inherit httpGet;
                periodSeconds = 10;
              };
              livenessProbe = {
                inherit httpGet;
                initialDelaySeconds = 30;
                periodSeconds = 30;
              };
              resources.requests = {
                cpu = "10m";
                memory = "64Mi";
              };
              securityContext = {
                allowPrivilegeEscalation = false;
                runAsNonRoot = true;
                capabilities.drop = [ "ALL" ];
              };
              volumeMounts = [
                {
                  name = "config";
                  mountPath = "/app/config";
                  readOnly = true;
                }
              ];
            }
          ];
          volumes = [
            {
              name = "config";
              configMap.name = "blocky";
            }
          ];
        };
      };
    };
  };

  # DNS at dns.address, port 53 (UDP and TCP, a Service each, as the chart's
  # Pi-hole has them).
  dnsService = protocol: {
    apiVersion = "v1";
    kind = "Service";
    metadata = {
      name = "blocky-dns-${lib.toLower protocol}";
      inherit namespace labels;
      inherit (lb) annotations;
    };
    spec = {
      type = "LoadBalancer";
      inherit (lb) loadBalancerIP;
      selector = labels;
      ports = [
        {
          name = "dns-${lib.toLower protocol}";
          port = blocky.ports.dns;
          targetPort = blocky.ports.podDns;
          inherit protocol;
        }
      ];
    };
  };
  # Its API and /metrics, in the cluster only.
  httpService = {
    apiVersion = "v1";
    kind = "Service";
    metadata = {
      name = "blocky-http";
      inherit namespace labels;
    };
    spec = {
      selector = labels;
      ports = [
        {
          name = "http";
          port = blocky.ports.http;
          targetPort = "http";
          protocol = "TCP";
        }
      ];
    };
  };
in
{
  docs.services.blocky.summary = "The lab's DNS as Blocky (dns.provider = \"blocky\"): ad blocking, your routes as records, stateless.";

  applications.blocky = lib.mkIf on {
    inherit namespace;
    syncWave = 2;
    yamls = map builtins.toJSON [
      configMap
      daemonSet
      (dnsService "UDP")
      (dnsService "TCP")
      httpService
    ];
  };
}
