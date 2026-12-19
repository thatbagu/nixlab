# Technitium DNS Server without Kubernetes (vars.nix kubernetes.enable =
# false, pihole.enable = true, dns.provider = "technitium"): nixpkgs'
# services.technitium-dns-server on the lab's DNS node (pihole.node,
# default the first master), in Pi-hole's place: your LAN's DNS with ad
# blocking, a web UI (not routed by nixlab's gateway, as Pi-hole's and
# AdGuard's aren't natively either: reach it over SSH or the VPN tunnel to
# the node, its console on the node's loopback only). Every name the
# gateway serves pointing at the gateway's node (gateway.node; a vpn app's
# at the VPN server's address, on the same node), your devices (the
# router's DHCP) and the VPN's clients (vars.vpn.dns) using it.
#
# Technitium has no config file of its own to render (modules/core/dns/
# technitium.nix's header): nixpkgs' module starts it bare, and an
# ExecStartPost step (nixlab-technitium-apply, run after every start)
# converges it to core/dns/technitium.nix's `settings` through its own
# HTTP API, the same applyScript the Kubernetes deployment runs
# (modules/k8s/platform/dns/technitium.nix). Its admin password (core/dns
# adminSecret: the generated technitium-admin Secret) is read by sops-nix
# the same way Pi-hole's and AdGuard's are, but never hashed or templated:
# Technitium itself reads the plain file once, at its own first start
# (DNS_SERVER_ADMIN_PASSWORD_FILE), and nixlab-technitium-apply logs in
# with it, every start, to get its own session token (there's no admin
# password dance to do ourselves, unlike AdGuard's bcrypt hashing).
#
# nixpkgs' services.technitium-dns-server runs under DynamicUser with
# StateDirectory (no config options of its own besides the package and the
# firewall, hence nixlab.images below is unused here - natively it's
# nixpkgs' own package that's pinned, not an image). LoadCredential= gives
# the dynamic user read access to the admin password file without lowering
# nixpkgs' own hardening (systemd itself, running as root, copies it into
# the unit's private credentials store before exec'ing the unrelated
# unprivileged process) - no "+" step is needed anywhere in this module,
# unlike AdGuard's bcrypt hashing (which needs one): nixlab-technitium-apply
# runs as the service's own dynamic user, talking to its own loopback API
# over plain HTTP, nothing that needs elevated privileges.
{
  lib,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  nixlab,
  secretsDir ? null,
  ...
}:

let
  here = derived.core.pihole.node == hostname && derived.dnsProvider == "technitium";
  # What the lab's DNS serves, the same on Kubernetes (core/dns/): here,
  # every name the gateway serves as a record.
  labDns = nixlab.core.dns.for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
  };
  inherit (nixlab.core.dns.providers) technitium;
  # nixpkgs' copy of each list (no download at boot: it updates with it),
  # as a file:// URL (Technitium's block list zone manager reads a local
  # file straight off disk with this scheme, the same hosts-file format as
  # its http(s) downloads).
  blocklistFiles.stevenblack = "file://${pkgs.stevenblack-blocklist}/hosts";
  admin = labDns.adminSecret;
  settings = technitium.settings {
    dns = labDns;
    lists = map (l: blocklistFiles.${l.id}) labDns.blocklists;
    # On the node only (127.0.0.1), as Blocky's API and AdGuard's console.
    webAddress = "127.0.0.1";
    httpPort = technitium.ports.http;
    # Technitium's own default, declared explicitly so every apply run
    # keeps it (a UI change wouldn't survive the next one anyway).
    dnsEndpoint = "0.0.0.0:${toString technitium.ports.dns},[::]:${toString technitium.ports.dns}";
  };
  # nixpkgs' services.technitium-dns-server uses DynamicUser; with
  # StateDirectory, its real directory (what to persist, and to order the
  # stop before: see RequiresMountsFor below) is
  # /var/lib/private/<name>, with /var/lib/<name> a symlink to it
  # (systemd.exec(5), DynamicUser).
  stateDirectory = "/var/lib/private/technitium-dns-server";
  applyScript = pkgs.writeShellScript "nixlab-technitium-apply" (technitium.applyScript settings);
