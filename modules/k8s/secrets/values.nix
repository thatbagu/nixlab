# Where each Secret value comes from, by its name (the name it had in the old
# secrets.yaml; several Secrets may carry the same value). `nixlab secrets
# -- sync` fills in everything it can by itself and only asks for the rest:
#   { generate = "hex"; length = N; }   random, N bytes as hex
#   { generate = "wireguard"; pair; half = "private" | "public"; }
#                                       a WireGuard key pair, both halves at once
#   { default = "..."; }                a fixed starting value
#   { external = "hint"; }              from somewhere else: you're asked
# A database's password also says how to change it in the database
# (database = "..."): the database keeps the one it was created with, so
# `nixlab secrets set` asks before replacing it.
# A value not listed here (your own Secrets) is external, unless its app
# says otherwise.
vars:

let
  hex = length: {
    generate = "hex";
    inherit length;
  };
  wireguard = half: {
    generate = "wireguard";
    pair = "wireguard_server";
    inherit half;
  };
in
{
  pihole_password = hex 24;
  # AdGuard Home's admin password: plain text here (nixlab secrets get
  # reads it, to log in); hashed into its config at deploy time
  # (modules/core/dns/providers/adguard/contract.nix
  # adminPasswordPlaceholder), never stored hashed.
  adguard_admin_password = hex 24;
  # Technitium DNS Server's admin password: plain text here too (nixlab
  # secrets get reads it, to log in); read as is by Technitium itself at
  # its own first start and by the apply script's own login call, every
  # start (modules/core/dns/providers/technitium/contract.nix), never
  # hashed or templated.
  technitium_admin_password = hex 24;
  # The tunnel to a VPS (tunnel.enable): the same token on both ends.
  tunnel_token = hex 32;
  grafana_admin_password = hex 24;
  backup_restic_password = hex 32;
  telegram_proxy_secret = hex 16;

  wireguard_server_private_key = wireguard "private";
  wireguard_server_public_key = wireguard "public";
  wireguard_server_endpoint =
    if vars.cloudflare then
      { default = "vpn.${vars.domain}"; }
    else
      { external = "the public IP or DNS name VPN clients connect to"; };

  auth_client_id.external = "the OAuth client ID from your login provider (auth.provider), with https://login.${vars.domain}/oauth2/callback as its callback URL";
  auth_client_secret.external = "that OAuth client's secret";
  cloudflare_token.external = "a Cloudflare API token with Zone:DNS:Edit for ${vars.domain} (https://dash.cloudflare.com/profile/api-tokens)";
  backup_s3_access_key_id.external =
    if vars.backups.appendOnly then
      "your S3 access key ID (backups), of a key that can't delete (backups.appendOnly; docs/backups.md: Key scoping)"
    else
      "your S3 access key ID (backups)";
  backup_s3_secret_access_key.external = "your S3 secret access key (backups)";
  # backups.appendOnly: in secrets.yaml, for the master only.
  backup_prune_s3_access_key_id.external = "the access key ID of a second S3 key, with delete rights, that only the master gets and prunes old backups with (backups.appendOnly; backup_s3_* then needs none: docs/backups.md)";
  backup_prune_s3_secret_access_key.external = "that prune key's secret access key";
  monitoring_telegram_bot_token.external = "your Telegram bot's token (@BotFather)";
  monitoring_discord_webhook_url.external = "your Discord channel's webhook URL";
  monitoring_smtp_password.external = "the password of your SMTP account (email alerts)";
  monitoring_webhook_url.external = "the URL alerts are POSTed to";
  monitoring_ntfy_url.external = "your ntfy topic's URL, e.g. https://ntfy.sh/<topic>";
  monitoring_deadmans_switch_url.external = "the URL pinged while monitoring works, e.g. a healthchecks.io check";
}
