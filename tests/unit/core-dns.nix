# The lab's DNS behind one interface (modules/core/dns): what Pi-hole must
# serve is computed once, and each runtime provides the interface. Parity:
# a lab rendered on Kubernetes and the same lab natively serve the same
# names, upstreams and lists.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  variants,
}:

let
  coreDns = import ../../modules/core/dns { inherit lib; };
  dnsOf =
    lab:
    coreDns.for {
      inherit (lab.vars._nixlab) derived;
      nixidy = lab.nixidyEnv.config;
      userVars = lab.vars;
    };
  # The pairs: one lab natively and on Kubernetes (kubernetes.enable flipped).
  # The catalog's apps (Jellyfin, Uptime Kuma at its own host, Vaultwarden
  # VPN-only) and the status page, on one machine...
  catalogApps = [
    "jellyfin"
    "uptime-kuma"
    "vaultwarden"
  ];
  catalogNative = labs.catalog;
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
  # ...and two machines' native apps behind the gateway, with the VPN and
  # the status page (native apps are routed by Kubernetes' gateway too).
  multiNative = mkTestLab (
    lib.recursiveUpdate variants.no-kubernetes-multi { overrides.pihole.enable = true; }
  );
  multiKube = mkTestLab (
    lib.recursiveUpdate variants.no-kubernetes-multi {
      overrides = {
        kubernetes.enable = true;
        pihole.enable = true;
      };
    }
  );

  pairs = {
    catalog = {
      native = catalogNative;
      kube = catalogKube;
    };
    multi = {
      native = multiNative;
      kube = multiKube;
    };
  };

  # What each runtime's Pi-hole is configured with, read from the render.
  piholeFtl = lab: (master lab).services.pihole-ftl.settings.dns;
  chartValues = lab: lab.nixidyEnv.config.applications.pihole.helm.releases.pihole.values;
  externalDns =
    lab: lab.nixidyEnv.config.applications.externaldns-pihole.helm.releases.externaldns-pihole.values;
  # Routed names (to the gateway) and their exposure, by host.
  byHost =
    routes:
    lib.listToAttrs (
      lib.concatMap (r: map (h: lib.nameValuePair h r.exposure) r.hosts) (
        lib.filter (r: !r.platform) routes
      )
    );
  records = lab: map (r: "${r.address} ${r.name}") (dnsOf lab).records;

  # Native Pi-hole's admin password: the lab's generated Secret, from its
  # secrets/k8s/ file by sops-nix, given to Pi-hole FTL as an environment
  # file (a placeholder in the store, the value only on the node).
  nativeAdmin =
    lab:
    let
      m = master lab;
      a = (dnsOf lab).adminSecret;
      secret = m.sops.secrets.nixlab-pihole-password;
      template = m.sops.templates."nixlab-pihole.env";
      svc = m.systemd.services.pihole-ftl;
      declared = lib.findFirst (
        s: s.namespace == a.namespace && s.secretName == a.name
      ) null lab.nixidyEnv.config.nixlab.secrets.declared;
    in
    [
      (is
        (
          lib.hasSuffix "/${a.namespace}/${a.name}.yaml" (toString secret.sopsFile)
          && secret.key == "stringData/${a.key}"
          && secret.format == "yaml"
        )
        "native Pi-hole: its admin password is read from the Secret's secrets/k8s/ file (core/dns adminSecret)"
      )
      (is
        (
          template.content == "FTLCONF_webserver_api_password=${m.sops.placeholder.nixlab-pihole-password}\n"
          && lib.hasPrefix "<SOPS:" m.sops.placeholder.nixlab-pihole-password
          && lib.elem template.path (lib.toList svc.serviceConfig.EnvironmentFile)
          && lib.elem "pihole-ftl.service" template.restartUnits
        )
        "native Pi-hole: Pi-hole FTL gets it as an environment file rendered on the node (the store has a placeholder)"
      )
      (is (
        !(lib.any (lib.hasPrefix "FTLCONF_") (lib.attrNames svc.environment))
        && !(m.services.pihole-ftl.settings.webserver.api or { } ? password)
      ) "native Pi-hole: no password in its unit's environment or pihole.toml (both in the store)")
      (is (
        declared != null && declared.keys == [ a.key ] && declared.legacy.${a.key} == a.value
      ) "native Pi-hole: its Secret is one the lab declares (nixlab secrets sync generates it)")
    ];

  parity =
    name:
    { native, kube }:
    let
      n = dnsOf native;
      k = dnsOf kube;
      # nixlab's own VPN-only pages (Longhorn's UI without single sign-on):
      # Kubernetes only, Pi-hole's own records there.
      platformVpn = lib.concatMap (r: r.hosts) (
        lib.filter (r: r.platform && r.exposure == "vpn") k.routes
      );
      own = lib.subtractLists platformVpn;
    in
    [
      (is (
        !n.recordsFromRoutes && k.recordsFromRoutes
      ) "${name}: natively the records are static, on Kubernetes they come from the routes (ExternalDNS)")
      (is (
        byHost n.routes == byHost k.routes && byHost n.routes != { }
      ) "${name}: the same names are routed, at the same exposure, natively and on Kubernetes")
      (is (
        n.vpnHosts == own k.vpnHosts && n.vpnOnly == own k.vpnOnly
      ) "${name}: the same VPN-only names on both sides (but nixlab's own pages, Kubernetes only)")
      (is (lib.all (
        h: lib.elem h k.vpnOnly && lib.elem h k.vpnHosts
      ) platformVpn) "${name}: on Kubernetes, Pi-hole resolves nixlab's own VPN-only pages to the VPN")
      (is (
        n.upstreams == k.upstreams && n.blocklists == k.blocklists
      ) "${name}: the same upstreams and ad lists on both sides")
      # What each Pi-hole is actually given.
      (is (
        (piholeFtl native).upstreams == n.upstreams && [ (chartValues kube).DNS1 ] == k.upstreams
      ) "${name}: native Pi-hole's upstreams and the chart's DNS1 are the shared upstreams")
      (is (
        (piholeFtl native).hosts == records native
      ) "${name}: native Pi-hole serves the shared records, in order")
      (is
        (
          lib.sort lib.lessThan (map (r: r.name) n.records) == lib.sort lib.lessThan (
            lib.attrNames (lib.filterAttrs (_: e: e != "vpn") (byHost k.routes)) ++ own k.vpnOnly
          )
        )
        "${name}: native records name what Kubernetes' Pi-hole gets: the routed names (ExternalDNS) and the VPN-only ones (its own records)"
      )
      (is (lib.all (
        r: lib.elem "address=/${r.name}/${r.address}" (chartValues kube).dnsmasq.customDnsEntries
      ) k.records) "${name}: the chart's Pi-hole serves the VPN-only records")
      (is (
        lib.all (h: lib.elem "--exclude-domains=${h}" (externalDns kube).extraArgs) k.vpnHosts
        && lib.elem "gateway-httproute" (externalDns kube).sources
      ) "${name}: ExternalDNS publishes the routes and keeps out of the VPN-only names")
      (is (lib.all
        (r: r.address == (if lib.elem r.name n.vpnOnly then n.vpnAddress else n.gatewayAddress))
        n.records
      ) "${name}: natively, routed names at the gateway's node, VPN-only ones at the VPN server")
    ];
