{ lib, userVars }:

# Kubernetes Secrets made from secrets.yaml by the nixlab-secrets app
# (modules/k8s/platform/core/secrets.nix), in the cluster.
# They never go through git/Argo CD. Entries targeting the same secretName are
# merged key by key.
let
  vars = userVars._nixlab.derived;
  enabledUsers = lib.filterAttrs (_: user: user.enabled) vars.wireguardUsers;
  ns = vars.namespaces;
  # Pi-hole's admin password: which Secret is the lab's DNS' decision
  # (modules/core/dns adminSecret), the same for both runtimes.
  piholeAdmin = (import ../../core/dns { inherit lib; }).adminSecret vars;
  # The VPN's keys' Secret and Alertmanager's notification Secret: theirs to
  # name (modules/core/vpn keySecret, modules/core/monitoring secretName).
  wgSecret = (import ../../core/vpn { inherit lib; }).keySecret;
  notificationsSecret = (import ../../core/monitoring { inherit lib; }).secretName;
  # One key of a Secret, from a value in the secrets files.
  entry = namespace: secretName: secretKey: sopsSecretName: {
    inherit
      namespace
      secretName
      secretKey
      sopsSecretName
      ;
  };
in
# Pi-hole admin/API password: Pi-hole itself (in the cluster, or natively
# on its node: core.pihole) and external-dns' Pi-hole provider.
lib.optional (vars.layers.pihole || vars.core.pihole.node != null) (
  entry piholeAdmin.namespace piholeAdmin.name piholeAdmin.key piholeAdmin.value
)
++ lib.optional vars.layers.pihole (entry ns.dns "externaldns-pihole" "password" "pihole_password")
# The tunnel's token (tunnel.enable), read by the master's tunnel client.
++ lib.optional userVars.tunnel.enable (entry "tunnel" "tunnel" "token" "tunnel_token")
# The WireGuard server's keys and public endpoint (in the cluster, or
# natively without Kubernetes), and the peers' public keys (private keys stay
# on the clients).
++ lib.optionals (vars.layers.vpn || vars.nativeVpn) (
  [
    (entry ns.wireguard wgSecret "server-public-key" "wireguard_server_public_key")
    (entry ns.wireguard wgSecret "wg-server-endpoint" "wireguard_server_endpoint")
    (entry ns.wireguard wgSecret "server-private-key" "wireguard_server_private_key")
  ]
  ++ lib.mapAttrsToList (
    _: user: entry ns.wireguard wgSecret user.publicKeySecret user.publicKeySecret
  ) enabledUsers
)
# Cloudflare API token (cert-manager DNS-01, ExternalDNS, DDNS), only when the
# Cloudflare integration is enabled.
++ lib.optional vars.cloudflare (entry ns.dns "cloudflare-api-token" "api-token" "cloudflare_token")
# S3 credentials for backups (Longhorn's backup target, or the off-site copy).
# Longhorn reads these exact key names; AWS_ENDPOINTS isn't secret (`value`
# entries are literals, not SOPS keys).
++ lib.optionals vars.backups.needsS3Keys (
  [
    (entry ns.longhorn "backup-s3" "AWS_ACCESS_KEY_ID" "backup_s3_access_key_id")
    (entry ns.longhorn "backup-s3" "AWS_SECRET_ACCESS_KEY" "backup_s3_secret_access_key")
  ]
  ++ lib.optional (vars.backups.s3EndpointInUse != "") {
    namespace = ns.longhorn;
    secretName = "backup-s3";
    secretKey = "AWS_ENDPOINTS";
    value = vars.backups.s3EndpointInUse;
  }
)
# The Telegram proxy's secret (32 hex characters).
++ lib.optional vars.features.telegramProxy (
  entry ns.telegramProxy "telegram-proxy-secrets" "secret" "telegram_proxy_secret"
)
# Monitoring: Grafana's admin login and the enabled notification channels'
# secrets (mounted into Alertmanager as files).
++ lib.optionals vars.monitoring.enable (
  let
    inherit (vars.monitoring) alerts;
    notify =
      enabled: key: sops:
      lib.optional enabled (entry ns.monitoring notificationsSecret key sops);
  in
  [
    {
      namespace = ns.monitoring;
      secretName = "grafana-admin";
      secretKey = "admin-user";
      value = "admin";
    }
    (entry ns.monitoring "grafana-admin" "admin-password" "grafana_admin_password")
  ]
  ++ notify alerts.telegram.enable "telegram-bot-token" "monitoring_telegram_bot_token"
  ++ notify alerts.discord.enable "discord-webhook-url" "monitoring_discord_webhook_url"
  ++ notify alerts.email.enable "smtp-password" "monitoring_smtp_password"
  ++ notify alerts.webhook.enable "webhook-url" "monitoring_webhook_url"
  ++ notify alerts.ntfy.enable "ntfy-url" "monitoring_ntfy_url"
  ++ notify alerts.deadMansSwitch.enable "deadmans-switch-url" "monitoring_deadmans_switch_url"
)
