# The VPN: an app's traffic through one (gluetun), and WireGuard without Kubernetes.
{
  baseVars,
  expect,
  is,
  k8sVars,
  labs,
  lib,
  master,
  mkTestLab,
}:

{
  # An app's outgoing traffic through a VPN (gluetun).
  vpn-egress =
    let
      pod =
        (lib.findFirst (
          o: o.kind == "Deployment"
        ) null labs.vpn-egress.nixidyEnv.config.applications.dl.objects).spec.template.spec;
      vpn = lib.head pod.initContainers;
      env = lib.listToAttrs (map (e: lib.nameValuePair e.name (e.value or e.valueFrom)) vpn.env);
    in
    expect "vpn-egress" [
      (is (
        vpn.name == "vpn" && vpn.restartPolicy == "Always"
      ) "gluetun runs as a native sidecar: it's up before the app, so nothing leaks at start")
      (is (
        vpn.securityContext.capabilities.add == [ "NET_ADMIN" ] && !(vpn.securityContext ? privileged)
      ) "it needs NET_ADMIN, not privileged")
      (is (
        env.VPN_SERVICE_PROVIDER == "mullvad"
        && env.SERVER_COUNTRIES == "Netherlands"
        && env.VPN_TYPE == "wireguard"
      ) "the provider and settings")
      (is (
        env.WIREGUARD_PRIVATE_KEY == {
          secretKeyRef = {
            name = "dl-vpn";
            key = "private-key";
          };
        }
      ) "the credentials come from a Secret")
      (is (
        env.FIREWALL_INPUT_PORTS == "8080"
        && env.FIREWALL_OUTBOUND_SUBNETS == "10.42.0.0/16,10.43.0.0/16"
        && env.DNS_KEEP_NAMESERVER == "on"
      ) "the gateway still reaches the app, and the app still uses cluster DNS and Services")
      (is (vpn ? startupProbe) "the app starts once the tunnel is up")
    ];

  # The VPN without Kubernetes: wg0 on the master, from the same users and keys.
  native-vpn =
    let
      lab = mkTestLab {
        overrides = {
          profile = "single";
          kubernetes.enable = false;
          vpn.enable = true;
        };
        replace.nodes.tmaster = {
          hostname = "tmaster";
          master = true;
          disk = "/dev/vda";
          tags = [
            "homelab"
            "master"
          ];
          address = "192.168.1.10";
        };
      };
      m = master lab;
      conf = m.sops.templates."nixlab-wg0.conf".content;
      # The script a wg-quick hook runs (the path cut out of conf, which
      # keeps its context, so it can be read).
      hook =
        name:
        let
          parts = builtins.match "(.*${name} = )([^\n]*)\n.*" conf;
        in
        builtins.readFile (
          builtins.substring (builtins.stringLength (lib.elemAt parts 0)) (builtins.stringLength (
            lib.elemAt parts 1
          )) conf
        );
      up = hook "PostUp";
      down = hook "PostDown";
      fw = m.networking.firewall.extraCommands;
    in
    expect "native-vpn" [
      (is (
        m.networking.wg-quick.interfaces.wg0.configFile == m.sops.templates."nixlab-wg0.conf".path
      ) "wg0 from a sops template (keys never in the store)")
      (is (
        m.sops.templates."nixlab-wg0.conf".restartUnits == [ "wg-quick-wg0.service" ]
      ) "a change of peers restarts wg0 (a removed user loses access at the deploy)")
      (is (
        lib.hasInfix "AllowedIPs = 10.0.100.2/32" conf && lib.hasInfix "AllowedIPs = 10.0.100.3/32" conf
      ) "a peer per enabled user, at its VPN address")
      (is (
        m.sops.secrets.nixlab-wg-peer-alice.key == "stringData/alice_wg_public_key"
        && lib.hasSuffix "wireguard-system/wireguard-secrets.yaml" (
          toString m.sops.secrets.nixlab-wg-server-key.sopsFile
        )
      ) "the same encrypted keys as the cluster's VPN")
      (is (
        lib.elem 51820 m.networking.firewall.allowedUDPPorts
        && m.boot.kernel.sysctl."net.ipv4.ip_forward" == 1
      ) "its port is open, and it forwards")
      (is (
        !(master labs.default).networking.wg-quick.interfaces ? wg0
      ) "not with Kubernetes (the cluster runs the VPN)")
      (is
        (
          lib.hasInfix "iptables -N NIXLAB-WG-PEERS 2>/dev/null || iptables -F NIXLAB-WG-PEERS" up
          && lib.hasInfix "iptables -I FORWARD 1 -i wg0 -j NIXLAB-WG-PEERS" up
          && lib.hasInfix "iptables -X NIXLAB-WG-PEERS" down
          && !lib.hasInfix "-A FORWARD" up
        )
        "the peers' rules are a chain of their own, emptied whenever wg0 comes up (a demoted or removed peer loses its rules)"
      )
      (is (
        lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.2/32 -j ACCEPT" up
        && !lib.hasInfix "-s 10.0.100.2/32 -d" up
      ) "admin (alice) reaches everything, whatever its allowedNetworks, as on Kubernetes")
      (is (
        lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.3/32 -d 192.168.1.0/24 -j ACCEPT" up
        && !lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.3/32 -j ACCEPT" up
        && lib.hasInfix "-s 10.0.100.3/32 -d 192.168.1.0/24 -j ACCEPT\niptables -A NIXLAB-WG-PEERS -j DROP\n" up
      ) "family (bob) is forwarded only to its networks, the rest dropped")
      (is
        (
          m.networking.firewall.interfaces.wg0.allowedTCPPorts == [ 53 ]
          && lib.hasInfix "-i wg0 -s 10.0.100.2/32 -p tcp -m multiport --dports 80,443 -j nixos-fw-accept" fw
          && lib.hasInfix "-i wg0 -s 10.0.100.3/32 -d 192.168.1.0/24 -p tcp -m multiport --dports 80,443 -j nixos-fw-accept" fw
        )
        "the master's gateway: admins, and others only at an address in their networks (not 80/443 for every peer)"
      )
      (is (
        (k8sVars {
          kubernetes.enable = false;
          pihole.enable = true;
        }).vpn.dns == "10.0.100.1"
        &&
          (k8sVars {
            kubernetes.enable = false;
            pihole.enable = false;
          }).vpn.dns == baseVars.upstreamDns
        && (k8sVars { }).vpn.dns == baseVars.piholeIp
      ) "VPN clients' DNS natively: the master's Pi-hole at the VPN address, else upstreamDns")
      (is (lib.hasInfix "-s 10.0.100.3/32 -d 10.0.100.1 -p udp --dport 53 -j ACCEPT" up) "restricted peers reach their DNS server (here the master's Pi-hole, at the VPN address)")
    ];

}
