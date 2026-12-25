# The VPN (vpn.*, wireguardUsers), one interface for both runtimes: the core
# services' pattern (docs/architecture.md, "Core services behind one
# interface"). Who the VPN's peers are, what each may reach, what their
# client configs say and which sites only VPN users get is decided here,
# once, from the evaluated settings and the render; each runtime only says
# how its WireGuard and its firewall run:
#   kubernetes.nix  the wireguard namespace's pod (modules/k8s/platform/vpn/):
#                   wg0.conf from a template its init container fills in,
#                   Caddy for the VPN-only sites and single sign-on (Dex)
#   native.nix      wg0 on vpn.node (./wireguard, the native NixOS module,
#                   moved in from modules/nixos/native/vpn); the VPN-only
#                   sites served by the gateway's Caddy on the same node
#                   (modules/core/gateway/caddy)
# Both put the same per-peer rules (`rules`) in the same chain
# (NIXLAB-WG-PEERS), which FORWARD jumps to first for everything in from
# wg0: the pod's own FORWARD (its network namespace), natively the node's
# (iptables-nft, beside the NixOS firewall's nftables table).
#
# Every implementation provides (a test checks each does):
#   name      what it's called in messages
#   enable    derived -> whether this runtime runs the VPN
#   sites     { derived, nixidy, userVars } -> the VPN-only sites (apps with
#             exposure = "vpn"): [{ host; upstream; vpnGroups; }] (upstream:
#             where this runtime's Caddy proxies to)
#   sso       derived -> whether single sign-on rides on the VPN (Kubernetes
#             only)
#
# `for` puts the shared values together (the interface's other side: what
# both runtimes' VPN is given):
#   users     the enabled users, by name: [{ name; address; group; admin;
#             networks; key; allowedIPs; ssoUser; }] (networks: their
#             group's allowedNetworks; key: their public key's reference,
#             { secret; key; } in wireguard-secrets; ssoUser: the identity
#             single sign-on vouches for)
#   peers     the server's peers: [{ name; group; key; allowedIPs; }]
#   firewall  the per-peer rules as data: { dns; admins; restricted; }:
#             admins reach everything; every other peer only DNS (dns, both
#             protocols) and its group's networks
#             ([{ name; address; networks; allowed; }], allowed: the rules,
#             [{ destination; protocol; port; }])
#   rules     the firewall as iptables commands (`iptables`), the same on
#             both runtimes
#   chain     their chain's name
#   clients   each user's client config, by name: { privateKey; address;
#             dns; serverKey; endpoint; allowedIPs; } (the keys and the
#             endpoint as the placeholders the server fills in), as text
#             with `clientConfig`
#   sites     the VPN-only sites, each with `sources`: the addresses its
#             vpnGroups let in (every VPN user without vpnGroups)
#   sso       { enable; host; }
#   serverIp, subnet, port, dns
#             the server's address (.1 of vpn.subnet), the subnet,
#             WireGuard's port, the DNS server clients use (vpn.dns)
{ lib }:

