# Pi-hole (dns.provider = "pihole", the default), on each runtime (over
# kubernetes.nix's and native.nix's fields):
#   kubernetes  the Helm chart (kubernetes.nix); routed
#               names reach it through ExternalDNS (externaldns.nix: its
#               Pi-hole provider, externalDns below), which watches the
#               gateway's HTTPRoutes and writes each name at the address
#               Kubernetes gives the gateway: dynamic, so its own records are
#               only the names no route publishes, the VPN-only ones. Those
#               records stay when a route goes (Pi-hole keeps no owner):
#               nixlab-dns-records removes them (recordsCleanup). Its web UI
#               at its own names (selfNames); its volume backed up per app
#               (backupClaim).
#   native      Pi-hole FTL on dns.node (native.nix),
#               every name as a static record.
{ lib }:

{
  title = "Pi-hole";
  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix): a card like a catalog app's, kind =
  # "core", with dns.provider's alternatives derived from `providers`
  # (modules/core/dns/default.nix) instead of listed here.
  description = "Network-wide DNS and ad blocking with a web UI and query log; the lab's default DNS server.";
  homepage = "https://pi-hole.net/";
  # homarr-labs/dashboard-icons' svg/pi-hole.svg (pins/default.nix icons).
  icon = "pi-hole";
  # core (docs/catalog-entries.md, "Core provider tiers"): the lab's default DNS
  # server, with a web UI and query log. A test checks exactly one DNS
  # provider is core (tests/unit/core-dns.nix).
  tier = "core";
  # The apps whose Helm values overrides.<app> changes (modules/k8s/
  # overrides.nix): refused with another provider.
  overrides = [ "pihole" ];
  # dns.dnssec maps to Pi-hole v6's own dns.dnssec (pihole.toml;
  # FTLCONF_dns_dnssec natively, the chart's `ftl` map on Kubernetes - both
  # native.nix and kubernetes.nix).
  dnssec = true;
  # The Secret with its admin password, the same on both runtimes:
  # generated (`value`: pihole_password, modules/k8s/secrets/values.nix) into
  # secrets/k8s/<namespace>/<name>.yaml, read by the chart in the cluster
  # and natively by sops-nix on Pi-hole's node.
  adminSecret = derived: {
    namespace = derived.namespaces.pihole;
    name = "pihole-admin";
    key = "password";
    value = "pihole_password";
  };

  kubernetes = {
    name = "Pi-hole on Kubernetes (names from ExternalDNS)";
    recordsFromRoutes = true;
    gatewayAddress = _: null;
    lanGatewayAddress = _: null;
    # Its web UI, routed by the gateway (http://pihole.home, http://pihole.test)
    # and in its own hosts file.
    selfNames = derived: [
      "pihole.home"
      "pihole.test"
      "pihole.${derived.domain}"
    ];
    # ExternalDNS' Pi-hole provider: its web service inside the cluster (on
    # one machine, dns.address's port 80 is the gateway's), its admin password
    # (Pi-hole's v6 API is the only one since external-dns 0.22, which
    # removed --pihole-api-version: passing it stops it from starting).
    externalDns = derived: net: {
      provider = "pihole";
      env = [
        {
          name = "EXTERNAL_DNS_PIHOLE_SERVER";
          value = net.serviceUrl {
            name = "pihole-web";
            namespace = derived.namespaces.pihole;
          };
        }
        {
          name = "EXTERNAL_DNS_PIHOLE_PASSWORD";
          valueFrom.secretKeyRef = {
            name = "externaldns-pihole";
            key = "password";
          };
        }
      ];
      extraArgs = [
        "--pihole-tls-skip-verify"
        "--txt-owner-id=k8s"
      ];
      # Its password's Secret (ExternalDNS' namespace): Pi-hole's admin
      # password.
      secret = {
        name = "externaldns-pihole";
        key = "password";
        value = "pihole_password";
      };
    };
    recordsCleanup = derived: { namespace = derived.namespaces.pihole; };
    backupClaim = derived: {
      namespace = derived.namespaces.pihole;
      claim = "pihole";
    };
    metrics = null;
  };
  native = {
    name = "Pi-hole natively (static records)";
    recordsFromRoutes = false;
    # (No web UI route natively.)
    selfNames = _: [ ];
    externalDns = _: _: null;
    recordsCleanup = _: null;
    # (Its state is the node's: /persist.)
    backupClaim = _: null;
    metrics = null;
  };
}
