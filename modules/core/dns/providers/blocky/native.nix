# Blocky without Kubernetes (vars.nix kubernetes.enable = false,
# dns.enable = true, dns.provider = "blocky"): nixpkgs' services.blocky
# on the lab's DNS node (dns.node, default the first master), in Pi-hole's
# place: your LAN's DNS with ad blocking, every name the gateway serves
# pointing at the gateway's node (gateway.node; a vpn app's at the VPN
# server's address, on the same node), your devices (the router's DHCP) and
# the VPN's clients (vars.vpn.dns) using it. Its config is core/dns/
# blocky.nix's, the same as in the cluster but for the ad list (nixpkgs'
# copy of Steven Black's: no download) and its ports. Stateless: nothing to
# keep (no /persist).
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
      here = derived.core.dns.node == hostname && derived.dnsProvider == "blocky";
      # What the lab's DNS serves, the same on Kubernetes (core/dns/): here,
      # every name the gateway serves as a record.
      labDns = nixlab.core.dns.for {
        inherit derived;
        userVars = lab.settings;
        nixidy = lab.render;
      };
      inherit (nixlab.core.dns.providers) blocky;
      # nixpkgs' copy of each list (no download at boot: it updates with them).
      blocklistFiles.stevenblack = "${pkgs.stevenblack-blocklist}/hosts";
    in
    {
      config = lib.mkIf here {
        services.blocky = {
          enable = true;
          settings = blocky.settings {
            dns = labDns;
            lists = map (l: blocklistFiles.${l.id}) labDns.blocklists;
            dnsPort = blocky.ports.dns;
            # Its API and /metrics: on the node only.
            httpPort = "127.0.0.1:${toString blocky.ports.http}";
          };
        };
        networking.firewall = {
          allowedTCPPorts = [ blocky.ports.dns ];
          allowedUDPPorts = [ blocky.ports.dns ];
        };
      };
    };
}
