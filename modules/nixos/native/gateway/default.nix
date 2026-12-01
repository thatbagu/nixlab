# The gateway without Kubernetes (vars.nix kubernetes.enable = false): Caddy
# on the (first) master serves every native app at https://<host>, proxying
# to the node it runs on. Certificates: with Cloudflare, Let's Encrypt over
# DNS-01 (security.acme, the token from the same secrets/k8s/ file the
# cluster would use); otherwise Caddy's own internal CA (devices trust it
# once: /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt).
# With pihole.enable, Pi-hole runs here too, natively: LAN DNS with ad
# blocking, every app's name pointing at this node (a vpn app's at its VPN
# address).
# Apps with exposure = "vpn" (it needs the VPN here, vpn.enable): Caddy
# answers them only to the VPN's subnet (or their vpnGroups' users), and
# every VPN peer may reach this machine's VPN address on 80/443 for them.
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

  withHost = lib.filter (a: a.host != null) (lib.attrValues nixidyEnv.config.nixlab.nativeApps);
  # Every routed app (exposure = "none": no route, no name, no certificate).
  apps = lib.filter (a: a.exposure != "none") withHost;
  # What "lan" lets in: your LAN, the VPN (natively, VPN users arrive with
  # their own addresses) and this machine. Caddy sees each client's own
  # address (no proxy in front of it).
  lanRanges = [
    k8sVars.lan.subnet
    k8sVars.vpn.subnet
    "127.0.0.1/8"
    "::1"
  ];
  statusExposure = userVars.statusPage.exposure or "lan";
  # vpn apps: reached at this machine's VPN address, where every peer may
  # connect (the firewall rule below), so lan apps refuse other peers than
  # admins there: those reach lan apps only at addresses their group's
  # allowedNetworks include, as before (the LAN address, normally).
  vpnRoutes = lib.filter (r: r.exposure == "vpn") routes;
  vpnIp = k8sVars.vpn.serverIp;
  admins = k8sVars.vpn.addressesOf [ "admin" ];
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
  statusPage = (userVars.statusPage.enable or false) && statusExposure != "none";
  statusHost = "status.${userVars.domain}";
  statusPort = 8099;
  healthchecks = nixidyEnv.config.nixlab.healthchecks or { };
  ddnsRecords =
    lib.optional k8sVars.nativeVpn {
      name = "vpn.${userVars.domain}";
      zone = userVars.domain;
      proxied = false;
    }
    # Public apps: their hosts at your public IP (lan ones get no record).
    ++ map (r: k8sVars.ddns.recordFor r.host) (lib.filter (r: r.exposure == "public") routes);
  ddnsAll = k8sVars.ddns.merge ddnsRecords;
  # What Caddy serves: each app, and the status page.
  routes =
    map (a: {
      inherit (a)
        host
        exposure
        vpnGroups
        responseHeaders
        ;
      target = "${addressOf a}:${toString a.port}";
    }) apps
    ++ lib.optional statusPage {
      host = statusHost;
      exposure = statusExposure;
      vpnGroups = null;
      responseHeaders = { };
      target = "127.0.0.1:${toString statusPort}";
    };
  errors = lib.concatMap (
    a:
    k8sVars.exposure.errors a.name a.exposure
    ++ k8sVars.exposure.vpnGroupErrors a.name a.exposure a.vpnGroups
  ) withHost;
  # Who a route lets in: lan (with the machine itself), vpn, or anyone.
  guard =
    r:
    if r.exposure == "lan" then
      ''
        @outside not remote_ip ${lib.concatStringsSep " " lanRanges}
        respond @outside 403
        ${lib.optionalString (vpnRoutes != [ ]) ''
          @vpn_door {
            vars {http.request.local.host} ${vpnIp}
            ${lib.optionalString (admins != [ ]) "not remote_ip ${lib.concatStringsSep " " admins}"}
          }
          respond @vpn_door 403
        ''}
      ''
    else if r.exposure == "vpn" then
      let
        sources = k8sVars.exposure.vpnSources r.vpnGroups;
      in
      if sources == [ ] then
        "respond 403\n"
      else
        ''
          @outside not remote_ip ${lib.concatStringsSep " " sources}
          respond @outside 403
        ''
    else
      "";
  addressOf =
    a:
    if a.node == hostname then
      "127.0.0.1"
    else
      (nixlab.nodes.byHostname userVars a.node).address or a.node;
