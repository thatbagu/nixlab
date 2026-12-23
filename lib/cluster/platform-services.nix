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
      switch = "longhorn.enable";
      namespace = "longhorn";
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
    };
    backups = {
      file = "modules/k8s/platform/core/backups.nix";
      apps = [ "backups" ];
      on = "backups-s3";
      off = "default";
      switch = "backups.enable";
      namespace = "longhorn";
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
    };
    monitoring = {
      file = "modules/k8s/platform/core/monitoring.nix";
      apps = [ "monitoring" ];
      on = "monitoring";
      off = "default";
      switch = "monitoring.enable";
      namespace = "monitoring";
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
      # vars.layers.pihole && vars.dnsProvider == "adguard";`.
      switch = "pihole.enable with dns.provider = \"adguard\"";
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
      # vars.layers.pihole && vars.dnsProvider == "blocky";`.
      switch = "pihole.enable with dns.provider = \"blocky\"";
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
      # vars.layers.pihole && vars.dnsProvider == "technitium";`.
      switch = "pihole.enable with dns.provider = \"technitium\"";
      namespace = "technitium";
    };
    ca-page = {
      file = "modules/k8s/platform/dns/ca-page.nix";
      apps = [ "ca" ];
      on = "sso";
      off = "default";
      # modules/vars/derived.nix webUiSpecs.ca: `on = d.layers.certManager
      # && !d.cloudflare;`, `cfg = config.certManager.caPage;` (the "sso"
      # lab variant turns it on: cloudflare.enable = false).
      switch = "certManager.caPage.enable (only without cloudflare.enable)";
      namespace = "ca";
    };
    cert-manager = {
      file = "modules/k8s/platform/dns/cert-manager.nix";
      apps = [
        "cert-manager"
        "cert-manager-issuers"
      ];
      on = "default";
      off = "minimal";
      switch = "certManager.enable";
      namespace = "dns";
    };
    ddns = {
      file = "modules/k8s/platform/dns/ddns.nix";
      apps = [ "cloudflare-ddns" ];
      on = "default";
      off = "no-cloudflare";
      # modules/vars/derived.nix: `d.ddns.enable = d.cloudflare &&
      # config.cloudflare.ddns.enable;`.
      switch = "cloudflare.enable && cloudflare.ddns.enable";
      namespace = "dns";
    };
    externaldns = {
      file = "modules/k8s/platform/dns/externaldns.nix";
      apps = [
        "externaldns-pihole"
        "externaldns-cloudflare"
      ];
      on = "default";
      off = "minimal";
      # Two instances, each with its own switch (modules/k8s/platform/dns/
      # externaldns.nix): pihole.enable with Pi-hole as the lab's DNS for
      # the Pi-hole one, cloudflare.enable for the Cloudflare one.
      switch = "pihole.enable with dns.provider = \"pihole\" (to Pi-hole), cloudflare.enable (to Cloudflare)";
      namespace = "dns";
    };
    pihole = {
      file = "modules/core/dns/providers/pihole/kubernetes.nix";
      apps = [ "pihole" ];
      on = "default";
      off = "minimal";
      switch = "pihole.enable with dns.provider = \"pihole\" (the default)";
      namespace = "pihole";
    };
    vpn = {
      file = "modules/k8s/platform/vpn/default.nix";
      apps = [ "wireguard" ];
      on = "default";
      off = "minimal";
      switch = "vpn.enable";
      namespace = "wireguard";
    };
  };
}
