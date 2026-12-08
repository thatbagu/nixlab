# The VPN behind one interface (modules/core/vpn): who the peers are, what
# each may reach, their client configs and the VPN-only sites are computed
# once, and each runtime provides the interface. Parity: a lab rendered on
# Kubernetes and the same lab natively have the same peers, the same
# per-peer rules (as data, and as iptables lines in either runtime's style),
# the same client configs and the same VPN-only sites.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  variants,
}:

let
  coreVpn = import ../../modules/core/vpn { inherit lib; };
  coreDns = import ../../modules/core/dns { inherit lib; };
  inputsOf = lab: {
    inherit (lab.vars._nixlab) derived;
    nixidy = lab.nixidyEnv.config;
    userVars = lab.vars;
  };
  vpnOf = lab: coreVpn.for (inputsOf lab);
  dnsOf = lab: coreDns.for (inputsOf lab);
  styleOf = runtime: coreVpn.implementations.${runtime}.firewall;
  # nixlab's own VPN-only pages (Longhorn's UI without single sign-on):
  # Kubernetes only.
  platformVpnHosts =
    lab:
    lib.concatMap (r: r.hosts) (lib.filter (r: r.platform && r.exposure == "vpn") (dnsOf lab).routes);
  ownSites = lab: v: lib.filter (s: !(lib.elem s.host (platformVpnHosts lab))) v.sites;

  # What each runtime renders.
  configMap = lab: (object lab "wireguard" "ConfigMap" "wireguard-config").data;
  setupScript =
    lab:
    lib.head
      (lib.head (object lab "wireguard" "Deployment" "wireguard").spec.template.spec.initContainers).args;
  nativeConf = lab: (master lab).sops.templates."nixlab-wg0.conf".content;
  # The script wg0's PostUp runs natively (its path cut out of the config,
  # which keeps its context, so it can be read).
  nativeUp =
    lab:
    let
      conf = nativeConf lab;
      parts = builtins.match "(.*PostUp = )([^\n]*)\n.*" conf;
    in
    builtins.readFile (
      builtins.substring (builtins.stringLength (lib.elemAt parts 0)) (builtins.stringLength (
        lib.elemAt parts 1
      )) conf
    );

  # The pairs: one lab natively and on Kubernetes (kubernetes.enable
  # flipped), with the VPN on and users in every kind of group: admin
  # (alice), family (bob, its LAN), friends (carol, nothing), a group of
  # its own (dave, one address), a disabled one (erin); and a VPN-only
  # native app for the family group only. Without Pi-hole, so VPN clients'
  # DNS is the same on both sides (upstreamDns)...
  user = ip: group: {
    inherit ip group;
    publicKeySecret = "${group}_wg_public_key";
    allowedIPs = "10.0.100.0/24";
    description = "test";
    enabled = true;
  };
  vpnLab = lib.recursiveUpdate variants.no-kubernetes-multi {
    overrides = {
      pihole.enable = false;
      vpn.groups.media.allowedNetworks = [ "192.168.1.20/32" ];
      wireguardUsers = {
        carol = user "10.0.100.4" "friends";
        dave = user "10.0.100.5" "media" // {
          ssoUser = "david";
        };
        erin = user "10.0.100.6" "guests" // {
          enabled = false;
        };
      };
    };
    extraAppModules = variants.no-kubernetes-multi.extraAppModules ++ [
      (
        { nixlab, ... }:
        nixlab.app {
          name = "vault";
          port = 8090;
          image = "docker.io/traefik/whoami:v1.11.0";
          runtime = "native";
          node = "tmaster";
          exposure = "vpn";
          vpnGroups = [ "family" ];
        }
      )
    ];
  };
  usersNative = mkTestLab vpnLab;
  usersKube = mkTestLab (lib.recursiveUpdate vpnLab { overrides.kubernetes.enable = true; });
  # ...and the catalog's apps on one machine (Vaultwarden VPN-only), with
  # Pi-hole: VPN clients use it, at the address each runtime gives it.
  catalogApps = [
    "jellyfin"
    "uptime-kuma"
    "vaultwarden"
  ];
  catalogKube = mkTestLab (
    lib.recursiveUpdate variants.catalog {
      overrides = {
        kubernetes.enable = true;
        apps = lib.genAttrs catalogApps (_: {
          nixosImage = true;
          fresh = true;
        });
      };
    }
  );
  pairs = {
    users = {
      native = usersNative;
      kube = usersKube;
      sameDns = true;
    };
    catalog = {
      native = labs.catalog;
      kube = catalogKube;
      sameDns = false;
    };
  };

  # The rules and client configs with VPN clients' DNS server left out
  # (it's Pi-hole's address, which differs by runtime).
  withoutDns =
    fw:
    fw
    // {
      dns = null;
      restricted = map (
        p: p // { allowed = lib.filter (r: r.destination != fw.dns || r.port != 53) p.allowed; }
      ) fw.restricted;
    };
  sites = v: map (s: { inherit (s) host vpnGroups sources; }) v.sites;

  parity =
    name:
    {
      native,
      kube,
      sameDns,
    }:
    let
      n = vpnOf native;
      k = vpnOf kube;
    in
    [
      (is (
        n.name == coreVpn.implementations.native.name && k.name == coreVpn.implementations.kubernetes.name
      ) "${name}: natively and on Kubernetes, each its own implementation")
      (is (n.enable && k.enable) "${name}: the VPN runs on both sides")
      (is (n.users == k.users && n.peers == k.peers && n.peers != [ ])
        "${name}: the same users and peers (addresses, groups, keys' references, single sign-on identities)"
      )
      (is (withoutDns n.firewall == withoutDns k.firewall) "${name}: the same per-peer rules, as data")
      (is (
        n.dns == (dnsOf native).vpnDns && k.dns == (dnsOf kube).vpnDns
      ) "${name}: VPN clients' DNS server is the lab's DNS' (vpnDns), on each side")
      (is (
        lib.mapAttrs (_: c: removeAttrs c [ "dns" ]) n.clients
        == lib.mapAttrs (_: c: removeAttrs c [ "dns" ]) k.clients
      ) "${name}: the same client configs (address, AllowedIPs, endpoint)")
      (is
        (
          sites n == sites { sites = ownSites kube k; } && map (s: s.host) n.sites == (dnsOf native).vpnHosts
        )
        "${name}: the same VPN-only sites (but nixlab's own pages, Kubernetes only), who each lets in, the names the lab's DNS keeps VPN-only"
      )
      (is (
        lib.all (h: lib.elem h (map (s: s.host) k.sites)) (platformVpnHosts kube)
        && lib.sort lib.lessThan (map (s: s.host) k.sites) == (dnsOf kube).vpnHosts
      ) "${name}: on Kubernetes, nixlab's own VPN-only pages are VPN sites too, as its DNS says")
      # Each side renders the shared rules with the one function, in its
      # runtime's style.
      (is (
        n.rules == coreVpn.iptables (styleOf "native") n.firewall
        && k.rules == coreVpn.iptables (styleOf "kubernetes") k.firewall
      ) "${name}: each side's rules are the shared rules, rendered by core/vpn's iptables")
      (is (
        lib.hasInfix (lib.concatMapStrings (r: r + "\n") n.rules) (nativeUp native)
        &&
          lib.hasInfix (lib.concatMapStrings (r: "PostUp = ${r}\n") k.rules)
            (configMap kube)."wg0.conf.template"
      ) "${name}: wg0's PostUp (natively) and the pod's wg0.conf (Kubernetes) run those rules")
      (is (
        lib.all (p: lib.hasInfix "AllowedIPs = ${p.allowedIPs}\n" (nativeConf native)) n.peers
        && lib.all (
          p:
          lib.hasInfix "peer ${
            lib.escapeShellArgs [
              p.name
              p.key.key
              (lib.removeSuffix "/32" p.allowedIPs)
            ]
          }" (setupScript kube)
        ) k.peers
      ) "${name}: natively wg0's template, on Kubernetes the init container, add every peer")
      (is (lib.all (
        p: (master native).sops.secrets."nixlab-wg-peer-${p.name}".key == "stringData/${p.key.key}"
      ) n.peers) "${name}: natively each peer's key is the same key of wireguard-secrets")
      (is (lib.all (c: (configMap kube).${c} == coreVpn.clientConfig k.clients.${c}) (
        lib.attrNames k.clients
      )) "${name}: the pod's client configs are the shared ones")
    ]
    ++ lib.optionals sameDns [
      (is (
        n.firewall == k.firewall && n.clients == k.clients
      ) "${name}: with the same DNS server, rules and client configs are entirely the same")
      (is (lib.all (style: coreVpn.iptables style n.firewall == coreVpn.iptables style k.firewall) (
        map styleOf [
          "native"
          "kubernetes"
        ]
      )) "${name}: and so are their iptables lines, in either runtime's style")
    ];

  users = vpnOf usersNative;
  bob = lib.findFirst (u: u.name == "bob") null users.users;
