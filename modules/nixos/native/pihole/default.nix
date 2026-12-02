# Pi-hole without Kubernetes (vars.nix kubernetes.enable = false,
# pihole.enable = true): natively on its node (pihole.node, default the
# first master), your LAN's DNS with ad blocking, every name the gateway
# serves pointing at the gateway's node (gateway.node; a vpn app's at the
# VPN server's address, on the same node). Your devices (the router's DHCP)
# and the VPN's clients (vars.vpn.dns) use it. Its admin password is the
# cluster's (core/dns adminSecret: the generated pihole-admin Secret), read
# from the same secrets/k8s/ file by sops-nix and handed to Pi-hole FTL as
# FTLCONF_webserver_api_password, which it hashes at start (nothing in the
# Nix store; its web server stays off, nixpkgs' default, but the API needs
# the password the moment it's turned on).
{
  lib,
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
  here = derived.core.pihole.node == hostname;
  # What the lab's DNS serves, the same on Kubernetes (core/dns/): here,
  # every name the gateway serves as a record.
  labDns = (import ../../../core/dns { inherit lib; }).for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
  };
  # nixpkgs' copy of each list (no download at boot: it updates with them).
  blocklistFiles.stevenblack = "${pkgs.stevenblack-blocklist}/hosts";
  admin = labDns.adminSecret;
in
{
  config = lib.mkIf here {
    # The admin password (no secrets/k8s/ yet, before nixlab init: none).
    sops.secrets.nixlab-pihole-password = lib.mkIf (secretsDir != null) {
      sopsFile = secretsDir + "/${admin.namespace}/${admin.name}.yaml";
      format = "yaml";
      key = "stringData/${admin.key}";
    };
    sops.templates."nixlab-pihole.env" = lib.mkIf (secretsDir != null) {
      content = ''
        FTLCONF_webserver_api_password=${config.sops.placeholder.nixlab-pihole-password}
      '';
      restartUnits = [ "pihole-ftl.service" ];
    };
    systemd.services.pihole-ftl.serviceConfig.EnvironmentFile = lib.mkIf (secretsDir != null) [
      config.sops.templates."nixlab-pihole.env".path
    ];

    services.pihole-ftl = {
      enable = true;
      openFirewallDNS = true;
      settings = {
        dns = {
          inherit (labDns) upstreams;
          listeningMode = "LOCAL";
          # https://<app>.<domain> -> the gateway's node, on the LAN (a vpn
          # app: at the VPN server's address, on the same node, through the
          # tunnel).
          hosts = map (r: "${r.address} ${r.name}") labDns.records;
        };
      };
    };

    # Ad blocking: the lab's lists (labDns.blocklists: Steven Black's), from
    # nixpkgs, loaded into Pi-hole's gravity database here. The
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
          ${lib.concatMapStringsSep "\n" (
            l:
            ''sqlite3 ${gravity} "INSERT OR IGNORE INTO adlist (address, enabled, comment, type) VALUES ('file://${blocklistFiles.${l.id}}', 1, 'nixlab: ${l.title} (from nixpkgs)', 0);"''
          ) labDns.blocklists}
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
