# Blocky without Kubernetes (vars.nix kubernetes.enable = false,
# pihole.enable = true, dns.provider = "blocky"): nixpkgs' services.blocky
# on the lab's DNS node (pihole.node, default the first master), in Pi-hole's
# place: your LAN's DNS with ad blocking, every name the gateway serves
# pointing at the gateway's node (gateway.node; a vpn app's at the VPN
# server's address, on the same node), your devices (the router's DHCP) and
# the VPN's clients (vars.vpn.dns) using it. Its config is core/dns/
# blocky.nix's, the same as in the cluster but for the ad list (nixpkgs'
# copy of Steven Black's: no download) and its ports. Stateless: nothing to
# keep (no /persist).
{
  lib,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  nixlab,
  ...
}:

let
  here = derived.core.pihole.node == hostname && derived.dnsProvider == "blocky";
  # What the lab's DNS serves, the same on Kubernetes (core/dns/): here,
  # every name the gateway serves as a record.
  labDns = nixlab.core.dns.for {
    inherit derived userVars;
    nixidy = nixidyEnv.config;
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
}
