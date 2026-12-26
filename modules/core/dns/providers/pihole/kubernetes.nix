# Pi-hole in the cluster. A module of nixlab's top-level evaluation
# (modules/top-level.nix): its nixidy module, merged into
# nixlab.modules.nixidy.dns with the other providers'.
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
      # What the lab's DNS serves, the same natively (core/dns/): here, the
      # VPN-only names (routed ones come from ExternalDNS), the upstream, its
      # admin password.
      dns = nixlab.core.dns.for {
        derived = vars;
        nixidy = config;
      };
      # Its fixed LAN address, the network stack's way (k8s/backends/network/).
      lb = nixlab.network.lbService {
        ip = dns.server;
        sharingKey = "pihole-svc";
      };
      piholeDefaults = {
        image = {
          # By tag and digest (pins/default.nix), as Helm takes them.
          inherit (nixlab.imageParts nixlab.images.pihole) repository tag;
        };
        # (The chart takes one or two: DNS1, DNS2.)
        DNS1 = lib.head dns.upstreams;
        # dns.dnssec (core/dns/default.nix `for`): the chart's own passthrough
        # for Pi-hole v6 settings as FTLCONF_<key> environment variables (dots
        # become underscores, chart README) - the same dns.dnssec setting
        # native.nix renders directly into pihole.toml.
        ftl.dns_dnssec = dns.dnssec;
        persistentVolumeClaim = {
          enabled = true;
        };
        replicaCount = vars.defaultReplicas;
        # Ready once its API answers that DNS is up. The chart's own check
        # (curl --silent ... | jq ...) passed when nothing answered: a pipe's
        # status is jq's, and jq takes empty input. On a fresh volume Pi-hole
        # builds its blocklist before starting its web server (minutes), so it
        # looked Ready early and ExternalDNS, the next sync wave, crash-looped
        # on connection refused. Here curl fails on an error status, and jq -e
        # on no input (or dns not true). (Liveness keeps the chart's lenient
        # check: a strict one would restart it during that first build.)
        probes.readiness.command = [
          "/bin/sh"
          "-c"
          "curl -fsS http://localhost/api/info/login | jq -e .dns"
        ];
        # Remove monitoring settings
        monitoring = {
          enabled = false;
          serviceMonitor = {
            enabled = false;
          };
        };
      };

      # Custom values specific to this deployment
      piholeValues = {
        # Reached through the gateway (webRoute below), or at dns.address.
        ingress.enabled = false;
        # On one machine its port 80 would collide with the gateway's on the
        # node's address: the gateway only, then.
        serviceWeb =
          if vars.single then
            { type = "ClusterIP"; }
          else
            lb
            // {
              type = "LoadBalancer";
            };
        serviceDns = lb // {
          type = "LoadBalancer";
        };

        # Password from SOPS (delivered by nixlab-secrets). Never run Pi-hole without
        # one: anyone who can reach it could rewrite DNS for the LAN and VPN.
        admin = {
          enabled = true;
          existingSecret = dns.adminSecret.name;
          passwordKey = dns.adminSecret.key;
        };

        dnsmasq = {
          customDnsEntries = [
            # Point its first name (pihole.home) at Pi-hole
            "address=/${lib.head dns.selfNames}/${dns.server}"
          ]
          # The VPN-only names (single sign-on, apps with exposure = "vpn"):
          # served by the VPN proxy.
          ++ map (r: "address=/${r.name}/${r.address}") dns.records;
          additionalHostsEntries = map (n: "${dns.server} ${n}") dns.selfNames;
        };
        # (Its ad list is Pi-hole's own default, dns.blocklists' Steven Black,
        # downloaded by Pi-hole.)
      };

      # Its web UI at http://pihole.home and http://pihole.test (LAN names,
      # plain HTTP: no public certificate exists for them).
      piholeRoute = nixlab.exposeRoute {
        name = "pihole";
        namespace = vars.namespaces.pihole;
        exposure = "lan";
        setting = null;
        route = {
          apiVersion = "gateway.networking.k8s.io/v1";
          kind = "HTTPRoute";
          metadata = {
            name = "pihole";
            namespace = vars.namespaces.pihole;
          };
          spec = {
            parentRefs = [
              {
                inherit (vars.gateway) name namespace;
                sectionName = "http";
              }
            ];
            # Its LAN names: the first two of core/dns selfNames (pihole.home,
            # pihole.test; the third, pihole.<domain>, is only in its hosts file).
            hostnames = lib.take 2 dns.selfNames;
            rules = [
              {
                backendRefs = [
                  {
                    name = "pihole-web";
                    port = 80;
                  }
                ];
              }
            ];
          };
        };
      };

      # Final values are the defaults merged with custom values
      finalValues = lib.recursiveUpdate piholeDefaults piholeValues;

      # The lab's DNS on, as Pi-hole (dns.provider; core/dns/).
      on = vars.layers.dns && vars.dnsProvider == "pihole";

    in
    {
      docs.services.pihole.summary = "The lab's DNS: Pi-hole, network-wide ad blocking, your routes as records.";

      # Pi-hole - network-wide ad blocking
      # (Plain HTTP: no HTTPS listener for its LAN names.)
      nixlab.gateway.exposures = lib.mkIf (on && vars.layers.ingress) (
        lib.mapAttrs (_: e: e // { https = false; }) piholeRoute.gateway
      );
      applications.pihole = lib.mkIf on {
        namespace = vars.namespaces.pihole;
        syncWave = 2;
        helm.releases.pihole = {
          chart = charts.mojo2600.pihole;
          values = finalValues;
        };
        # Your LAN and the VPN only (lib/apps/common.nix exposeRoute).
        yamls = lib.optionals vars.layers.ingress (map builtins.toJSON piholeRoute.objects);
      };
    };
}
