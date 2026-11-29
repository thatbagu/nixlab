# The gateway without Kubernetes (vars.nix kubernetes.enable = false): Caddy
# on the (first) master serves every native app at https://<host>, proxying
# to the node it runs on. Certificates: with Cloudflare, Let's Encrypt over
# DNS-01 (security.acme, the token from the same secrets/k8s/ file the
# cluster would use); otherwise Caddy's own internal CA (devices trust it
# once: /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt).
# With pihole.enable, Pi-hole runs here too, natively: LAN DNS with ad
# blocking, every app's name pointing at this node.
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  secretsDir ? null,
  ...
}:

let
  k8sVars = import ../../../vars/derive.nix userVars;
  kube = userVars.kubernetes.enable or true;
  masters = nixlab.nodes.masters userVars;
  here = !kube && masters != [ ] && (lib.head masters).hostname == hostname;
  inherit (k8sVars) cloudflare;

  apps = lib.filter (a: a.host != null) (lib.attrValues nixidyEnv.config.nixlab.nativeApps);
  # LAN DNS without Kubernetes (pihole.enable = true): Pi-hole on this node,
  # every app's name pointing at it (the gateway).
  pihole = userVars.pihole.enable or false;
  gatewayIp = (lib.head masters).address or null;
  upstreams = lib.toList (
    userVars.upstreamDns or [
      "1.1.1.1"
      "9.9.9.9"
    ]
  );
  # The status page (statusPage.enable): Gatus here, at status.<domain>, a
  # monitor per native app, checked at its node and port.
  statusPage = userVars.statusPage.enable or false;
  statusHost = "status.${userVars.domain}";
  statusPort = 8099;
  healthchecks = nixidyEnv.config.nixlab.healthchecks or { };
  ddnsRecords =
    lib.optional k8sVars.nativeVpn {
      name = "vpn.${userVars.domain}";
      zone = userVars.domain;
      proxied = false;
    }
    ++ k8sVars.ddns.records;
  # What Caddy serves: each app, and the status page.
  routes =
    map (a: {
      inherit (a) host;
      target = "${addressOf a}:${toString a.port}";
    }) apps
    ++ lib.optional statusPage {
      host = statusHost;
      target = "127.0.0.1:${toString statusPort}";
    };
  addressOf =
    a:
    if a.node == hostname then
      "127.0.0.1"
    else
      (nixlab.nodes.byHostname userVars a.node).address or a.node;