in
{
  config = lib.mkIf here {
    # The admin password (no secrets/k8s/ yet, before nixlab init: none).
    sops.secrets.nixlab-technitium-password = lib.mkIf (secretsDir != null) {
      sopsFile = secretsDir + "/${admin.namespace}/${admin.name}.yaml";
      format = "yaml";
      key = "stringData/${admin.key}";
    };

    services.technitium-dns-server.enable = true;

    systemd.services.technitium-dns-server = lib.mkMerge [
      {
        # Leaving Technitium (dns.provider), its state's mount
        # (impermanence's bind mount) must stay until it has stopped: the
        # same fix as Pi-hole's and AdGuard's own RequiresMountsFor
        # (modules/nixos/native/pihole, modules/nixos/native/adguard):
        # without it, a provider switch's unmount can find the directory
        # busy (switch-to-configuration exits non-zero although every
        # service switched). Unconditional (not only once secrets exist).
        unitConfig.RequiresMountsFor = [ stateDirectory ];
        # curl and jq, for nixlab-technitium-apply below (the exact same
        # script text core/dns/technitium.nix hands the Kubernetes
        # deployment, which runs in a container with both on its own
        # $PATH already).
        path = [
          pkgs.curl
          pkgs.jq
        ];
      }
      (lib.mkIf (secretsDir != null) {
        serviceConfig = {
          # Gives the service's own dynamic user a file with the plain
          # password, without lowering nixpkgs' hardening or needing a
          # "+" step anywhere (systemd itself, as root, copies the secret
          # into the unit's private credentials store before exec'ing the
          # unprivileged process): read by Technitium itself at its own
          # first start, and by nixlab-technitium-apply's login call below,
          # every start.
          LoadCredential = "admin-password:${config.sops.secrets.nixlab-technitium-password.path}";
          Environment = [
            "DNS_SERVER_ADMIN_PASSWORD_FILE=%d/admin-password"
            "NIXLAB_TECHNITIUM_PASSWORD_FILE=%d/admin-password"
          ];
          # Runs after Technitium's own ExecStart (ordering, not
          # sandboxing: it's appended, nixpkgs sets no ExecStartPost of its
          # own): the same unprivileged dynamic user, talking to the
          # server's own loopback API.
          ExecStartPost = lib.mkAfter [ "${applyScript}" ];
        };
      })
    ];

    networking.firewall = {
      allowedTCPPorts = [ technitium.ports.dns ];
      allowedUDPPorts = [ technitium.ports.dns ];
    };

    # DynamicUser's shared /var/lib/private root (every DynamicUser
    # service's own state lives under it) has to stay 0700, root only:
    # systemd itself refuses to start a service there outright (no fixup)
    # if it finds a different mode. impermanence's own activation script,
    # run on every switch, walks every ancestor of a persisted path -
    # /var/lib/private included, as stateDirectory's own parent, below -
    # and chmods each to its own default (0755), without knowing what
    # DynamicUser itself needs there; on a switch to a second (or later)
    # DynamicUser-based provider in the same boot, that leaves it at 0755
    # and Technitium's own first start fails ("switch-to-configuration
    # test" exits 4, the unit never starts: journalctl -u
    # technitium-dns-server, "File exists" at step STATE_DIRECTORY). A
    # tmpfiles "z" rule (adjusts an existing path, never creates one, so a
    # boot with no DynamicUser provider active yet is a no-op) runs on
    # every switch too (systemd-tmpfiles-resetup, ordered before
    # sysinit-reactivation.target, itself reached before the mount and the
    # service start below) and puts the mode back before Technitium ever
    # starts.
    systemd.tmpfiles.rules = [ "z /var/lib/private 0700 root root -" ];

    environment.persistence."/persist".directories = [ stateDirectory ];
  };
}