in
{
  core-dns = expect "core-dns" (
    [
      (is (lib.all (impl: lib.all (f: impl ? ${f}) coreDns.interface) (
        lib.attrValues coreDns.implementations
      )) "every DNS implementation provides the whole interface (core/dns/default.nix)")
      (is (
        (dnsOf labs.default).name == coreDns.implementations.kubernetes.name
        && (dnsOf labs.catalog).name == coreDns.implementations.native.name
      ) "the runtime picks the implementation: Kubernetes, or natively")

      # The interface's values for a few labs.
      (is
        (
          let
            d = dnsOf labs.default;
          in
          # Only Longhorn's UI, VPN-only without single sign-on.
          d.records == [
            {
              name = "longhorn.yourdomain.example.com";
              address = "10.0.100.1";
            }
          ]
          && d.server == "192.168.1.250"
          && d.vpnDns == "192.168.1.250"
          && d.upstreams == [ "192.168.1.1" ]
          &&
            d.selfNames == [
              "pihole.home"
              "pihole.test"
              "pihole.yourdomain.example.com"
            ]
          &&
            d.adminSecret == {
              namespace = "pihole-system";
              name = "pihole-admin";
              key = "password";
              value = "pihole_password";
            }
          && map (b: b.id) d.blocklists == [ "stevenblack" ]
        )
        "default lab (Kubernetes): Pi-hole at piholeIp, VPN clients use it, its own records only the VPN-only names (Longhorn's UI)"
      )
      (is
        (
          (dnsOf labs.sso).records == [
            {
              name = "auth.yourdomain.example.com";
              address = "10.0.100.1";
            }
            {
              name = "nextcloud.yourdomain.example.com";
              address = "10.0.100.1";
            }
          ]
        )
        "single sign-on (Kubernetes): its name and the VPN-only app's at the VPN server, Pi-hole's own records"
      )
      (is
        (
          records labs.catalog == [
            "192.168.1.10 jellyfin.home.arpa"
            "192.168.1.10 kuma.home.arpa"
            "10.0.100.1 vaultwarden.home.arpa"
            "192.168.1.10 status.home.arpa"
          ]
          && (dnsOf labs.catalog).vpnDns == "10.0.100.1"
          && (dnsOf labs.catalog).server == "192.168.1.10"
        )
        "catalog lab (native): every route a record, the VPN-only one at the VPN server; VPN clients use Pi-hole through the tunnel"
      )
      (is (
        records multiNative == [
          "192.168.1.10 echo.yourdomain.example.com"
          "192.168.1.10 whoami.yourdomain.example.com"
          "192.168.1.10 status.yourdomain.example.com"
        ]
      ) "two machines (native): the worker's app too points at the gateway (the master)")
      (is (
        (dnsOf labs.default).vpnHosts == labs.default.nixidyEnv.config.nixlab.gateway.vpnHosts
        && (dnsOf catalogKube).vpnHosts == catalogKube.nixidyEnv.config.nixlab.gateway.vpnHosts
      ) "the gateway's vpnHosts are the lab's DNS' VPN-only app names")
      (is (
        lib.hasInfix "'nixlab: Steven Black (from nixpkgs)'" (master catalogNative)
        .systemd.services.nixlab-pihole-blocklist.script
        && !((chartValues catalogKube) ? adlists)
      ) "the ad list: natively loaded from nixpkgs, on Kubernetes Pi-hole's own default (the same list)")

      # Pi-hole's admin password: the same generated Secret on both sides.
      (is
        (
          (chartValues catalogKube).admin.existingSecret == (dnsOf catalogKube).adminSecret.name
          && (chartValues catalogKube).admin.passwordKey == (dnsOf catalogKube).adminSecret.key
          && (dnsOf catalogKube).adminSecret == (dnsOf catalogNative).adminSecret
        )
        "Pi-hole's admin password: the chart and native Pi-hole read the same Secret (core/dns adminSecret)"
      )
    ]
    ++ lib.concatMap nativeAdmin [
      catalogNative
      multiNative
    ]
    ++ lib.concatLists (lib.mapAttrsToList parity pairs)
  );
}
