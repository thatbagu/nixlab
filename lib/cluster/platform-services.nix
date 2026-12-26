# The platform services (modules/k8s/platform/<area>/<name>.nix, named by
# modules/k8s/interface.nix's docs.services): one source of truth for
# tests/generate/platform.nix (which lab variant turns each on and off,
# and which Application(s) it owns: the platform-<name>-leftovers checks,
# which turn it off and assert none of those Applications render) and
# modules/k8s/platform/_page.nix (docs/platform-services.md: its vars.nix
# switch and its namespace, in the same words). Read the module (and, for
# switch and namespace, the lab variants in tests/labs.nix named by `on`
# and `off`) before changing an entry: a wrong one here is wrong in both
# the docs and the test's `on`/`off` lab.
#
# title, description, homepage, icon: for the website's Apps page and
# docs/catalog.md's "Built in" table (lib/build/catalog-site.nix), which
# lists every entry here whose switch isn't null (always-on glue, not a
# distinct "part": secrets, web-uis) and whose apps don't collide with a
# provider contract's own key (dns's pihole/adguard/blocky/technitium,
# gateway's traefik: already listed by core/dns's and core/gateway's own
# providers, kind = "core" there too) - set on only the entries that pass
# both, below.
{
  services = {
    longhorn = {
      file = "modules/k8s/platform/core/longhorn.nix";
      apps = [
        "longhorn"
        "longhorn-monitoring"
      ];
      on = "default";
      off = "minimal";
      switch = "storage.enable";
      namespace = "longhorn";
      title = "Longhorn";
      description = "Replicated storage for every volume: a node dies, the volume is still there.";
      homepage = "https://longhorn.io/";
      icon = "longhorn";
    };
    metallb = {
      file = "modules/k8s/platform/core/metallb.nix";
      apps = [
        "metallb"
        "metallb-config"
      ];
      on = "default";
      off = "minimal";
      switch = "metallb.enable";
      namespace = "metallb";
      title = "MetalLB";
      description = "Gives services (the gateway, Pi-hole, the VPN) a fixed LAN address, announced by L2.";
      homepage = "https://metallb.io/";
      icon = "metallb";
    };
    gateway = {
      file = "modules/k8s/platform/core/gateway.nix";
      apps = [
        "traefik"
        "cilium-gateway"
      ];
      on = "default";
      off = "minimal";
      switch = "ingress.enable";
      namespace = "gateway";
    };
    secrets = {
      file = "modules/k8s/platform/core/secrets.nix";
      apps = [
        "nixlab-secrets"
        "nixlab-secrets-apps"
      ];
      on = "default";
      # No isolated off state: it always runs (modules/vars/derived.nix,
      # the secrets render), so it has no vars.nix switch of its own.
      off = null;
      switch = null;
      # Spans several (nixlab-shared, nixlab-secrets, every app's own).
      namespace = null;
    };
    edge = {
      file = "modules/k8s/platform/core/edge.nix";
      apps = [ "haproxy" ];
      on = "edge";
      off = "default";
      switch = "edge.enable";
      namespace = "gateway";
      title = "Edge proxy";
      description = "The edge proxy: SNI routing in front of the gateway, by raw TCP.";
      homepage = "https://www.haproxy.org/";
      icon = "haproxy";
    };
    backups = {
      file = "modules/k8s/platform/core/backups.nix";
      apps = [ "backups" ];
      on = "backups-s3";
      off = "default";
      switch = "backups.enable";
      namespace = "longhorn";
      title = "Volume backups";
      description = "Longhorn's volume backups, to S3 or NFS, nightly.";
      homepage = "https://rclone.org/";
      icon = "rclone";
    };
    app-backups = {
      file = "modules/k8s/platform/core/app-backups.nix";
      apps = [
        "snapshot-controller"
        "volsync"
      ];
      on = "app-backups";
      off = "default";
      # modules/k8s/platform/core/app-backups.nix: `on = a.enable &&
      # vars.kube;` with `a = vars.backups.apps`.
      switch = "backups.apps.enable";
      # volsync in volsync-system, snapshot-controller in its own.
      namespace = null;
      title = "Per-app backups";
      description = "Each app's own volumes, with restic, to S3: what carries data between runtimes.";
      homepage = "https://volsync.readthedocs.io/";
      # No dedicated VolSync icon in homarr-labs/dashboard-icons:
      # "backrest" (a restic web UI) stands in for the restic-based idea.
      icon = "backrest";
    };
    monitoring = {
      file = "modules/k8s/platform/core/monitoring.nix";
      apps = [ "monitoring" ];
      on = "monitoring";
      off = "default";
      switch = "monitoring.enable";
      namespace = "monitoring";
      title = "Monitoring";
      description = "Prometheus and Alertmanager on Kubernetes: the light flavor, or full (with Grafana).";
      homepage = "https://grafana.com/";
      icon = "grafana";
    };
    web-uis = {
      file = "modules/k8s/platform/core/web-uis.nix";
      apps = [ ];
      on = "default";
      # Piggybacks the UIs' own services: no isolated off state.
      off = null;
      switch = null;
      namespace = null;
    };
    adguard = {
      file = "modules/core/dns/providers/adguard/kubernetes.nix";
      apps = [ "adguard" ];
      # One machine with AdGuard Home as the lab's DNS (tests/labs/
      # cluster.nix, vm-dns-adguard's).
      on = "single-adguard-vm";
      off = "default";
      # modules/core/dns/providers/adguard/kubernetes.nix: `on =
      # vars.layers.dns && vars.dnsProvider == "adguard";`.
      switch = "dns.enable with dns.provider = \"adguard\"";
      namespace = "adguard";
    };
    blocky = {
      file = "modules/core/dns/providers/blocky/kubernetes.nix";
      apps = [ "blocky" ];
      # One machine with Blocky as the lab's DNS (tests/labs/cluster.nix,
      # vm-dns-blocky's).
      on = "single-blocky-vm";
      off = "default";
      # modules/core/dns/providers/blocky/kubernetes.nix: `on =
      # vars.layers.dns && vars.dnsProvider == "blocky";`.
      switch = "dns.enable with dns.provider = \"blocky\"";
      namespace = "dns";
    };
    technitium = {
      file = "modules/core/dns/providers/technitium/kubernetes.nix";
      apps = [ "technitium" ];
      # One machine with Technitium DNS Server as the lab's DNS
      # (tests/labs/cluster.nix, vm-dns-technitium's).
      on = "single-technitium-vm";
      off = "default";
      # modules/core/dns/providers/technitium/kubernetes.nix: `on =
      # vars.layers.dns && vars.dnsProvider == "technitium";`.
      switch = "dns.enable with dns.provider = \"technitium\"";
      namespace = "technitium";
    };
    ca-page = {
      file = "modules/core/tls/ca-page.nix";
      apps = [ "ca" ];
      on = "sso";
      off = "default";
      # modules/vars/derived.nix webUiSpecs.ca: `on = d.layers.certManager
      # && !d.cloudflare;`, `cfg = config.certManager.caPage;` (the "sso"
      # lab variant turns it on: cloudflare.enable = false).
      switch = "certManager.caPage.enable";
      switchNote = "Only without cloudflare.enable.";
      namespace = "ca";
      title = "Internal CA";
      description = "Downloads the internal CA's certificate, when it's in use.";
      homepage = "https://cert-manager.io/docs/configuration/selfsigned/";
      # Representative only (nixlab's internal CA is cert-manager's own
      # self-signed issuer, not step-ca): no dedicated icon for that.
      icon = "step-ca";
    };
    cert-manager = {
      file = "modules/core/tls/cert-manager.nix";
      apps = [
        "cert-manager"
        "cert-manager-issuers"
      ];
      on = "default";
      off = "minimal";
      switch = "certManager.enable";
      namespace = "dns";
      title = "cert-manager";
      description = "Certificates for every route: Let's Encrypt (DNS-01), or the internal CA.";
      homepage = "https://cert-manager.io/";
      icon = "cert-manager";
    };
    ddns = {
      file = "modules/core/dns/records/ddns.nix";
      apps = [ "cloudflare-ddns" ];
      on = "default";
      off = "no-cloudflare";
      # modules/vars/derived.nix: `d.ddns.enable = d.cloudflare &&
      # config.cloudflare.ddns.enable;`.
      switch = "cloudflare.ddns.enable";
      switchNote = "Needs cloudflare.enable too.";
      namespace = "dns";
      title = "Dynamic DNS";
      description = "Keeps Cloudflare's DNS records at your public IP, for public apps and the VPN's endpoint.";
      homepage = "https://www.cloudflare.com/";
      icon = "cloudflare";
    };
    externaldns = {
      file = "modules/core/dns/records/externaldns.nix";
      apps = [
        "externaldns-pihole"
        "externaldns-cloudflare"
      ];
      on = "default";
      off = "minimal";
      # Two instances, each with its own switch (modules/core/dns/records/
      # externaldns.nix): dns.enable with Pi-hole as the lab's DNS for
      # the Pi-hole one, cloudflare.enable for the Cloudflare one.
      switch = "dns.enable";
      switchNote = "Records go to Pi-hole with dns.provider = \"pihole\", and to Cloudflare with cloudflare.enable.";
      namespace = "dns";
      title = "ExternalDNS";
      description = "Publishes routed names to Pi-hole and Cloudflare at the address Kubernetes gives the gateway.";
      homepage = "https://github.com/kubernetes-sigs/external-dns";
      # No dedicated ExternalDNS icon in homarr-labs/dashboard-icons:
      # "kubernetes" stands in (it's a Kubernetes controller).
      icon = "kubernetes";
    };
    pihole = {
      file = "modules/core/dns/providers/pihole/kubernetes.nix";
      apps = [ "pihole" ];
      on = "default";
      off = "minimal";
      switch = "dns.enable with dns.provider = \"pihole\" (the default)";
      namespace = "pihole";
    };
    vpn = {
      file = "modules/k8s/platform/vpn/default.nix";
      apps = [ "wireguard" ];
      on = "default";
      off = "minimal";
      switch = "vpn.enable";
      namespace = "wireguard";
      title = "VPN";
      description = "WireGuard: your own VPN, per-user and per-group access, and single sign-on's Dex (sso.provider = \"dex\").";
      homepage = "https://www.wireguard.com/";
      icon = "wireguard";
    };
  };
}
