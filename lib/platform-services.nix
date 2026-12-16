# The platform services (modules/k8s/platform/<area>/<name>.nix, named by
# modules/k8s/interface.nix's docs.services): their vars.nix switch (read
# off the module that gates their main `applications.*`: null for one with
# no switch of its own, always on with kubernetes.enable) and their
# namespace (vars.namespaces's own key, or a literal one, where the service
# is a single namespace; null where it spans several). Kept here, not
# re-derived from the modules' text, so tests/unit/docs-fields.nix and
# modules/k8s/platform/_page.nix (docs/platform-services.md) share one list.
{
  names = [
    "longhorn"
    "metallb"
    "gateway"
    "secrets"
    "edge"
    "backups"
    "app-backups"
    "monitoring"
    "web-uis"
    "ca-page"
    "cert-manager"
    "ddns"
    "externaldns"
    "pihole"
    "vpn"
  ];

  switch = {
    longhorn = "longhorn.enable";
    metallb = "metallb.enable";
    gateway = "ingress.enable";
    secrets = null;
    edge = "edge.enable";
    backups = "backups.enable";
    "app-backups" = null;
    monitoring = "monitoring.enable";
    "web-uis" = null;
    "ca-page" = "certManager.caPage.enable";
    "cert-manager" = "certManager.enable";
    ddns = "cloudflare.ddns.enable";
    externaldns = null;
    pihole = "pihole.enable";
    vpn = "vpn.enable";
  };

  # vars.namespaces's own key for the service's namespace (derived.nix),
  # where it uses one; a literal string where it's fixed but not in
  # vars.namespaces; null where it has none, or more than one.
  namespace = {
    longhorn = "longhorn";
    metallb = "metallb";
    gateway = "gateway";
    secrets = null;
    edge = "gateway";
    backups = "longhorn";
    "app-backups" = "volsync-system";
    monitoring = "monitoring";
    "web-uis" = null;
    "ca-page" = "dns";
    "cert-manager" = "dns";
    ddns = "dns";
    externaldns = "dns";
    pihole = "pihole";
    vpn = "wireguard";
  };
}
