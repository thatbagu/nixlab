# The gateway without Kubernetes (vars.nix kubernetes.enable = false): Caddy
# on the gateway's node (gateway.node, default the first master) serves
# every native app at https://<host>, proxying to the node it runs on. The
# status page and DDNS run there too. Certificates: with Cloudflare, Let's
# Encrypt over DNS-01 (security.acme, the token from the same secrets/k8s/
# file the cluster would use); otherwise Caddy's own internal CA (devices
# trust it once:
# /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt).
# (Pi-hole, which points every app's name here, has its own node:
# ../pihole.)
# Apps with exposure = "vpn" (it needs the VPN on this node, vpn.enable and
# vpn.node = gateway.node: vars/derived.nix exposure.errors): Caddy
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
  derived,
  secretsDir ? null,
  ...
}:

let
  here = derived.core.gateway.node == hostname;
  inherit (derived) cloudflare;

  withHost = lib.filter (a: a.host != null) (lib.attrValues nixidyEnv.config.nixlab.nativeApps);
  # What Caddy serves: every routed app (exposure = "none": no route, no
  # name, no certificate), then the status page; the same list the lab's
  # DNS names (core/dns/native.nix).
  served = (import ../../../core/dns { inherit lib; }).implementations.native.routes {
    inherit userVars;
    nixidy = nixidyEnv.config;
  };
  # What "lan" lets in: your LAN, the VPN (natively, VPN users arrive with
  # their own addresses) and this machine. Caddy sees each client's own
  # address (no proxy in front of it).
  lanRanges = [
    derived.lan.subnet
    derived.vpn.subnet
    "127.0.0.1/8"
    "::1"
  ];
  # vpn apps: reached at this machine's VPN address, where every peer may
  # connect (the firewall rule below), so lan apps refuse other peers than
  # admins there: those reach lan apps only at addresses their group's
  # allowedNetworks include, as before (the LAN address, normally).
  vpnRoutes = lib.filter (r: r.exposure == "vpn") routes;
  vpnIp = derived.vpn.serverIp;
  admins = derived.vpn.addressesOf [ "admin" ];
  # The status page (statusPage.enable): Gatus here, at status.<domain>, a
  # monitor per native app, checked at its node and port.
  statusPage = lib.any (r: r.app == null) served;
  statusPort = 8099;
  healthchecks = nixidyEnv.config.nixlab.healthchecks or { };
  ddnsRecords =
    lib.optional derived.nativeVpn {
      name = "vpn.${userVars.domain}";
      zone = userVars.domain;
      proxied = false;
    }
    # Public apps: their hosts at your public IP (lan ones get no record).
    ++ map (r: derived.ddns.recordFor r.host) (lib.filter (r: r.exposure == "public") routes);
  ddnsAll = derived.ddns.merge ddnsRecords;
  routes = map (
    r:
    if r.app == null then
      {
        host = lib.head r.hosts;
        inherit (r) exposure;
        vpnGroups = null;
        responseHeaders = { };
        target = "127.0.0.1:${toString statusPort}";
      }
    else
      {
        inherit (r.app)
          host
          exposure
          vpnGroups
          responseHeaders
          ;
        target = "${addressOf r.app}:${toString r.app.port}";
      }
  ) served;
  errors = lib.concatMap (
    a:
    derived.exposure.errors a.name a.exposure
    ++ derived.exposure.vpnGroupErrors a.name a.exposure a.vpnGroups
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
        sources = derived.exposure.vpnSources r.vpnGroups;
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
        assertion = !userVars.tunnel.enable || !(lib.any (r: r.exposure == "lan") routes);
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
      sopsFile = secretsDir + "/${derived.namespaces.dns}/cloudflare-api-token.yaml";
      format = "yaml";
      key = "stringData/api-token";
    };
    sops.templates."nixlab-acme-cloudflare.env" = lib.mkIf cloudflare {
      content = "CF_DNS_API_TOKEN=${config.sops.placeholder.nixlab-cloudflare-token}\n";
    };

    # DDNS with Cloudflare: the VPN's endpoint (vpn.<domain>, with the VPN on)
    # and your ddns.records, at your public IP (or their own address, or
    # cloudflare.publicIp): the same script as the cluster's (lib/ddns.nix).
    systemd.services.nixlab-ddns = lib.mkIf (derived.ddns.enable && ddnsAll != [ ]) {
      description = "Keep the public DNS records at the public IP (Cloudflare)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.curl
        pkgs.jq
      ];
      script = nixlab.ddns.script {
        records = ddnsAll;
        inherit (derived.ddns) publicIp;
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
    systemd.timers.nixlab-ddns = lib.mkIf (derived.ddns.enable && ddnsAll != [ ]) {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitActiveSec = "${toString (nixlab.ddns.minutes derived.ddns.publicIp)}min";
      };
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
    ++ lib.optional cloudflare "/var/lib/acme";
  };
}