in
{
  config = lib.mkIf here {
    assertions = [
      {
        assertion = errors == [ ];
        message = "nixlab: ${lib.concatStringsSep "; " errors}";
      }
      {
        # rathole hands everything from the tunnel to Caddy from this
        # machine's own address: Caddy can't tell the internet from your LAN.
        assertion = !(userVars.tunnel.enable or false) || !(lib.any (r: r.exposure == "lan") routes);
        message = "nixlab: exposure = \"lan\" (${
          lib.concatMapStringsSep ", " (r: r.host) (lib.filter (r: r.exposure == "lan") routes)
        }) can't be enforced with the tunnel (tunnel.enable): everything that comes through it reaches the gateway from this machine's own address, so the internet looks like your LAN. Set those to \"public\" or \"none\" (statusPage.exposure for the status page), or turn the tunnel off.";
      }
    ];
    services.caddy = {
      enable = true;
      virtualHosts = lib.listToAttrs (
        map (
          r:
          lib.nameValuePair r.host (
            {
              extraConfig = ''
                ${lib.optionalString (!cloudflare) "tls internal"}
                ${guard r}
                ${lib.optionalString (r.responseHeaders != { }) ''
                  header {
                    defer
                    ${lib.concatStrings (lib.mapAttrsToList (n: v: "${n} ${builtins.toJSON v}\n") r.responseHeaders)}
                  }
                ''}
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
        }) withHost;
      };
    };

    security.acme = lib.mkIf cloudflare {
      acceptTerms = true;
      defaults.email =
        if (userVars.acmeEmail or null) != null then userVars.acmeEmail else "admin@${userVars.domain}";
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
    systemd.services.nixlab-ddns = lib.mkIf (k8sVars.ddns.enable && ddnsAll != [ ]) {
      description = "Keep the public DNS records at the public IP (Cloudflare)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.curl
        pkgs.jq
      ];
      script = nixlab.ddns.script {
        records = ddnsAll;
        inherit (k8sVars.ddns) publicIp;
        inherit (userVars) domain;
        writer = "native";
        tokenFile = "$CREDENTIALS_DIRECTORY/token";
      };
      # The token (root's) handed to the unit's own user.
      serviceConfig = {
        Type = "oneshot";
        DynamicUser = true;
        LoadCredential = "token:${config.sops.secrets.nixlab-cloudflare-token.path}";
      };
    };
    systemd.timers.nixlab-ddns = lib.mkIf (k8sVars.ddns.enable && ddnsAll != [ ]) {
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
          # https://<app>.<domain> -> the gateway, on the LAN (a vpn app:
          # at this machine's VPN address, through the tunnel).
          hosts = map (r: "${if r.exposure == "vpn" then vpnIp else gatewayIp} ${r.host}") routes;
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
    # vpn apps: every VPN peer reaches them at this machine's VPN address
    # (Caddy decides who gets in).
    networking.firewall.extraCommands = lib.mkIf (vpnRoutes != [ ]) ''
      iptables -A nixos-fw -i wg0 -d ${vpnIp} -p tcp -m multiport --dports 80,443 -j nixos-fw-accept
    '';
    # Caddy's state (its internal CA, certificates) and ACME's, across reboots.
    environment.persistence."/persist".directories = [
      "/var/lib/caddy"
    ]
    ++ lib.optional cloudflare "/var/lib/acme"
    ++ lib.optional pihole "/var/lib/pihole";
  };
}
