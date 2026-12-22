# Networking settings nixlab derives: VPN, the gateway, exposure levels,
# edge proxy, DDNS, address pools. Split from the old
# modules/vars/derived.nix (see default.nix).
{
  lib,
  config,
  nixlab,
  ...
}:

let
  common = import ./common.nix { inherit lib config nixlab; };
  inherit (common)
    value
    function
    bool
    str
    nullStr
    strs
    raw
    types
    net
    names
    d
    withoutNulls
    defaultGroups
    orSingle
    failed
    vpnChecks
    nodesLib
    ;
in
{
  options._nixlab.derived = {
    cloudflare = bool "Cloudflare is on: Let's Encrypt, public DNS records, DDNS. Off: an internal CA.";
    lan.subnet = str "The LAN; VPN groups' default access is derived from it.";
    vpn = {
      subnet = str "The VPN's subnet, a /24: the server is .1, clients get .2 to .254.";
      groups = raw "The VPN groups: vpn.groups, merged over nixlab's (admin, family, friends, guests).";
      dns = nullStr "The DNS server VPN clients use: Pi-hole, or your router without it. Without Kubernetes, Pi-hole runs on the master, reached through the tunnel at the VPN server's address.";
      network = str "The subnet's own address.";
      serverIp = str "The VPN server's address (.1).";
      address = function types.str "The subnet's nth address.";
      groupNames = strs "The VPN groups' names: nixlab's and vpn.groups' own.";
      addressesOf = function (types.listOf types.str) "The VPN addresses of the enabled users in these groups.";
      errors = strs "The VPN's mistakes (users' addresses and groups).";
    };
    networkStack = str "The pod network and load balancer (network/): network.stack.";
    ingressImplementation = str "What serves the Gateway API (ingress/): ingress.implementation.";
    dnsProvider = str "The lab's DNS server (core/dns/): dns.provider, \"pihole\", \"blocky\", \"adguard\" or \"technitium\".";
    dnssec = bool "dns.dnssec: validate DNSSEC on upstream lookups, on by default. Pi-hole, AdGuard Home and Technitium DNS Server each map it to their own validation setting; Blocky has no DNSSEC validation support, so it has no effect with it (core/dns/'s own `dnssec` capability).";
    networkPolicies = bool "Apps are isolated from each other by NetworkPolicies (lib/apps/isolation.nix): networkPolicies.enable, with Kubernetes.";
    apiServer = nullStr "The first master's fixed address (Cilium reaches the API server there).";
    # The edge proxy: HAProxy at nginxIp, in front of the gateway. It shares
    # port 443 between HTTPS (routed to the gateway by the TLS server name)
    # and the Telegram proxy, and forwards raw TCP ports to your services.
    # The gateway then only listens inside the cluster and gets each
    # client's real address over the PROXY protocol.
    edge = {
      enable = bool "The edge proxy runs: edge.enable, or with the Telegram proxy.";
      domains = strs "Domains whose HTTPS goes to the gateway, with all their subdomains: domain and edge.domains.";
      tcp = value (types.attrsOf types.str) "Raw TCP: port -> service address and port.";
    };
    # Who can reach an app (docs/adding-charts.md, "Who can reach an app"):
    #   public  anyone: no allow-list, a public DNS record (DDNS) with Cloudflare
    #   lan     your LAN and the VPN: an allow-list by client address, no public record
    #   vpn     only VPN users (vpnGroups: only those groups'): no gateway route,
    #           served by the VPN's own Caddy at its address (platform/vpn/caddy.nix;
    #           natively the gateway's Caddy, only to the VPN), no public record
    #   none    no route at all
    # Every route says its level in an annotation; Pi-hole's ExternalDNS
    # publishes public and lan ones.
    exposure = {
      levels = strs "The levels.";
      routed = function types.bool "The levels the gateway routes.";
      annotation = str "The annotation every route says its level in.";
      vpnSources = function (types.listOf types.str) "What \"vpn\" lets in: every VPN user, or with vpnGroups only those groups' enabled users (by their VPN addresses).";
      default = function types.str "An app's level when it doesn't say: public for a host under one of edge.domains (other domains the gateway serves, e.g. a public website; not domain itself), lan otherwise.";
      of = function (types.functionTo types.raw) "An app's level: its own, else the default for its host.";
      errors = function (types.functionTo (types.listOf types.str)) "What's wrong with a level, as messages about `what` (an app's name).";
      vpnGroupErrors = function (types.functionTo (types.functionTo (types.listOf types.str))) "What's wrong with vpnGroups (null: every VPN user) at a level.";
      certName = function types.str "The Kubernetes Secret (and cert-manager Certificate) of a vpn host's certificate, in the VPN's namespace: \"vault.example.org\" -> \"vpn-vault-example-org\".";
    };
    # Cloudflare DDNS: nixlab's records (vpn., signal., telegram., VPN-only
    # names, public apps) plus yours, kept pointed at the public IP.
    ddns = {
      records = value (types.listOf types.raw) "Your records (cloudflare.ddns.records): { name; proxied; ip; zone; }, a name in another zone being that zone's apex unless zone says otherwise.";
      recordFor = function types.raw "A public app's record: its host at the public IP, not proxied (the gateway serves its own certificate), in the zone it's under (domain, or the edge.domains entry).";
      merge = function (types.listOf types.raw) "nixlab's records, then yours: one per name (yours win).";
      enable = bool "The DDNS job runs (Cloudflare and cloudflare.ddns.enable).";
      publicIp = nullStr "cloudflare.publicIp: a static IP, written instead of looked up.";
    };
    # The gateway (Gateway API): one Gateway that every app's route attaches
    # to. Each HTTPS host gets its own listener, named here, and a
    # certificate (from cert-manager) named after it.
    gateway = {
      name = str "The Gateway's name.";
      namespace = str "Its namespace.";
      listener = function types.str "A host's HTTPS listener: \"app.example.org\" -> \"https-app-example-org\".";
      passthroughListener = function types.str "A host's TLS passthrough listener.";
      podCidr = str "The pod network: the edge proxy's PROXY protocol is trusted from it.";
      lanName = str "With Cilium's gateway, lan apps' routes attach to a second Gateway at its own address (lanGatewayIp), which only the lan sources reach (core/gateway lanSources).";
      serviceLb = bool "k3s' own service load balancer (servicelb) gives services their addresses: flannel without MetalLB. It masquerades every connection to its pod's address, so the gateway can't see who's connecting through it.";
    };
    ipPools = {
      metallb = str "MetalLB's (or Cilium's) address pool: metallbPool.";
      nginxExternal = nullStr "The gateway's address.";
      pihole = nullStr "Pi-hole's.";
      wireguard = nullStr "The VPN's.";
      lanGateway = nullStr "Cilium's gateway: the lan apps' Gateway.";
    };
    piholeIp = nullStr "Pi-hole's address.";
    tls = {
      defaultIssuer = str "The issuer every Certificate uses: Let's Encrypt with Cloudflare, otherwise the internal homelab CA.";
      stagingIssuer = str "Let's Encrypt's staging issuer.";
    };
  };

  config._nixlab.derived = {
    cloudflare = config.cloudflare.enable;
    lan.subnet = config.lan.subnet;
    vpn = {
      inherit (config.vpn) subnet;
      groups = lib.recursiveUpdate defaultGroups (withoutNulls config.vpn.groups);
      dns =
        if !config.pihole.enable then
          config.upstreamDns
        else if d.kube then
          d.ipPools.pihole
        # Natively, Pi-hole on the VPN's node is reached through the
        # tunnel, at the server's address; on another node, at its own.
        else if d.core.vpn.node != null && d.core.pihole.node != d.core.vpn.node then
          d.core.pihole.address
        else
          d.vpn.serverIp;
      network = net.network d.vpn.subnet;
      serverIp = d.vpn.address 1;
      address = net.host d.vpn.subnet;
      groupNames =
        lib.attrNames defaultGroups
        ++ lib.attrNames (removeAttrs config.vpn.groups (lib.attrNames defaultGroups));
      addressesOf =
        groups:
        lib.concatMap (u: lib.optional (u.enabled && builtins.elem u.group groups) u.ip) (
          lib.attrValues config.wireguardUsers
        );
      errors = failed vpnChecks;
    };
    networkStack = config.network.stack;
    ingressImplementation = config.ingress.implementation;
    dnsProvider = config.dns.provider;
    inherit (config.dns) dnssec;
    networkPolicies = config.networkPolicies.enable && d.kube;
    apiServer =
      let
        first = nodesLib.firstMaster config;
      in
      if first == null then null else first.address;
    edge = {
      enable = config.edge.enable || d.features.telegramProxy;
      domains = [ config.domain ] ++ config.edge.domains;
      inherit (config.edge) tcp;
    };
    exposure = {
      levels = [
        "public"
        "lan"
        "vpn"
        "none"
      ];
      routed = level: level == "public" || level == "lan";
      annotation = "nixlab.dev/exposure";
      vpnSources = groups: if groups == null then [ d.vpn.subnet ] else d.vpn.addressesOf groups;
      default =
        host:
        if host != null && builtins.any (dom: net.inDomain dom host) config.edge.domains then
          "public"
        else
          "lan";
      of = host: level: if level == null then d.exposure.default host else level;
      errors =
        what: level:
        if !(builtins.elem level d.exposure.levels) then
          [
            "${what}: exposure must be \"public\", \"lan\", \"vpn\" or \"none\", not ${builtins.toJSON level}"
          ]
        else if level == "vpn" && !(d.layers.vpn || d.nativeVpn) then
          [
            "${what}: exposure = \"vpn\" serves it only through the VPN, which is off: turn the VPN on (vpn.enable = true), or use \"lan\""
          ]
        # Natively, the gateway's Caddy serves vpn apps at the VPN server's
        # address: one machine.
        else if level == "vpn" && d.nativeVpn && d.core.vpn.node != d.core.gateway.node then
          [
            "${what}: exposure = \"vpn\" without Kubernetes is served by the gateway's Caddy at the VPN server's address, so the VPN and the gateway must run on one node: set vpn.node and gateway.node to the same node (the VPN is on ${toString d.core.vpn.node}, the gateway on ${toString d.core.gateway.node}), or use \"lan\""
          ]
        else if level == "vpn" && d.kube && !d.layers.certManager then
          [
            "${what}: exposure = \"vpn\" needs cert-manager (certManager.enable = true) for its certificate at the VPN"
          ]
        else
          [ ];
      vpnGroupErrors =
        what: level: groups:
        if groups == null then
          [ ]
        else if level != "vpn" then
          [
            "${what}: vpnGroups only applies with exposure = \"vpn\" (it's ${builtins.toJSON level}): remove it, or set exposure = \"vpn\""
          ]
        else if groups == [ ] then
          [
            "${what}: vpnGroups = [ ] would let nobody in: leave it out for every VPN user, or name groups"
          ]
        else
          map (
            g:
            "${what}: vpnGroups: \"${toString g}\" isn't a VPN group: ${builtins.concatStringsSep ", " d.vpn.groupNames} (vpn.groups adds more)"
          ) (lib.filter (g: !builtins.elem g d.vpn.groupNames) groups);
      certName = host: "vpn-" + names.slug host;
    };
    ddns = {
      records = map (r: {
        inherit (r) name proxied ip;
        zone =
          if r.zone != null then
            r.zone
          else if net.inDomain config.domain r.name then
            config.domain
          else
            r.name;
      }) config.cloudflare.ddns.records;
      recordFor =
        host:
        let
          zones = lib.filter (dom: net.inDomain dom host) ([ config.domain ] ++ config.edge.domains);
        in
        {
          name = host;
          proxied = false;
          ip = null;
          zone = if zones == [ ] then host else builtins.head zones;
        };
      merge =
        own:
        let
          ours = map (r: r.name) d.ddns.records;
        in
        lib.filter (r: !builtins.elem r.name ours) own ++ d.ddns.records;
      enable = d.cloudflare && config.cloudflare.ddns.enable;
      inherit (config.cloudflare) publicIp;
    };
    gateway = {
      name = "nixlab";
      namespace = d.namespaces.gateway;
      listener = host: "https-" + names.slug host;
      passthroughListener = host: "tls-" + names.slug host;
      podCidr = "10.42.0.0/16";
      lanName = "nixlab-lan";
      serviceLb = d.networkStack == "flannel" && !d.layers.metallb;
    };
    ipPools = {
      metallb = config.metallbPool;
      nginxExternal = orSingle config.nginxIp;
      pihole = orSingle config.piholeIp;
      wireguard = orSingle config.wireguardIp;
      lanGateway = config.lanGatewayIp;
    };
    piholeIp = d.ipPools.pihole;
    tls = {
      defaultIssuer = if d.cloudflare then "letsencrypt-prod" else "homelab-ca";
      stagingIssuer = "letsencrypt-staging";
    };
  };
}
