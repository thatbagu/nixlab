# Pi-hole without Kubernetes (vars.nix kubernetes.enable = false,
# pihole.enable = true): natively on its node (pihole.node, default the
# first master), your LAN's DNS with ad blocking, every name the gateway
# serves pointing at the gateway's node (gateway.node; a vpn app's at the
# VPN server's address, on the same node). Your devices (the router's DHCP)
# and the VPN's clients (vars.vpn.dns) use it.
{
  lib,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  ...
}:

let
  here = derived.core.pihole.node == hostname;
  gatewayIp = derived.core.gateway.address;
  vpnIp = derived.vpn.serverIp;
  upstreams = lib.toList userVars.upstreamDns;
  # What the gateway serves (modules/nixos/native/gateway): every routed
  # native app, and the status page.
  statusExposure = userVars.statusPage.exposure;
  routes =
    map (a: { inherit (a) host exposure; }) (
      lib.filter (a: a.host != null && a.exposure != "none") (
        lib.attrValues nixidyEnv.config.nixlab.nativeApps
      )
    )
    ++ lib.optional (userVars.statusPage.enable && statusExposure != "none") {
      host = "status.${userVars.domain}";
      exposure = statusExposure;
    };
in
{
  config = lib.mkIf here {
    services.pihole-ftl = {
      enable = true;
      openFirewallDNS = true;
      settings = {
        dns = {
          inherit upstreams;
          listeningMode = "LOCAL";
          # https://<app>.<domain> -> the gateway's node, on the LAN (a vpn
          # app: at the VPN server's address, on the same node, through the
          # tunnel).
          hosts = map (r: "${if r.exposure == "vpn" then vpnIp else gatewayIp} ${r.host}") routes;
        };
      };
    };

    # Ad blocking: Steven Black's list (from nixpkgs: updates with it, no
    # download at boot), loaded into Pi-hole's gravity database here. The
    # NixOS module's own list loading (services.pihole-ftl.lists) fails
    # against Pi-hole 6's API, so it stays unused.
    systemd.services.nixlab-pihole-blocklist = {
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

    environment.persistence."/persist".directories = [ "/var/lib/pihole" ];
  };
}