rec {
  implementations = {
    kubernetes = import ./kubernetes.nix { inherit lib; };
    native = import ./native.nix { inherit lib; };
  };
  # The native WireGuard module (vars.nix kubernetes.enable = false): one
  # line for modules/nixos/base/node.nix, no provider listing of its own
  # to keep in sync (the VPN has only the one native implementation;
  # unlike core/dns's providers, it isn't selectable).
  nixosModules = [ ./wireguard ];
  interface = [
    "name"
    "enable"
    "sites"
    "sso"
  ];

  # Prose for docs generated from this interface later
  # (tests/unit/docs-fields.nix checks it has both).
  docs = {
    summary = "The VPN's peers, sites and firewall, decided once; WireGuard on Kubernetes or natively.";
    switch = {
      kind = "downtime";
      how = "turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, the VPN moves into its own pod at the next deploy.";
      test = null;
    };
  };

  selected = derived: implementations.${if derived.kube then "kubernetes" else "native"};

  port = 51820;
  # The Secret with the server's and the users' keys (natively, the same
  # SOPS file).
  keySecret = "wireguard-secrets";

  # A new user's AllowedIPs (nixlab add-wg-user): home services only, the VPN
  # and its DNS server.
  defaultAllowedIPs = derived: "${derived.vpn.subnet}, ${derived.vpn.dns}/32";

  # A client config's text, from `clients`' values (or the real ones:
  # nixlab add-wg-user).
  clientConfig = c: ''
    [Interface]
    PrivateKey = ${c.privateKey}
    Address = ${c.address}
    DNS = ${c.dns}

    [Peer]
    PublicKey = ${c.serverKey}
    Endpoint = ${c.endpoint}
    AllowedIPs = ${c.allowedIPs}
    PersistentKeepalive = 25
  '';

  # The per-peer chain, the same on both runtimes.
  chain = "NIXLAB-WG-PEERS";

  # The per-peer rules as iptables commands (`-A` to the chain). The chain
  # decides everything in from wg0, whatever FORWARD says after it: replies
  # first (an allowed connection's answers, even from a peer that may not
  # start one itself, such as a restricted peer an admin reaches), then
  # admins (anything), then each restricted peer's DNS and networks;
  # everything else dropped, so a source that's none of these never passes.
  # (Replies to a peer go out to wg0, and never through the chain.)
  iptables =
    fw:
    let
      from = address: "iptables -A ${chain} -s ${address}/32";
      rule =
        address: r:
        "${from address} -d ${r.destination}"
        + lib.optionalString (r.protocol != null) " -p ${r.protocol} --dport ${toString r.port}"
        + " -j ACCEPT";
    in
    [ "iptables -A ${chain} -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT" ]
    ++ map (a: "${from a.address} -j ACCEPT") fw.admins
    ++ lib.concatMap (p: map (rule p.address) p.allowed) fw.restricted
    ++ [ "iptables -A ${chain} -j DROP" ];

  # The shared values, for the settings (derived: the evaluated settings'
  # _nixlab.derived; userVars: the typed settings) and the render (nixidy:
  # its evaluated config).
  for =
    {
      derived,
      nixidy,
      userVars ? null,
      # net (nixlab.net, at its real call sites): only a VPN-only route's
      # Service target (core/gateway/kubernetes.nix's `target`) reads it,
      # through `sites` below.
      net ? null,
    }:
    let
      impl = selected derived;
      inherit (derived) vpn;
      users = lib.mapAttrsToList (name: u: {
        inherit name;
        address = u.ip;
        inherit (u) group allowedIPs;
        admin = u.group == "admin";
        # (An unknown group is a vars.nix error: vars/derived.nix vpn.errors.)
        networks = vpn.groups.${u.group}.allowedNetworks;
        key = {
          secret = keySecret;
          key = u.publicKeySecret;
        };
        ssoUser = derived.sso.identityOf name u;
      }) (lib.filterAttrs (_: u: u.enabled) derived.wireguardUsers);
      dnsRule = protocol: {
        destination = vpn.dns;
        inherit protocol;
        port = 53;
      };
      firewall = {
        inherit (vpn) dns;
        admins = map (u: { inherit (u) name address; }) (lib.filter (u: u.admin) users);
        restricted = map (u: {
          inherit (u) name address networks;
          allowed = [
            (dnsRule "udp")
            (dnsRule "tcp")
          ]
          ++ map (net: {
            destination = net;
            protocol = null;
            port = null;
          }) u.networks;
        }) (lib.filter (u: !u.admin) users);
      };
    in
    {
      inherit (impl) name;
      inherit (vpn) serverIp subnet dns;
      inherit
        port
        users
        firewall
        keySecret
        chain
        ;
      enable = impl.enable derived;
      peers = map (u: {
        inherit (u) name group key;
        allowedIPs = "${u.address}/32";
      }) users;
      rules = iptables firewall;
      clients = lib.listToAttrs (
        map (
          u:
          lib.nameValuePair u.name {
            privateKey = "__PASTE_${lib.toUpper u.name}_PRIVATE_KEY_HERE__";
            address = "${u.address}/32";
            inherit (vpn) dns;
            serverKey = "__SERVER_PUBLIC_KEY__";
            endpoint = "__WG_SERVER_ENDPOINT__:${toString port}";
            inherit (u) allowedIPs;
          }
        ) users
      );
      sites = map (s: s // { sources = derived.exposure.vpnSources s.vpnGroups; }) (
        impl.sites {
          inherit
            derived
            nixidy
            userVars
            net
            ;
        }
      );
      sso = {
        enable = impl.sso derived;
        inherit (derived.sso) host;
      };
    };
}
