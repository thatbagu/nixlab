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
# What it serves, to whom, with which certificates, and the public names:
# the gateway's shared values (modules/core/gateway), the same on
# Kubernetes.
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

  # The gateway's shared values (core/gateway/), its native side: what
  # Caddy serves (every routed native app, then the status page; the same
  # list the lab's DNS names), who each route lets in (lan: your LAN, the
  # VPN and this machine; vpn: its vpnGroups' users, or every VPN user),
  # the certificates, the public names.
  gw = (import ../../../core/gateway { inherit lib; }).for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
  };
  inherit (gw) routes;
  letsencrypt = gw.tls.mode == "letsencrypt";
  # vpn apps: reached at this machine's VPN address, where every peer may
  # connect (the firewall rule below), so lan apps refuse other peers than
  # admins there: those reach lan apps only at addresses their group's
  # allowedNetworks include, as before (the LAN address, normally).
  vpnRoutes = lib.filter (r: r.exposure == "vpn") routes;
  vpnIp = derived.vpn.serverIp;
  admins = derived.vpn.addressesOf [ "admin" ];
  # The status page (statusPage.enable): Gatus here, at status.<domain>, a
  # monitor per native app, checked at its node and port; what it monitors
  # and how is the lab's status page, the same on Kubernetes (core/status/).
  status = (import ../../../core/status { inherit lib; }).for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
  };
  # DDNS: the VPN's endpoint (with the VPN on), the public apps' hosts at
  # your public IP (lan ones get no record), your own (core/gateway/).
  ddnsAll = gw.ddns.records;
  # Routes with rules (routeRules: core/gateway/rules.nix): a site of their
  # own, its allow-list then its rules inside one `route` (./rules.nix).
  rulesOf = import ./rules.nix {
    inherit lib;
    inherit ((import ../../../core/gateway { inherit lib; })) rules;
  };
  ruleSite =
    r:
    lib.nameValuePair r.host (
      {
        extraConfig = ''
          ${lib.optionalString (!letsencrypt) "tls internal"}
          ${rulesOf { inherit guard r; }}
        '';
      }
      // lib.optionalAttrs letsencrypt { useACMEHost = r.host; }
    );
  # Who a route lets in (its shared sources: null for anyone); lan routes
  # also refuse the VPN's other peers at this machine's VPN address.
  guard =
    r:
    if r.exposure == "lan" then
      ''
        @outside not remote_ip ${lib.concatStringsSep " " r.sources}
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
      if r.sources == [ ] then
        "respond 403\n"
      else
        ''
          @outside not remote_ip ${lib.concatStringsSep " " r.sources}
          respond @outside 403
        ''
    else
      "";
in
{
  config = lib.mkIf here {
    assertions = [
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
      virtualHosts =
        lib.listToAttrs (
          map (
            r:
            lib.nameValuePair r.host (
              {
                extraConfig = ''
                  ${lib.optionalString (!letsencrypt) "tls internal"}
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
              // lib.optionalAttrs letsencrypt { useACMEHost = r.host; }
            )
          ) (lib.filter (r: r.rules == null) routes)
        )
        // lib.listToAttrs (map ruleSite (lib.filter (r: r.rules != null) routes));
    };

    services.gatus = lib.mkIf status.enable {
      enable = true;
      settings = status.gatus;
    };

    security.acme = lib.mkIf letsencrypt {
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
    sops.templates."nixlab-acme-cloudflare.env" = lib.mkIf letsencrypt {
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
        # Stopped if still running after 4 minutes, as the cluster's
        # CronJob (k8s/platform/dns/ddns.nix): the timer starts it again.
        TimeoutStartSec = "4min";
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
    networking.firewall.extraInputRules = lib.mkIf (vpnRoutes != [ ]) ''
      iifname "wg0" ip daddr ${vpnIp} tcp dport { 80, 443 } accept
    '';
    # Caddy's state (its internal CA, certificates) and ACME's, across reboots.
    environment.persistence."/persist".directories = [
      "/var/lib/caddy"
    ]
    ++ lib.optional letsencrypt "/var/lib/acme";
  };
}