in
{
  config = lib.mkIf here {
    services.caddy = {
      enable = true;
      virtualHosts = lib.listToAttrs (
        map (
          r:
          lib.nameValuePair r.host (
            {
              extraConfig = ''
                ${lib.optionalString (!cloudflare) "tls internal"}
                reverse_proxy ${r.target}
              '';
            }
            // lib.optionalAttrs cloudflare { useACMEHost = r.host; }
          )
        ) routes
      );
    };

    services.gatus = lib.mkIf statusPage {
      enable = true;
      settings = {
        web = {
          address = "127.0.0.1";
          port = statusPort;
        };
        ui.title = "${userVars.domain}: status";
        endpoints = map (a: {
          name = a.host;
          url = "http://${addressOf a}:${toString a.port}${healthchecks.${a.name} or "/"}";
          interval = "1m";
          # A refused connection has status 0: check it connected.
          conditions = [
            "[CONNECTED] == true"
            "[STATUS] < 400"
          ];
        }) apps;
      };
    };

    security.acme = lib.mkIf cloudflare {
      acceptTerms = true;
      defaults.email = userVars.acmeEmail or "admin@${userVars.domain}";
      certs = lib.listToAttrs (
        map (
          r:
          lib.nameValuePair r.host {
            dnsProvider = "cloudflare";
            environmentFile = config.sops.templates."nixlab-acme-cloudflare.env".path;
            inherit (config.services.caddy) group;
          }
        ) routes
      );
    };
    sops.secrets.nixlab-cloudflare-token = lib.mkIf (cloudflare && secretsDir != null) {
      sopsFile = secretsDir + "/${k8sVars.namespaces.dns}/cloudflare-api-token.yaml";
      format = "yaml";
      key = "stringData/api-token";
    };
    sops.templates."nixlab-acme-cloudflare.env" = lib.mkIf cloudflare {
      content = "CF_DNS_API_TOKEN=${config.sops.placeholder.nixlab-cloudflare-token}\n";
    };

    # DDNS with Cloudflare: the VPN's endpoint (vpn.<domain>, with the VPN on)
    # and your ddns.records, at your public IP (or their own address, or
    # cloudflare.publicIp): the same script as the cluster's (lib/ddns.nix).
    systemd.services.nixlab-ddns = lib.mkIf (k8sVars.ddns.enable && ddnsRecords != [ ]) {
      description = "Keep the public DNS records at the public IP (Cloudflare)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.curl
        pkgs.jq
      ];
      script = nixlab.ddns.script {
        records = ddnsRecords;
        inherit (k8sVars.ddns) publicIp;
        tokenFile = "$CREDENTIALS_DIRECTORY/token";
      };
      # The token (root's) handed to the unit's own user.
      serviceConfig = {
        Type = "oneshot";
        DynamicUser = true;
        LoadCredential = "token:${config.sops.secrets.nixlab-cloudflare-token.path}";
      };
    };
    systemd.timers.nixlab-ddns = lib.mkIf (k8sVars.ddns.enable && ddnsRecords != [ ]) {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitActiveSec = "${toString (nixlab.ddns.minutes k8sVars.ddns.publicIp)}min";
      };
    };

    services.pihole-ftl = lib.mkIf pihole {
      enable = true;
      openFirewallDNS = true;
      settings = {
        dns = {
          inherit upstreams;
          listeningMode = "LOCAL";
          # https://<app>.<domain> -> the gateway, on the LAN.
          hosts = map (r: "${gatewayIp} ${r.host}") routes;
        };
      };
    };

    # Ad blocking: Steven Black's list (from nixpkgs: updates with it, no
    # download at boot), loaded into Pi-hole's gravity database here. The
    # NixOS module's own list loading (services.pihole-ftl.lists) fails
    # against Pi-hole 6's API, so it stays unused.
    systemd.services.nixlab-pihole-blocklist = lib.mkIf pihole {
      description = "Load nixlab's blocklist into Pi-hole";
      wantedBy = [ "multi-user.target" ];
      after = [
        "pihole-ftl.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      requires = [ "pihole-ftl.service" ];
      path = [
        pkgs.sqlite
        pkgs.dig
        pkgs.procps
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = config.services.pihole-ftl.user;
        Group = config.services.pihole-ftl.group;
      };
      script =
        let
          pihole = lib.getExe config.services.pihole-ftl.piholePackage;
          inherit (config.services.pihole-ftl.settings.files) gravity;
        in
        ''
          set -eo pipefail
          [ -f ${gravity} ] || ${pihole} -g
          sqlite3 ${gravity} "INSERT OR IGNORE INTO adlist (address, enabled, comment, type) VALUES ('file://${pkgs.stevenblack-blocklist}/hosts', 1, 'nixlab: Steven Black (from nixpkgs)', 0);"
          ${pihole} -g
          # pihole -g tells FTL to reload the lists (SIGRTMIN), but an FTL that's
          # still starting up misses it and keeps serving without them. Until a
          # listed domain is blocked, tell it again.
          domain=$(sqlite3 ${gravity} "SELECT domain FROM gravity LIMIT 1;")
          for ((i = 0; i < 60; i++)); do
            [ "$(dig +short +time=1 +tries=1 -p ${
              toString (config.services.pihole-ftl.settings.dns.port or 53)
            } @127.0.0.1 "$domain" A)" = 0.0.0.0 ] && exit 0
            pkill -RTMIN -x pihole-FTL || true
            sleep 2
          done
          echo "Pi-hole isn't blocking the loaded lists ($domain still resolves); see: journalctl -u pihole-ftl" >&2
          exit 1
        '';
    };

    networking.firewall.allowedTCPPorts = [
      80
      443
    ];
    # Caddy's state (its internal CA, certificates) and ACME's, across reboots.
    environment.persistence."/persist".directories = [
      "/var/lib/caddy"
    ]
    ++ lib.optional cloudflare "/var/lib/acme"
    ++ lib.optional pihole "/var/lib/pihole";
  };
}
