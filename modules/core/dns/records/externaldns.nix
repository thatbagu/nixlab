# ExternalDNS: routed names published to the lab's DNS server (Pi-hole's
# provider) and to Cloudflare. A module of nixlab's top-level evaluation
# (modules/top-level.nix): its nixidy module, merged into
# nixlab.modules.nixidy.dns with the rest of DNS's.
{
  nixlab.modules.nixidy.dns =
    {
      lib,
      config,
      charts,
      ...
    }:

    let
      # The lab, read from the top-level evaluation (this evaluation's own
      # nixlab.top option: modules/top-level.nix), not from module arguments
      # threaded in through extraSpecialArgs.
      inherit (config.nixlab.top) lab;
      vars = lab.settings._nixlab.derived;
      nixlab = lab.library;
      # The lab's DNS (core/dns/): its VPN-only names, and ExternalDNS'
      # provider for its server (externalDns: Pi-hole's; null for a server that
      # takes every name from the render).
      dns = nixlab.core.dns.for {
        derived = vars;
        nixidy = config;
      };
      # (From the settings alone: it names an app.)
      labServer =
        (nixlab.core.dns.of {
          derived = vars;
          inherit (nixlab) net;
        }).externalDns;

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

      # The lab's DNS server (LAN records), as its provider says
      # (core/dns externalDns: where it is, how to log in, its own arguments).
      externalDnsLabConfig = lib.recursiveUpdate externalDnsBase {
        inherit (labServer) provider env;
        registry = "noop";
        serviceAccount = commonServiceAccountConfig // {
          name = "external-dns-${labServer.provider}";
        };
        rbac = commonRbacConfig;
        args = map (s: "--source=${s}") sourceNames ++ [
          "--provider=${labServer.provider}"
          "--registry=noop"
          "--policy=upsert-only"
          "--log-level=debug"
        ];
        extraArgs =
          labServer.extraArgs
          # Apps with exposure = "vpn" resolve to the VPN server address (Caddy)
          # through the server's own records: keep external-dns out of their
          # records (they have no route to read anyway).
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

      # ExternalDNS -> the lab's DNS server (LAN records), for a server it has
      # a provider for (externaldns-pihole).
      applications =
        lib.optionalAttrs (labServer != null) {
          "externaldns-${labServer.provider}" = lib.mkIf vars.layers.dns {
            namespace = vars.namespaces.dns;
            syncWave = 3;
            helm.releases."externaldns-${labServer.provider}" = {
              chart = charts.external-dns.external-dns;
              values = externalDnsLabConfig;
            };
          };
        }
        // {
          # ExternalDNS -> Cloudflare (public records); only with Cloudflare enabled
          externaldns-cloudflare = lib.mkIf (vars.cloudflare && vars.kube) {
            namespace = vars.namespaces.dns;
            syncWave = 3;
            helm.releases.externaldns-cloudflare = {
              chart = charts.external-dns.external-dns;
              values = externalDnsCloudflareConfig;
            };
          };
        };
    };
}
