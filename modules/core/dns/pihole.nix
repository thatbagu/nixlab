# Pi-hole (dns.provider = "pihole", the default), on each runtime (over
# kubernetes.nix's and native.nix's fields):
#   kubernetes  the Helm chart (modules/k8s/platform/dns/pihole.nix); routed
#               names reach it through ExternalDNS (externaldns.nix: its
#               Pi-hole provider, externalDns below), which watches the
#               gateway's HTTPRoutes and writes each name at the address
#               Kubernetes gives the gateway: dynamic, so its own records are
#               only the names no route publishes, the VPN-only ones. Those
#               records stay when a route goes (Pi-hole keeps no owner):
#               nixlab-dns-records removes them (recordsCleanup). Its web UI
#               at its own names (selfNames); its volume backed up per app
#               (backupClaim).
#   native      Pi-hole FTL on pihole.node (modules/nixos/native/pihole),
#               every name as a static record.
{ lib }:

{
  title = "Pi-hole";
  # The apps whose Helm values overrides.<app> changes (modules/k8s/
  # overrides.nix): refused with another provider.
  overrides = [ "pihole" ];
  # dns.dnssec maps to Pi-hole v6's own dns.dnssec (pihole.toml;
  # FTLCONF_dns_dnssec natively, the chart's `ftl` map on Kubernetes - both
  # modules/nixos/native/pihole and modules/k8s/platform/dns/pihole.nix).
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
    # one machine, piholeIp's port 80 is the gateway's), its admin password
    # (Pi-hole's v6 API is the only one since external-dns 0.22, which
    # removed --pihole-api-version: passing it stops it from starting).
    externalDns = derived: {
      provider = "pihole";
      env = [
        {
          name = "EXTERNAL_DNS_PIHOLE_SERVER";
          value = "http://pihole-web.${derived.namespaces.pihole}.svc.cluster.local";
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
    externalDns = _: null;
    recordsCleanup = _: null;
    # (Its state is the node's: /persist.)
    backupClaim = _: null;
    metrics = null;
  };
}
