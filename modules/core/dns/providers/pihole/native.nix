# Pi-hole without Kubernetes (vars.nix kubernetes.enable = false,
# dns.enable = true): natively on its node (dns.node, default the
# first master), your LAN's DNS with ad blocking, every name the gateway
# serves pointing at the gateway's node (gateway.node; a vpn app's at the
# VPN server's address, on the same node). Your devices (the router's DHCP)
# and the VPN's clients (vars.vpn.dns) use it. Its admin password is the
# cluster's (core/dns adminSecret: the generated pihole-admin Secret), read
# from the same secrets/k8s/ file by sops-nix and handed to Pi-hole FTL as
# FTLCONF_webserver_api_password, which it hashes at start (nothing in the
# Nix store; its web server stays off, nixpkgs' default, but the API needs
# the password the moment it's turned on).
#
# A module of nixlab's top-level evaluation (modules/top-level.nix): its
# NixOS module, merged into nixlab.modules.nixos.dns with the other
# providers'.
{
  nixlab.modules.nixos.dns =
    {
      lib,
      config,
      pkgs,
      ...
    }:

    let
      # The lab, read from the top-level evaluation (this evaluation's own
      # nixlab.top option: modules/top-level.nix), not from module arguments
      # threaded in through specialArgs.
      inherit (config.nixlab.top) lab;
      hostname = config.networking.hostName;
      inherit (lab.settings._nixlab) derived;
      nixlab = lab.library;
      inherit (lab) secretsDir;
      # (The lab's DNS as Pi-hole: dns.provider, core/dns/.)
      here = derived.core.dns.node == hostname && derived.dnsProvider == "pihole";
      # What the lab's DNS serves, the same on Kubernetes (core/dns/): here,
      # every name the gateway serves as a record.
      labDns = nixlab.core.dns.for {
        inherit derived;
        userVars = lab.settings;
        nixidy = lab.render;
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
              # dns.dnssec (core/dns/default.nix `for`): FTL's own dns.dnssec
              # (pihole.toml; FTLCONF_dns_dnssec, docs.pi-hole.net/ftldns/
              # configfile), the same field settings.dns is already a direct
              # map of.
              inherit (labDns) dnssec;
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
              dig = "dig +time=1 +tries=1 -p ${
                toString (config.services.pihole-ftl.settings.dns.port or 53)
              } @127.0.0.1";
            in
            ''
              set -eo pipefail
              # FTL is Type=simple (it has no readiness signal: no sd_notify), so
              # After= only means started. Ready is answering DNS: by then its
              # startup is done, and its database thread, which reloads the lists
              # by itself within a second of gravity changing (gravity_updated()),
              # is running. A list loaded earlier would be missed.
              ready=
              for ((i = 0; i < 60; i++)); do
                ${dig} pi.hole >/dev/null && { ready=1; break; }
                sleep 1
              done
              [ -n "$ready" ] || { echo "Pi-hole FTL isn't answering DNS; see: journalctl -u pihole-ftl" >&2; exit 1; }

              [ -f ${gravity} ] || ${pihole} -g
              ${lib.concatMapStringsSep "\n" (
                l:
                ''sqlite3 ${gravity} "INSERT OR IGNORE INTO adlist (address, enabled, comment, type) VALUES ('file://${blocklistFiles.${l.id}}', 1, 'nixlab: ${l.title} (from nixpkgs)', 0);"''
              ) labDns.blocklists}
              ${pihole} -g
              # The reload is asynchronous: give it a moment to block a listed
              # domain (no signals resent: a ready FTL doesn't miss the change).
              domain=$(sqlite3 ${gravity} "SELECT domain FROM gravity LIMIT 1;")
              for ((i = 0; i < 30; i++)); do
                [ "$(${dig} +short "$domain" A)" = 0.0.0.0 ] && exit 0
                sleep 1
              done
              echo "Pi-hole isn't blocking the loaded lists ($domain still resolves); see: journalctl -u pihole-ftl" >&2
              exit 1
            '';
        };

        nixlab.persist.directories.${config.services.pihole-ftl.stateDirectory} = { };
        # Leaving Pi-hole (dns.provider), the mount is removed along with FTL:
        # without an order, both stop at once and the unmount finds the
        # directory busy (switch-to-configuration fails). RequiresMountsFor
        # orders FTL's stop before the unmount (stop order is the reverse of
        # After=/Requires='s start order).
        systemd.services.pihole-ftl.unitConfig.RequiresMountsFor = [
          config.services.pihole-ftl.stateDirectory
        ];
      };
    };
}