in
{
  core-vpn = expect "core-vpn" (
    [
      (is (lib.all (impl: lib.all (f: impl ? ${f}) coreVpn.interface) (
        lib.attrValues coreVpn.implementations
      )) "every VPN implementation provides the whole interface (core/vpn/default.nix)")
      (is (
        (vpnOf labs.default).name == coreVpn.implementations.kubernetes.name
        && users.name == coreVpn.implementations.native.name
      ) "the runtime picks the implementation: Kubernetes, or natively")

      # The shared values.
      (is (
        map (u: u.name) users.users == [
          "alice"
          "bob"
          "carol"
          "dave"
        ]
      ) "the enabled users, by name (erin is disabled)")
      (is
        (
          bob == {
            name = "bob";
            address = "10.0.100.3";
            group = "family";
            admin = false;
            networks = [ "192.168.1.0/24" ];
            key = {
              secret = "wireguard-secrets";
              key = "bob_wg_public_key";
            };
            allowedIPs = "10.0.100.0/24";
            ssoUser = "bob";
          }
        )
        "a user: address, group and its networks, its key's reference, its single sign-on identity (its name)"
      )
      (is (
        (lib.findFirst (u: u.name == "dave") null users.users).ssoUser == "david"
      ) "single sign-on identity: ssoUser, when set")
      (is
        (
          users.firewall.admins == [
            {
              name = "alice";
              address = "10.0.100.2";
            }
          ]
          &&
            map (p: p.name) users.firewall.restricted == [
              "bob"
              "carol"
              "dave"
            ]
          &&
            (lib.findFirst (p: p.name == "carol") null users.firewall.restricted).allowed == [
              {
                destination = "192.168.1.1";
                protocol = "udp";
                port = 53;
              }
              {
                destination = "192.168.1.1";
                protocol = "tcp";
                port = 53;
              }
            ]
        )
        "the rules: admins unrestricted; every other peer DNS (both protocols), then its group's networks (friends: none)"
      )
      (is
        (
          users.rules == [
            "iptables -A NIXLAB-WG-PEERS -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.2/32 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.3/32 -d 192.168.1.1 -p udp --dport 53 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.3/32 -d 192.168.1.1 -p tcp --dport 53 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.3/32 -d 192.168.1.0/24 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.4/32 -d 192.168.1.1 -p udp --dport 53 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.4/32 -d 192.168.1.1 -p tcp --dport 53 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.5/32 -d 192.168.1.1 -p udp --dport 53 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.5/32 -d 192.168.1.1 -p tcp --dport 53 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -s 10.0.100.5/32 -d 192.168.1.20/32 -j ACCEPT"
            "iptables -A NIXLAB-WG-PEERS -j DROP"
          ]
        )
        "natively the chain decides: replies, admins, each peer's DNS and networks accepted; the rest dropped"
      )
      (is
        (
          (vpnOf usersKube).rules == [
            "iptables -A WG-PEERS -s 10.0.100.3 -d 192.168.1.1 -p udp --dport 53 -j RETURN"
            "iptables -A WG-PEERS -s 10.0.100.3 -d 192.168.1.1 -p tcp --dport 53 -j RETURN"
            "iptables -A WG-PEERS -s 10.0.100.3 -d 192.168.1.0/24 -j RETURN"
            "iptables -A WG-PEERS -s 10.0.100.3 -j DROP"
            "iptables -A WG-PEERS -s 10.0.100.4 -d 192.168.1.1 -p udp --dport 53 -j RETURN"
            "iptables -A WG-PEERS -s 10.0.100.4 -d 192.168.1.1 -p tcp --dport 53 -j RETURN"
            "iptables -A WG-PEERS -s 10.0.100.4 -j DROP"
            "iptables -A WG-PEERS -s 10.0.100.5 -d 192.168.1.1 -p udp --dport 53 -j RETURN"
            "iptables -A WG-PEERS -s 10.0.100.5 -d 192.168.1.1 -p tcp --dport 53 -j RETURN"
            "iptables -A WG-PEERS -s 10.0.100.5 -d 192.168.1.20/32 -j RETURN"
            "iptables -A WG-PEERS -s 10.0.100.5 -j DROP"
          ]
        )
        "on Kubernetes the chain filters in front of FORWARD's accept: a restricted peer's allowed traffic returns, the rest of its traffic is dropped; admins pass"
      )
      (is
        (
          users.clients.bob == {
            privateKey = "__PASTE_BOB_PRIVATE_KEY_HERE__";
            address = "10.0.100.3/32";
            dns = "192.168.1.1";
            serverKey = "__SERVER_PUBLIC_KEY__";
            endpoint = "__WG_SERVER_ENDPOINT__:51820";
            allowedIPs = "10.0.100.0/24";
          }
        )
        "a client config: its address, the VPN's DNS server, its AllowedIPs; keys and endpoint as the server's placeholders"
      )
      (is
        (
          sites users == [
            {
              host = "vault.yourdomain.example.com";
              vpnGroups = [ "family" ];
              sources = [ "10.0.100.3" ];
            }
          ]
          && (lib.head users.sites).upstream == "127.0.0.1:8090"
          &&
            (lib.head (ownSites usersKube (vpnOf usersKube))).upstream
            == "http://vault.vault.svc.cluster.local:80"
        )
        "a VPN-only site: its host, who it lets in (the family group's bob), where each runtime proxies to"
      )
      (is (
        !users.sso.enable && !(vpnOf usersKube).sso.enable && (vpnOf labs.sso).sso.enable
      ) "single sign-on: only on Kubernetes, with sso.enable")

      # Who consumes them.
      (is (lib.all (
        u:
        lib.hasInfix "remote_ip ${u.address}" (configMap labs.sso).Caddyfile
        && lib.hasInfix ''header_up X-Remote-User "${u.ssoUser}"'' (configMap labs.sso).Caddyfile
      ) (vpnOf labs.sso).users) "the VPN pod's Caddy vouches for each user's identity at their address")
      (is (
        lib.all (
          s:
          lib.hasInfix "@vpn_users remote_ip ${lib.concatStringsSep " " s.sources}" (configMap labs.exposure)
          .Caddyfile
        ) (vpnOf labs.exposure).sites
        && map (s: s.host) (vpnOf labs.exposure).sites != [ ]
      ) "the VPN pod's Caddy serves every VPN-only site to those it lets in")
      (is (lib.hasInfix "@outside not remote_ip 10.0.100.3\n"
        (master usersNative).services.caddy.virtualHosts."vault.yourdomain.example.com".extraConfig
      ) "natively, the gateway's Caddy lets in whom the site does")
      (is ((vpnOf labs.local-storage).sites == [ ] && !((configMap labs.local-storage) ? Caddyfile))
        "no VPN-only site and no single sign-on: no Caddy (the lab without Longhorn, whose UI is VPN-only)"
      )
      (is
        (
          map (s: s.host) (vpnOf labs.default).sites == [ "longhorn.yourdomain.example.com" ]
          && (lib.head (vpnOf labs.default).sites).sources == [ "10.0.100.2" ]
          && (configMap labs.default) ? Caddyfile
        )
        "Longhorn's UI without single sign-on: a VPN-only site for the admin group (alice), so the VPN's Caddy runs"
      )
    ]
    ++ lib.concatLists (lib.mapAttrsToList parity pairs)
  );
}
