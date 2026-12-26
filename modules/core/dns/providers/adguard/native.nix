# AdGuard Home without Kubernetes (vars.nix kubernetes.enable = false,
# dns.enable = true, dns.provider = "adguard"): nixpkgs'
# services.adguardhome on the lab's DNS node (dns.node, default the
# first master), in Pi-hole's place: your LAN's DNS with ad blocking, a web
# UI (not routed by nixlab's gateway, as Pi-hole's isn't natively: reach it
# directly at the node's address, port 3000, over the LAN or VPN). Every
# name the gateway serves pointing at the gateway's node (gateway.node; a
# vpn app's at the VPN server's address, on the same node), your devices
# (the router's DHCP) and the VPN's clients (vars.vpn.dns) using it.
#
# Its config is contract.nix's `settings`, declarative
# (mutableSettings = false: edits in AdGuard's own UI don't survive a
# restart, let alone a deploy, which renders it again from vars.nix). Its
# admin password is the cluster's (core/dns adminSecret: the generated
# adguard-admin Secret), read by sops-nix the same way Pi-hole's is, and
# hashed into the rendered config (bcrypt, as AdGuard's `users.*.password`
# expects) by an ExecStartPre=+ step (runs as root, before AdGuard starts,
# outside nixpkgs' own sandboxing for the unit, below), after nixpkgs' own
# preStart (which only copies the rendered file into place): the plain
# password never reaches the config file, the Nix store, or git.
#
# nixpkgs' services.adguardhome runs under DynamicUser: preStart (like
# ExecStart) runs as that unprivileged, random user, which can't read a
# sops secret's file (sops-nix renders it root-only by default). So the
# password reaches that step as an environment variable instead, the same
# way Pi-hole's reaches FTL (EnvironmentFile=): systemd (root, before
# dropping to the dynamic user) reads the rendered file for it. The
# hashing step itself (htpasswd, sed) runs with the "+" prefix, never as
# part of nixpkgs' own preStart: its SystemCallFilter (~@privileged,
# ~@resources) is tuned for AdGuardHome's own (statically linked) binary
# alone, and htpasswd/sed hit it (a syscall from one of those two groups,
# killed instead of erroring). "+" runs with full privileges and no
# sandboxing (systemd.service(5)): AdGuardHome's own filter stays as
# nixpkgs ships it, never loosened.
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
      here = derived.core.dns.node == hostname && derived.dnsProvider == "adguard";
      # What the lab's DNS serves, the same on Kubernetes (core/dns/): here,
      # every name the gateway serves as a record.
      labDns = nixlab.core.dns.for {
        inherit derived;
        userVars = lab.settings;
        nixidy = lab.render;
      };
      inherit (nixlab.core.dns.providers) adguard;
      # nixpkgs' copy of each list (no download at boot: it updates with it),
      # as a plain path (AdGuard's filters take one for a local file, the same
      # as Blocky's adlists; its own safe_fs_patterns, below, allows it).
      blocklistFiles.stevenblack = "${pkgs.stevenblack-blocklist}/hosts";
      admin = labDns.adminSecret;
      # nixpkgs' services.adguardhome uses DynamicUser; with StateDirectory,
      # its real directory (what to persist, and to order the stop before: see
      # RequiresMountsFor below) is /var/lib/private/<name>, with /var/lib/
      # <name> a symlink to it (systemd.exec(5), DynamicUser). Its own
      # (non-namespaced) path, not the dynamic $STATE_DIRECTORY: the script
      # below runs "+" (outside the unit's own sandboxing, so outside its
      # private mount namespace too).
      stateDirectory = "/var/lib/private/AdGuardHome";
      # Hashes the admin password into the rendered config, after nixpkgs'
      # own preStart has copied it into place (lib.mkAfter on the
      # ExecStartPre list, below): htpasswd reads it over a pipe (-i), never
      # a command-line argument, which other processes on the node could see.
      hashAdminPassword = pkgs.writeShellScript "nixlab-adguard-hash-password" ''
        set -euo pipefail
        hash=$(printf '%s' "$NIXLAB_ADGUARD_PASSWORD" | ${lib.getExe' pkgs.apacheHttpd "htpasswd"} -n -i -B -C 10 admin | cut -d: -f2-)
        ${lib.getExe' pkgs.gnused "sed"} -i "s|${adguard.adminPasswordPlaceholder}|$hash|" "${stateDirectory}/AdGuardHome.yaml"
      '';
    in
    {
      config = lib.mkIf here {
        # The admin password (no secrets/k8s/ yet, before nixlab init: none).
        sops.secrets.nixlab-adguard-password = lib.mkIf (secretsDir != null) {
          sopsFile = secretsDir + "/${admin.namespace}/${admin.name}.yaml";
          format = "yaml";
          key = "stringData/${admin.key}";
        };
        # Rendered by sops-nix as root (unlike the secret above, DynamicUser's
        # preStart can read this: EnvironmentFile= is loaded by systemd itself
        # before it drops to the service's user).
        sops.templates."nixlab-adguard.env" = lib.mkIf (secretsDir != null) {
          content = ''
            NIXLAB_ADGUARD_PASSWORD=${config.sops.placeholder.nixlab-adguard-password}
          '';
          restartUnits = [ "adguardhome.service" ];
        };

        services.adguardhome = {
          enable = true;
          # Declarative: AdGuard's own UI can still change its settings, but
          # they don't survive a restart (let alone a deploy), which renders
          # this again (see the file's header).
          mutableSettings = false;
          settings = adguard.settings {
            dns = labDns;
            lists = map (l: blocklistFiles.${l.id}) labDns.blocklists;
            dnsPort = adguard.ports.dns;
            # Its web UI: on the node only (127.0.0.1), as Blocky's API.
            httpAddress = "127.0.0.1:${toString adguard.ports.http}";
            # Allows the store paths above as local filters (AdGuard checks a
            # local filter's path against this with Go's filepath.Match,
            # where * doesn't cross a "/": one wildcard per path component, as
            # many as a store path's own (<storeDir>/<hash-name>/<file>), not
            # one glob for the whole thing).
            safeFsPatterns = [ "${builtins.storeDir}/*/*" ];
          };
        };

        # The admin password: nixpkgs' own preStart only copies the rendered
        # config into place (adminPasswordPlaceholder and all); hashAdminPassword,
        # ordered after it (lib.mkAfter) and before AdGuard starts, hashes the
        # real password into it, running "+" (full privileges, no sandboxing:
        # never inside AdGuardHome's own SystemCallFilter, which stays
        # nixpkgs' own tight default).
        systemd.services.adguardhome = lib.mkMerge [
          {
            # Leaving AdGuard (dns.provider), its state's mount (impermanence's
            # bind mount) must stay until adguardhome has stopped (the same fix
            # as Pi-hole's RequiresMountsFor, ../pihole/native.nix):
            # without it, a provider switch's unmount can find the directory
            # busy (switch-to-configuration exits non-zero although every
            # service switched). This orders adguardhome's stop before the
            # unmount (stop order is the reverse of After=/Requires='s start
            # order), unconditionally (not only once secrets exist).
            unitConfig.RequiresMountsFor = [ stateDirectory ];
          }
          (lib.mkIf (secretsDir != null) {
            serviceConfig = {
              EnvironmentFile = [ config.sops.templates."nixlab-adguard.env".path ];
              ExecStartPre = lib.mkAfter [ "+${hashAdminPassword}" ];
            };
          })
        ];

        networking.firewall = {
          allowedTCPPorts = [ adguard.ports.dns ];
          allowedUDPPorts = [ adguard.ports.dns ];
        };

        nixlab.persist.directories.${stateDirectory} = { };
      };
    };
}
