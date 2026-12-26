# Technitium DNS Server without Kubernetes (vars.nix kubernetes.enable =
# false, dns.enable = true, dns.provider = "technitium"): nixpkgs'
# services.technitium-dns-server on the lab's DNS node (dns.node,
# default the first master), in Pi-hole's place: your LAN's DNS with ad
# blocking, a web UI (not routed by nixlab's gateway, as Pi-hole's and
# AdGuard's aren't natively either: reach it over SSH or the VPN tunnel to
# the node, its console on the node's loopback only). Every name the
# gateway serves pointing at the gateway's node (gateway.node; a vpn app's
# at the VPN server's address, on the same node), your devices (the
# router's DHCP) and the VPN's clients (vars.vpn.dns) using it.
#
# Technitium has no config file of its own to render (contract.nix's
# header): nixpkgs' module starts it bare, and a separate
# oneshot, technitium-apply.service (wanted by, bound to and ordered after
# technitium-dns-server.service: started and stopped with it, every start)
# converges it to contract.nix's `settings` through its own HTTP
# API, the same applyScript the Kubernetes deployment runs (kubernetes.nix).
# Its admin password (core/dns adminSecret:
# the generated technitium-admin Secret) is read by sops-nix the same way
# Pi-hole's and AdGuard's are, but never hashed or templated: Technitium
# itself reads the plain file once, at its own first start
# (DNS_SERVER_ADMIN_PASSWORD_FILE), and technitium-apply logs in with it,
# every run, to get its own session token (there's no admin password dance
# to do ourselves, unlike AdGuard's bcrypt hashing).
#
# A separate unit rather than technitium-dns-server.service's own
# ExecStartPost (an earlier cut of this module): ExecStartPost failing
# fails the whole unit it's attached to, and the apply script's own
# bounded waits (login, then the zones API, then the block list zone -
# contract.nix) can still lose the race against a slow first
# start on a loaded node (vm-dns-technitium-native hit exactly this: the
# API wasn't ready within the login wait, which failed ExecStartPost,
# which took technitium-dns-server.service itself down). Restart=on-failure
# with an exponential backoff (RestartSec/RestartSteps/RestartMaxDelaySec,
# serviceConfig below) retries the whole apply run several times on its
# own before giving up (StartLimitIntervalSec/Burst) - the DNS server
# itself, and any provider switch, no longer waits on or fails over a
# slow convergence; one that never succeeds still ends up failed and
# visible (systemctl --failed) once its own retries run out, same as any
# other unit, instead of either failing the switch or retrying silently
# forever. A flaky or slow convergence step not failing the switch has a
# working precedent already: Pi-hole's own nixlab-pihole-blocklist
# (../pihole/native.nix) is the same kind of oneshot, with its
# own bounded retry loop, and vm-dns-provider-switch's own comment
# excludes Pi-hole's blocking from its check by name precisely because
# that unit's own flakiness (vm-no-kubernetes checks it instead) was
# never the switch's own to fail over.
#
# nixpkgs' services.technitium-dns-server runs under DynamicUser with
# StateDirectory (no config options of its own besides the package and the
# firewall, hence nixlab.images below is unused here - natively it's
# nixpkgs' own package that's pinned, not an image). LoadCredential= gives
# each unit's own dynamic user read access to the admin password file
# without lowering nixpkgs' own hardening (systemd itself, running as root,
# copies it into each unit's own private credentials store before exec'ing
# the unrelated unprivileged process) - no "+" step is needed anywhere in
# this module, unlike AdGuard's bcrypt hashing (which needs one):
# technitium-apply runs as its own dynamic user, talking to the DNS
# server's loopback API over plain HTTP, nothing that needs elevated
# privileges.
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
      here = derived.core.dns.node == hostname && derived.dnsProvider == "technitium";
      # What the lab's DNS serves, the same on Kubernetes (core/dns/): here,
      # every name the gateway serves as a record.
      labDns = nixlab.core.dns.for {
        inherit derived;
        userVars = lab.settings;
        nixidy = lab.render;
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
            # (../pihole/native.nix, ../adguard/native.nix):
            # without it, a provider switch's unmount can find the directory
            # busy (switch-to-configuration exits non-zero although every
            # service switched). Unconditional (not only once secrets exist).
            unitConfig.RequiresMountsFor = [ stateDirectory ];
          }
          (lib.mkIf (secretsDir != null) {
            serviceConfig = {
              # Read by Technitium itself at its own first start only (unlike
              # technitium-apply's own copy of the same credential, below,
              # read every run): without lowering nixpkgs' hardening (systemd
              # itself, as root, copies the secret into the unit's own private
              # credentials store before exec'ing the unprivileged process).
              LoadCredential = "admin-password:${config.sops.secrets.nixlab-technitium-password.path}";
              Environment = [ "DNS_SERVER_ADMIN_PASSWORD_FILE=%d/admin-password" ];
            };
          })
        ];

        # The oneshot step that converges Technitium to contract.nix's
        # `settings` (this module's own header): run after every start of
        # technitium-dns-server.service (wantedBy + bindsTo + after: started
        # with it, stopped with it, every time, not only once), never as part
        # of that unit itself (its own header explains why), with its own
        # bounded, backed-off retries so a slow first run doesn't need to
        # succeed on the first try either: RestartSec/RestartSteps/
        # RestartMaxDelaySec back off from 2s towards 1 minute between tries,
        # and StartLimitIntervalSec/Burst gives up for good, left failed and
        # visible (systemctl --failed), once that's happened repeatedly for
        # 15 minutes straight - bounded either way, never retried forever.
        systemd.services.technitium-apply = lib.mkIf (secretsDir != null) {
          description = "Converge Technitium DNS Server to nixlab's settings";
          wantedBy = [ "technitium-dns-server.service" ];
          bindsTo = [ "technitium-dns-server.service" ];
          after = [ "technitium-dns-server.service" ];
          # curl and jq, for the script below (the exact same script text
          # contract.nix hands the Kubernetes deployment, which runs
          # in a container with both on its own $PATH already).
          path = [
            pkgs.curl
            pkgs.jq
          ];
          unitConfig = {
            StartLimitIntervalSec = 900;
            StartLimitBurst = 10;
          };
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            DynamicUser = true;
            Restart = "on-failure";
            RestartSec = "2s";
            RestartSteps = 5;
            RestartMaxDelaySec = "1min";
            # Its own copy of the admin password (never the Nix store or git):
            # read fresh every run, to log in and get its own session token,
            # the same unprivileged, sandboxed way AdGuard's own "+" step isn't
            # (that one needs full privileges for htpasswd; this one only ever
            # talks to the DNS server's own loopback API over plain HTTP).
            LoadCredential = "admin-password:${config.sops.secrets.nixlab-technitium-password.path}";
            Environment = [ "NIXLAB_TECHNITIUM_PASSWORD_FILE=%d/admin-password" ];
            ExecStart = "${applyScript}";
          };
        };

        networking.firewall = {
          allowedTCPPorts = [ technitium.ports.dns ];
          allowedUDPPorts = [ technitium.ports.dns ];
        };

        # DynamicUser's shared /var/lib/private root (every DynamicUser
        # service's own state lives under it, AdGuard's included) needs to
        # stay 0700 for systemd to use it at all - fixed generically for
        # every node, not here (modules/nixos/base/impermanence): this
        # module only persists its own leaf under it.
        nixlab.persist.directories.${stateDirectory} = { };
      };
    };
}
