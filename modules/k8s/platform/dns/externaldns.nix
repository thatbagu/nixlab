{
  lib,
  config,
  charts,
  vars,
  ...
}:

let
  # The lab's DNS (core/dns/): its VPN-only names.
  dns = (import ../../../core/dns { inherit lib; }).for {
    derived = vars;
    nixidy = config;
  };

  commonServiceAccountConfig = {
    create = true;
  };

  commonRbacConfig = {
    create = true;
    clusterRole = true;
    rules = [
      {
        apiGroups = [ "" ];
        resources = [
          "services"
          "endpoints"
          "pods"
        ];
        verbs = [
          "get"
          "watch"
          "list"
        ];
      }
      {
        apiGroups = [
          "extensions"
          "networking.k8s.io"
        ];
        resources = [ "ingresses" ];
        verbs = [
          "get"
          "watch"
          "list"
        ];
      }
      {
        apiGroups = [ "" ];
        resources = [
          "nodes"
          "namespaces"
        ];
        verbs = [
          "get"
          "list"
          "watch"
        ];
      }
      # Routes through the gateway (gateway.nix).
      {
        apiGroups = [ "gateway.networking.k8s.io" ];
        resources = [
          "gateways"
          "httproutes"
        ];
        verbs = [
          "get"
          "watch"
          "list"
        ];
      }
    ];
  };

  # What external-dns reads hostnames from: LoadBalancer Services, Ingress
  # objects, and the gateway's HTTPRoutes. Not TLSRoutes: external-dns watches
  # them at v1alpha2, which the Gateway API v1.5 CRDs no longer serve, and it
  # exits when it can't (the Signal proxy's record comes from DDNS anyway).
  sourceNames = [
    "service"
    "ingress"
  ]
  ++ lib.optionals vars.layers.ingress [ "gateway-httproute" ];

  # Base configuration for all ExternalDNS instances
  externalDnsBase = {
    deploymentStrategy = {
      type = "Recreate";
    };
    sources = sourceNames;
    policy = "upsert-only";
    logLevel = "debug";
  };

  # Pi-hole specific configuration WITHOUT password authentication
  externalDnsPiholeConfig = lib.recursiveUpdate externalDnsBase {
    provider = "pihole";
    registry = "noop";
    serviceAccount = commonServiceAccountConfig // {
      name = "external-dns-pihole";
    };
    rbac = commonRbacConfig;
    env = [
      {
        name = "EXTERNAL_DNS_PIHOLE_SERVER";
        # Pi-hole's web service inside the cluster (on one machine, piholeIp's
        # port 80 is the gateway's).
        value = "http://pihole-web.${vars.namespaces.pihole}.svc.cluster.local";
      }
      {
        name = "EXTERNAL_DNS_PIHOLE_PASSWORD";
        valueFrom.secretKeyRef = {
          name = "externaldns-pihole";
          key = "password";
        };
      }
    ];
    args = map (s: "--source=${s}") sourceNames ++ [
      "--provider=pihole"
      "--registry=noop"
      "--policy=upsert-only"
      "--log-level=debug"
    ];
    extraArgs = [
      # (Pi-hole's v6 API is the only one since external-dns 0.22, which
      # removed --pihole-api-version: passing it stops it from starting.)
      "--pihole-tls-skip-verify"
      "--txt-owner-id=k8s"
    ]
    # Apps with exposure = "vpn" resolve to the VPN server address (Caddy)
    # through dnsmasq: keep external-dns out of their records (they have
    # no route to read anyway).
    ++ vpnExcluded;
  };
  vpnExcluded = map (host: "--exclude-domains=${host}") dns.vpnHosts;

  # Cloudflare specific configuration (unchanged)
  externalDnsCloudflareConfig = lib.recursiveUpdate externalDnsBase {
    provider = "cloudflare";
    registry = "txt";
    txtOwnerId = vars.domain;
    domainFilters = [ vars.domain ];
    cloudflare = {
      proxied = true;
    };
    serviceAccount = commonServiceAccountConfig // {
      name = "external-dns-cloudflare";
    };
    rbac = commonRbacConfig;
    env = [
      {
        name = "CF_API_TOKEN";
        valueFrom = {
          secretKeyRef = {
            name = "cloudflare-api-token";
            key = "api-token";
          };
        };
      }
    ];
    # These domains are managed by the DDNS CronJob (point to public IP).
    # Excluding them prevents ExternalDNS from overwriting with the nginx
    # LAN IP, which is unreachable from the internet.
    extraArgs = [
      "--exclude-domains=signal.${vars.domain}"
      # Only objects that opt in are published, and nixlab's own routes
      # don't: a route's record would point at the gateway's LAN address,
      # useless (and revealing your hostnames) in public DNS. Public apps
      # (exposure = "public") get their record from DDNS instead, at your
      # public IP; lan ones get none (Pi-hole resolves them on the LAN).
      "--annotation-filter=nixlab/public in (true)"
    ]
    # Apps with exposure = "vpn" never get a public record.
    ++ vpnExcluded;
  };

in
{
  docs.services.externaldns.summary = "Publishes routed names to Pi-hole and Cloudflare at the address Kubernetes gives the gateway.";

  # ExternalDNS -> Pi-hole (LAN records, no auth)
  applications.externaldns-pihole = lib.mkIf vars.layers.pihole {
    namespace = vars.namespaces.dns;
    syncWave = 3;
    helm.releases.externaldns-pihole = {
      chart = charts.external-dns.external-dns;
      values = externalDnsPiholeConfig;
    };
  };

  # ExternalDNS -> Cloudflare (public records); only with Cloudflare enabled
  applications.externaldns-cloudflare = lib.mkIf (vars.cloudflare && vars.kube) {
    namespace = vars.namespaces.dns;
    syncWave = 3;
    helm.releases.externaldns-cloudflare = {
      chart = charts.external-dns.external-dns;
      values = externalDnsCloudflareConfig;
    };
  };
}
