# The lab's DNS behind one interface (modules/core/dns): what the DNS
# server must serve is computed once, and each provider on each runtime
# provides the interface. Parity: a lab rendered on Kubernetes and the same
# lab natively serve the same names, upstreams and lists; Blocky
# (dns.provider = "blocky") the same names as Pi-hole, all from the render,
# at the same address.
{
  catalogKube,
  coreInputs,
  expect,
  is,
  labs,
  lib,
  master,
  object,
  twins,
  variants,
}:

let
  coreDns = import ../../modules/core/dns { inherit lib; };
  dnsOf = lab: coreDns.for (coreInputs lab);
  # The pairs: one lab natively and on Kubernetes (kubernetes.enable flipped).
  # The catalog's apps (Jellyfin, Uptime Kuma at its own host, Vaultwarden
  # VPN-only) and the status page, on one machine; and two machines' native
  # apps behind the gateway, with the VPN and the status page (native apps
  # are routed by Kubernetes' gateway too).
  catalogNative = labs.catalog;
  multi = twins (lib.recursiveUpdate variants.no-kubernetes-multi { overrides.dns.enable = true; });
  multiNative = multi.native;
  # The same two machines with Blocky, natively and on Kubernetes.
  blocky = twins (
    lib.recursiveUpdate variants.no-kubernetes-multi {
      overrides = {
        dns.enable = true;
        dns.provider = "blocky";
      };
    }
  );
  # The same two machines with AdGuard Home, natively and on Kubernetes.
  adguard = twins (
    lib.recursiveUpdate variants.no-kubernetes-multi {
      overrides = {
        dns.enable = true;
        dns.provider = "adguard";
      };
    }
  );
  # The same two machines with Technitium DNS Server, natively and on
  # Kubernetes.
  technitium = twins (
    lib.recursiveUpdate variants.no-kubernetes-multi {
      overrides = {
        dns.enable = true;
        dns.provider = "technitium";
      };
    }
  );
  impls = coreDns.implementations;

  # modules/core/dns/default.nix derives `providers` and `topLevelModules`
  # from providers/<p>/ folders (builtins.readDir): DNS is on nixlab's
  # top-level evaluation (modules/top-level.nix; docs/architecture-
  # direction.md, step F), so every provider's native.nix and
  # kubernetes.nix is one of its modules, and nothing imports them by
  # name. `filesOf` is the same readDir + pathExists pattern, parameterised
  # over the directory and the filename, so it can be checked against
  # providers/ itself (every real folder, proving topLevelModules really is
  # everything there) and against a fixture (a folder with only
  # contract.nix) without ever risking a fake provider reaching the real
  # one (and so dns.provider's enum, modules/core/dns/options.nix).
  providersDir = ../../modules/core/dns/providers;
  providerFolders = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir providersDir)
  );
  filesOf =
    dir: filename:
    lib.concatMap (
      p: lib.optional (builtins.pathExists (dir + "/${p}/${filename}")) (dir + "/${p}/${filename}")
    ) (lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir dir)));
  providerImportChecks = [
    (is
      (
        coreDns.topLevelModules == [ ../../modules/core/dns/options.nix ]
        ++ filesOf providersDir "native.nix"
        ++ filesOf providersDir "kubernetes.nix"
        ++ [
          ../../modules/core/dns/records/externaldns.nix
          ../../modules/core/dns/records/ddns.nix
        ]
      )
      "modules/core/dns/default.nix's topLevelModules is exactly options.nix, then providers/*/native.nix, then providers/*/kubernetes.nix (in providers/'s own order), then records/"
    )
  ]
  ++ map (
    p:
    is (coreDns.providers ? ${p})
      "DNS provider folder providers/${p}/ (contract.nix): imported in modules/core/dns/default.nix's providers"
  ) providerFolders;

  # DNS's lower-level modules reach the lab only through the top-level
  # evaluation (step F's pilot): its settings, NixOS and nixidy modules are
  # nixlab.modules.{vars,nixos,nixidy}.dns there, and none of the files
  # that used to import them by name (modules/nixos/base/node.nix,
  # modules/k8s/nixidy.nix, modules/vars/options.nix) does any more - so
  # removing them from the top-level evaluation would remove them
  # everywhere, not leave a second way in.
  top = (import ../../modules/core { inherit lib; }).top.config.nixlab;
  underDns = p: builtins.isPath p && lib.hasPrefix (toString ../../modules/core/dns) (toString p);
  nodeImports =
    (import ../../modules/nixos/base/node.nix {
      inherit lib;
      hostname = null;
      userVars = null;
      nodeVars = null;
    }).imports;
  nixidyImports =
    (import ../../modules/k8s/nixidy.nix {
      inherit lib;
      vars = null;
      config = { };
      appsDir = null;
      nixlab = {
        modulesIn = import ../../lib/helpers/modules-in.nix { inherit lib; };
        core = import ../../modules/core { inherit lib; };
        unfinished = [ ];
        catalogApps.modules = [ ];
      };
    }).imports;
  topLevelChecks =
    map
      (
        class:
        is (
          top.modules.${class} ? dns
        ) "the top-level evaluation has DNS's ${class} modules (nixlab.modules.${class}.dns)"
      )
      [
        "vars"
        "nixos"
        "nixidy"
      ]
    ++ [
      (is (!lib.any underDns nodeImports)
        "modules/nixos/base/node.nix imports nothing from modules/core/dns/ (DNS's NixOS modules come only through the top-level evaluation)"
      )
      (is (!lib.any underDns nixidyImports)
        "modules/k8s/nixidy.nix imports nothing from modules/core/dns/ (DNS's nixidy modules come only through the top-level evaluation)"
      )
      (is (
        !lib.hasInfix "core/dns" (builtins.readFile ../../modules/nixos/base/node.nix)
        && !lib.hasInfix "core/dns" (builtins.readFile ../../modules/k8s/nixidy.nix)
        && !lib.hasInfix "../core/dns/options.nix" (builtins.readFile ../../modules/vars/options.nix)
      ) "node.nix, nixidy.nix and modules/vars/options.nix don't name DNS's files")
    ];

  # A provider folder with only contract.nix (no native.nix or
  # kubernetes.nix yet): fixtures/dns-provider-contract-only/onlycontract/
  # has exactly that shape. The same readDir + pathExists pattern must
  # accept it (no file to import is not an error).
  contractOnlyDir = ./fixtures/dns-provider-contract-only;
  contractOnlyChecks = [
    (is (lib.elem "onlycontract"
      (lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir contractOnlyDir)))
    ) "fixture tests/unit/fixtures/dns-provider-contract-only/onlycontract/ exists (contract.nix only)")
    (is (filesOf contractOnlyDir "native.nix" == [ ])
      "a provider folder with only contract.nix: no native.nix to import, readDir + pathExists skips it without erroring"
    )
    (is (filesOf contractOnlyDir "kubernetes.nix" == [ ])
      "a provider folder with only contract.nix: no kubernetes.nix to import, readDir + pathExists skips it without erroring"
    )
  ];

  pairs = {
    catalog = {
      native = catalogNative;
      kube = catalogKube;
    };
    inherit multi;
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
  # Blocky: what it's given, from the render.
  # (Its app and objects are named after it.)
  blockyName = (dnsOf blocky.kube).provider;
  blockyPorts = coreDns.providers.${blockyName}.ports;
  blockyConfig =
    lab: builtins.fromJSON (object lab blockyName "ConfigMap" blockyName).data."config.yml";
  blockySettings = lab: (master lab).services.${blockyName}.settings;
  mapping = dns: lib.listToAttrs (map (r: lib.nameValuePair r.name r.address) dns.records);
  hasApp = lab: app: lab.nixidyEnv.config.applications ? ${app};
  declared =
    lab: map (s: "${s.namespace}/${s.secretName}") lab.nixidyEnv.config.nixlab.secrets.declared;

  # AdGuard Home: what it's given, from the render.
  adguardName = (dnsOf adguard.kube).provider;
  adguardProvider = coreDns.providers.${adguardName};
  adguardConfig =
    lab: builtins.fromJSON (object lab adguardName "ConfigMap" adguardName).data."config.yml";
  adguardSettings = lab: (master lab).services.adguardhome.settings;
  # AdGuard's filtering.rewrites ({ domain; answer; }), by domain, to
  # compare against `mapping` (core/dns records by name).
  rewriteMapping = rw: lib.listToAttrs (map (r: lib.nameValuePair r.domain r.answer) rw);

  blockyChecks =
    let
      bk = dnsOf blocky.kube;
      bn = dnsOf blocky.native;
      pk = dnsOf multi.kube;
      inherit (blocky.kube.vars._nixlab.derived.ipPools) gateway;
      svc = proto: object blocky.kube blockyName "Service" "${blockyName}-dns-${proto}";
      secretOf = s: "${s.namespace}/${s.name}";
    in
    [
      (is (
        !bk.recordsFromRoutes
        && !bn.recordsFromRoutes
        && bk.externalDns == null
        && bk.recordsCleanup == null
        && bk.provider == blocky.kube.vars.dns.provider
      ) "Blocky: every name from the render, on both runtimes (no ExternalDNS)")
      (is (
        bn.records == (dnsOf multiNative).records && bn.server == (dnsOf multiNative).server
      ) "Blocky natively: the records Pi-hole has natively, at the same address")
      (is (byHost bk.routes == byHost pk.routes && bk.server == pk.server && bk.vpnDns == pk.vpnDns)
        "Blocky on Kubernetes: the routes Pi-hole's ExternalDNS publishes, at the same address, for VPN clients too"
      )
      (is
        (
          lib.sort lib.lessThan (map (r: r.name) bk.records) == lib.sort lib.lessThan (
            lib.concatMap (r: r.hosts) (lib.filter (r: r.exposure != "vpn") bk.routes) ++ bk.vpnOnly
          )
          && lib.all (
            r: r.address == (if lib.elem r.name bk.vpnOnly then bk.vpnAddress else gateway)
          ) bk.records
        )
        "Blocky on Kubernetes: every routed name a record at the gateway's address, the VPN-only ones at the VPN's"
      )
      (is (
        bk.upstreams == pk.upstreams && bk.blocklists == pk.blocklists && bn.blocklists == bk.blocklists
      ) "Blocky: the same upstream and ad lists as Pi-hole")
      # What each Blocky is given.
      (is
        (
          let
            c = blockyConfig blocky.kube;
          in
          c.customDNS.mapping == mapping bk
          && c.upstreams.groups.default == bk.upstreams
          && c.blocking.denylists.ads == map (l: l.url) bk.blocklists
          && c.blocking.clientGroupsBlock.default == lib.attrNames c.blocking.denylists
          && c.prometheus.enable
        )
        "Blocky on Kubernetes: its ConfigMap has the records, the upstream, the lists (by URL) and its metrics"
      )
      (is
        (
          let
            c = blockySettings blocky.native;
          in
          c.customDNS.mapping == mapping bn
          && c.upstreams.groups.default == bn.upstreams
          # nixpkgs' copy of each list, a file in the store
          && lib.all lib.id (
            lib.zipListsWith (
              f: l: lib.hasPrefix builtins.storeDir f && lib.hasInfix l.id f
            ) c.blocking.denylists.ads bn.blocklists
          )
          && lib.length c.blocking.denylists.ads == lib.length bn.blocklists
          && c.ports.dns == blockyPorts.dns
          && lib.elem blockyPorts.dns (master blocky.native).networking.firewall.allowedUDPPorts
        )
        "Blocky natively: services.blocky has the records, the upstream, nixpkgs' copy of the list, on the DNS port"
      )
      (is (
        (svc "udp").spec.loadBalancerIP == pk.server
        && (svc "tcp").spec.loadBalancerIP == pk.server
        && (chartValues multi.kube).serviceDns.loadBalancerIP == pk.server
        &&
          lib.all
            (
              proto:
              lib.all (p: p.port == blockyPorts.dns && p.targetPort == blockyPorts.podDns) (svc proto).spec.ports
            )
            [
              "udp"
              "tcp"
            ]
      ) "Blocky on Kubernetes: DNS at the address Pi-hole's Service has (dns.address), on the DNS port")
      (is (
        object blocky.kube blockyName "DaemonSet" blockyName != null
        && !(hasApp blocky.kube pk.provider)
        && !(hasApp blocky.kube "externaldns-${pk.externalDns.provider}")
        && hasApp multi.kube pk.provider
        && hasApp multi.kube "externaldns-${pk.externalDns.provider}"
        && !(hasApp multi.kube blockyName)
      ) "the provider picks what's rendered: Blocky's DaemonSet, or Pi-hole and its ExternalDNS")
      (is (
        bk.adminSecret == null
        && bn.adminSecret == null
        && !(lib.elem (secretOf pk.adminSecret) (declared blocky.kube ++ declared blocky.native))
        && !(lib.elem "${multi.kube.vars._nixlab.derived.namespaces.dns}/${pk.externalDns.secret.name}" (
          declared blocky.kube
        ))
        && lib.elem (secretOf pk.adminSecret) (declared multi.kube)
      ) "Pi-hole's Secrets only with Pi-hole")
      (is (
        (master blocky.native).services.${blockyName}.enable
        && !(master blocky.native).services.pihole-ftl.enable
        && (master multiNative).services.pihole-ftl.enable
        && !(master multiNative).services.${blockyName}.enable
      ) "natively, the provider picks the service: Blocky or Pi-hole FTL, never both")
      (is (
        map coreDns.providers.${blockyName}.upstream [
          "192.168.1.1"
          "127.0.0.2#5399"
          "fd00::1#53"
        ] == [
          "192.168.1.1"
          "127.0.0.2:5399"
          "[fd00::1]:53"
        ]
      ) "Blocky takes upstreamDns' <address>#<port> as <address>:<port>")
    ];

  adguardChecks =
    let
      ak = dnsOf adguard.kube;
      an = dnsOf adguard.native;
      pk = dnsOf multi.kube;
      inherit (adguard.kube.vars._nixlab.derived.ipPools) gateway;
      svc = proto: object adguard.kube adguardName "Service" "${adguardName}-dns-${proto}";
      secretOf = s: "${s.namespace}/${s.name}";
    in
    [
      (is (
        !ak.recordsFromRoutes
        && !an.recordsFromRoutes
        && ak.externalDns == null
        && ak.recordsCleanup == null
        && ak.provider == adguard.kube.vars.dns.provider
      ) "AdGuard Home: every name from the render, on both runtimes (no ExternalDNS)")
      (is (
        an.records == (dnsOf multiNative).records && an.server == (dnsOf multiNative).server
      ) "AdGuard Home natively: the records Pi-hole has natively, at the same address")
      (is (byHost ak.routes == byHost pk.routes && ak.server == pk.server && ak.vpnDns == pk.vpnDns)
        "AdGuard Home on Kubernetes: the routes Pi-hole's ExternalDNS publishes, at the same address, for VPN clients too"
      )
      (is
        (
          lib.sort lib.lessThan (map (r: r.name) ak.records) == lib.sort lib.lessThan (
            lib.concatMap (r: r.hosts) (lib.filter (r: r.exposure != "vpn") ak.routes) ++ ak.vpnOnly
          )
          && lib.all (
            r: r.address == (if lib.elem r.name ak.vpnOnly then ak.vpnAddress else gateway)
          ) ak.records
        )
        "AdGuard Home on Kubernetes: every routed name a record at the gateway's address, the VPN-only ones at the VPN's"
      )
      (is (
        ak.upstreams == pk.upstreams && ak.blocklists == pk.blocklists && an.blocklists == ak.blocklists
      ) "AdGuard Home: the same upstream and ad lists as Pi-hole")
      # What each AdGuard Home is given (schema_version is set at the
      # Kubernetes deployment, not shared with native, so it isn't checked
      # here).
      (is
        (
          let
            c = adguardConfig adguard.kube;
          in
          rewriteMapping c.filtering.rewrites == mapping ak
          && lib.all (r: r.enabled) c.filtering.rewrites
          && c.dns.upstream_dns == ak.upstreams
          && map (f: f.url) c.filters == map (l: l.url) ak.blocklists
          &&
            c.users == [
              {
                name = "admin";
                password = adguardProvider.adminPasswordPlaceholder;
              }
            ]
        )
        "AdGuard Home on Kubernetes: its ConfigMap has the records (as rewrites), the upstream, the lists (by URL) and the password placeholder"
      )
      (is
        (
          let
            c = adguardSettings adguard.native;
          in
          rewriteMapping c.filtering.rewrites == mapping an
          && lib.all (r: r.enabled) c.filtering.rewrites
          && c.dns.upstream_dns == an.upstreams
          # nixpkgs' copy of each list, a file in the store: a plain path
          # (AdGuard's fetcher has no file:// scheme), allowed as a local
          # filter by safe_fs_patterns.
          && lib.all lib.id (
            lib.zipListsWith (
              f: l: lib.hasPrefix builtins.storeDir f.url && lib.hasInfix l.id f.url
            ) c.filters an.blocklists
          )
          && lib.length c.filters == lib.length an.blocklists
          && c.filtering.safe_fs_patterns == [ "${builtins.storeDir}/*/*" ]
          && c.dns.port == adguardProvider.ports.dns
          && lib.elem adguardProvider.ports.dns (master adguard.native).networking.firewall.allowedUDPPorts
        )
        "AdGuard Home natively: services.adguardhome has the records (as rewrites), the upstream, nixpkgs' copy of the list, on the DNS port"
      )
      (is
        (
          (svc "udp").spec.loadBalancerIP == pk.server
          && (svc "tcp").spec.loadBalancerIP == pk.server
          && (chartValues multi.kube).serviceDns.loadBalancerIP == pk.server
          &&
            lib.all
              (
                proto:
                lib.all (
                  p: p.port == adguardProvider.ports.dns && p.targetPort == adguardProvider.ports.podDns
                ) (svc proto).spec.ports
              )
              [
                "udp"
                "tcp"
              ]
        )
        "AdGuard Home on Kubernetes: DNS at the address Pi-hole's Service has (dns.address), on the DNS port"
      )
      (is (
        object adguard.kube adguardName "Deployment" adguardName != null
        && !(hasApp adguard.kube pk.provider)
        && !(hasApp adguard.kube "externaldns-${pk.externalDns.provider}")
        && hasApp multi.kube pk.provider
        && hasApp multi.kube "externaldns-${pk.externalDns.provider}"
        && !(hasApp multi.kube adguardName)
      ) "the provider picks what's rendered: AdGuard's Deployment, or Pi-hole and its ExternalDNS")
      (is
        (
          ak.adminSecret != null
          && an.adminSecret != null
          && ak.adminSecret == an.adminSecret
          && lib.elem (secretOf ak.adminSecret) (declared adguard.kube)
          && lib.elem (secretOf an.adminSecret) (declared adguard.native)
          && !(lib.elem "${multi.kube.vars._nixlab.derived.namespaces.dns}/${pk.externalDns.secret.name}" (
            declared adguard.kube
          ))
        )
        "AdGuard Home has its own admin Secret, on both runtimes, like Pi-hole's (but no ExternalDNS Secret)"
      )
      (is (
        (master adguard.native).services.adguardhome.enable
        && !(master adguard.native).services.pihole-ftl.enable
        && (master multiNative).services.pihole-ftl.enable
        && !(master multiNative).services.adguardhome.enable
      ) "natively, the provider picks the service: AdGuard Home or Pi-hole FTL, never both")
      (is (
        map adguardProvider.upstream [
          "192.168.1.1"
          "127.0.0.2#5399"
          "fd00::1#53"
        ] == [
          "192.168.1.1"
          "127.0.0.2:5399"
          "[fd00::1]:53"
        ]
      ) "AdGuard Home takes upstreamDns' <address>#<port> as <address>:<port>")
      (is (
        (adguardConfig adguard.kube).dns.enable_dnssec == ak.dnssec
        && (adguardSettings adguard.native).dns.enable_dnssec == an.dnssec
        && ak.dnssec
      ) "AdGuard Home maps dns.dnssec to its own dns.enable_dnssec, on both runtimes (default: on)")
    ];

  # Technitium DNS Server: what it's given, from the render, and from its
  # settings -> API mapping directly (it has no config file or rendered
  # object to read the mapping back from: modules/core/dns/providers/
  # technitium/contract.nix's `settings` and `applyScript` are the mapping,
  # so these check them as functions too).
  technitiumName = (dnsOf technitium.kube).provider;
  technitiumProvider = coreDns.providers.${technitiumName};
  technitiumContainers =
    (object technitium.kube technitiumName "Deployment" technitiumName).spec.template.spec.containers;
  technitiumMainContainer = lib.findFirst (c: c.name == technitiumName) null technitiumContainers;
  technitiumApplyContainer = lib.findFirst (c: c.name == "apply") null technitiumContainers;
  # Its image's own tag (pins/default.nix, as rendered into the
  # Deployment above): the same image:tag@digest shape tests/vm/images.nix
  # parses pins/lock.json's with.
  technitiumImageTag = lib.elemAt (builtins.match "(.+):([^:/@]+)@(sha256:[0-9a-f]{64})" technitiumMainContainer.image) 1;
  # nixpkgs' own native package's version (modules/core/dns/providers/
  # technitium/native.nix takes its package as nixpkgs ships it: no
  # override of its own).
  technitiumNativeVersion = (master technitium.native).services.technitium-dns-server.package.version;

  technitiumChecks =
    let
      tk = dnsOf technitium.kube;
      tn = dnsOf technitium.native;
      pk = dnsOf multi.kube;
      inherit (technitium.kube.vars._nixlab.derived.ipPools) gateway;
      svc = proto: object technitium.kube technitiumName "Service" "${technitiumName}-dns-${proto}";
      secretOf = s: "${s.namespace}/${s.name}";
      # The mapping itself, called directly with a made-up ad list (not
      # read back from any rendered object: Technitium has none).
      testSettings = technitiumProvider.settings {
        dns = tn;
        lists = [ "file:///fake/hosts" ];
        webAddress = "127.0.0.1";
        httpPort = technitiumProvider.ports.http;
        dnsEndpoint = "0.0.0.0:53,[::]:53";
      };
      testScript = technitiumProvider.applyScript testSettings;
    in
    [
      (is (
        !tk.recordsFromRoutes
        && !tn.recordsFromRoutes
        && tk.externalDns == null
        && tk.recordsCleanup == null
        && tk.provider == technitium.kube.vars.dns.provider
      ) "Technitium DNS Server: every name from the render, on both runtimes (no ExternalDNS)")
      (is (
        tn.records == (dnsOf multiNative).records && tn.server == (dnsOf multiNative).server
      ) "Technitium DNS Server natively: the records Pi-hole has natively, at the same address")
      (is (byHost tk.routes == byHost pk.routes && tk.server == pk.server && tk.vpnDns == pk.vpnDns)
        "Technitium DNS Server on Kubernetes: the routes Pi-hole's ExternalDNS publishes, at the same address, for VPN clients too"
      )
      (is
        (
          lib.sort lib.lessThan (map (r: r.name) tk.records) == lib.sort lib.lessThan (
            lib.concatMap (r: r.hosts) (lib.filter (r: r.exposure != "vpn") tk.routes) ++ tk.vpnOnly
          )
          && lib.all (
            r: r.address == (if lib.elem r.name tk.vpnOnly then tk.vpnAddress else gateway)
          ) tk.records
        )
        "Technitium DNS Server on Kubernetes: every routed name a record at the gateway's address, the VPN-only ones at the VPN's"
      )
      (is (
        tk.upstreams == pk.upstreams && tk.blocklists == pk.blocklists && tn.blocklists == tk.blocklists
      ) "Technitium DNS Server: the same upstream and ad lists as Pi-hole")
      # The settings -> API mapping: `settings` carries the records and
      # the upstream (converted the same way Blocky's and AdGuard's are)
      # and the lists it's given, and `applyScript` declares every one of
      # them to Technitium's own API (there's no config file or ConfigMap
      # to read this back from, unlike Blocky's and AdGuard's: these check
      # the mapping functions directly).
      (is
        (
          testSettings.forwarders == map technitiumProvider.upstream tn.upstreams
          && testSettings.blockListUrls == [ "file:///fake/hosts" ]
          && testSettings.records == tn.records
          && testSettings.webServiceLocalAddresses == "127.0.0.1"
          && testSettings.webServiceHttpPort == technitiumProvider.ports.http
          && testSettings.dnsServerLocalEndPoints == "0.0.0.0:53,[::]:53"
          # dns.dnssec (default true: on for Pi-hole, AdGuard Home and
          # Technitium DNS Server, core/dns/default.nix's own `dnssec`
          # capability) mapped straight through to the one field here.
          && testSettings.dnssecValidation == tn.dnssec
          && tn.dnssec
        )
        "Technitium DNS Server: settings carries the records, the converted upstream and the lists it's given"
      )
      (is
        (
          lib.hasInfix "forwarders=${lib.concatStringsSep "," testSettings.forwarders}" testScript
          && lib.hasInfix "blockListUrls=file:///fake/hosts" testScript
          && lib.hasInfix "webServiceLocalAddresses=127.0.0.1" testScript
          && lib.hasInfix "dnsServerLocalEndPoints=0.0.0.0:53,[::]:53" testScript
          && lib.hasInfix "dnssecValidation=true" testScript
          && lib.hasInfix "/api/user/login" testScript
          && lib.hasInfix "/api/settings/set" testScript
          && lib.hasInfix "/api/zones/create" testScript
          && lib.hasInfix "/api/zones/records/add" testScript
          && lib.hasInfix "/api/zones/delete" testScript
          && lib.hasInfix "NIXLAB_TECHNITIUM_PASSWORD_FILE" testScript
        )
        "Technitium DNS Server: the apply script declares every setting and record through its own HTTP API"
      )
      (is (
        map technitiumProvider.upstream [
          "192.168.1.1"
          "127.0.0.2#5399"
          "fd00::1#53"
        ] == [
          "192.168.1.1"
          "127.0.0.2:5399"
          "[fd00::1]:53"
        ]
      ) "Technitium DNS Server takes upstreamDns' <address>#<port> as <address>:<port>")
      (is
        (
          (svc "udp").spec.loadBalancerIP == pk.server
          && (svc "tcp").spec.loadBalancerIP == pk.server
          && (chartValues multi.kube).serviceDns.loadBalancerIP == pk.server
          &&
            lib.all
              (
                proto:
                lib.all (
                  p: p.port == technitiumProvider.ports.dns && p.targetPort == technitiumProvider.ports.podDns
                ) (svc proto).spec.ports
              )
              [
                "udp"
                "tcp"
              ]
        )
        "Technitium DNS Server on Kubernetes: DNS at the address Pi-hole's Service has (dns.address), on the DNS port"
      )
      (is
        (
          object technitium.kube technitiumName "Deployment" technitiumName != null
          && technitiumMainContainer != null
          && technitiumApplyContainer != null
          && technitiumMainContainer.securityContext.capabilities.drop == [ "ALL" ]
          && technitiumMainContainer.securityContext.capabilities.add == [ "NET_BIND_SERVICE" ]
          && technitiumApplyContainer.securityContext.capabilities.drop == [ "ALL" ]
          && !(technitiumApplyContainer.securityContext ? capabilities.add)
          && !(hasApp technitium.kube pk.provider)
          && !(hasApp technitium.kube "externaldns-${pk.externalDns.provider}")
          && hasApp multi.kube pk.provider
          && hasApp multi.kube "externaldns-${pk.externalDns.provider}"
          && !(hasApp multi.kube technitiumName)
        )
        "the provider picks what's rendered: Technitium's Deployment, with its apply sidecar - dropping every capability it can, adding back only the one its main container proves it needs"
      )
      (is (
        tk.adminSecret != null
        && tn.adminSecret != null
        && tk.adminSecret == tn.adminSecret
        && lib.elem (secretOf tk.adminSecret) (declared technitium.kube)
        && lib.elem (secretOf tn.adminSecret) (declared technitium.native)
        && !(lib.elem "${multi.kube.vars._nixlab.derived.namespaces.dns}/${pk.externalDns.secret.name}" (
          declared technitium.kube
        ))
      ) "Technitium DNS Server has its own admin Secret, on both runtimes, like AdGuard's")
      (is
        (
          (master technitium.native).services.technitium-dns-server.enable
          && !(master technitium.native).services.pihole-ftl.enable
          && !(master technitium.native).services.blocky.enable
          && !(master technitium.native).services.adguardhome.enable
          && (master multiNative).services.pihole-ftl.enable
          && !(master multiNative).services.technitium-dns-server.enable
          && lib.elem technitiumProvider.ports.dns (master technitium.native)
          .networking.firewall.allowedUDPPorts
        )
        "natively, the provider picks the service: Technitium DNS Server or Pi-hole FTL (and not Blocky's or AdGuard's), never more than one"
      )
      (is (technitiumImageTag == technitiumNativeVersion)
        "Technitium DNS Server runs the same version on both runtimes: the cluster's pinned image (${technitiumImageTag}) and nixpkgs' own native package (${technitiumNativeVersion}) - otherwise dns.provider = \"technitium\" means two different servers depending on kubernetes.enable"
      )
    ];
in
{
  core-dns = expect "core-dns" (
    [
      (is (lib.all (impl: lib.all (f: impl ? ${f}) coreDns.interface) (
        lib.attrValues impls
      )) "every DNS implementation provides the whole interface (core/dns/default.nix)")
      (is (lib.all
        (
          p:
          lib.elem p.tier [
            "core"
            "standard"
          ]
        )
        (lib.attrValues coreDns.providers)
      ) "every DNS provider's tier is \"core\" or \"standard\" (core/dns/providers/<p>/contract.nix)")
      (is (
        lib.count (p: p.tier == "core") (lib.attrValues coreDns.providers) == 1
      ) "exactly one DNS provider is core")
      (is (
        coreDns.providers.pihole.tier == "core"
      ) "Pi-hole is DNS's core provider (dns.provider's default)")
      (is (
        lib.attrNames impls == lib.sort lib.lessThan (
          lib.concatMap (p: map (r: "${p}-${r}") (lib.attrNames coreDns.runtimes)) (
            lib.attrNames coreDns.providers
          )
        )
      ) "an implementation for every provider on every runtime")
      (is (lib.all
        (
          lab:
          let
            d = dnsOf lab;
            implOf =
              impls."${lab.vars.dns.provider}-${if lab.vars.kubernetes.enable then "kubernetes" else "native"}";
          in
          d.name == implOf.name && d.provider == lab.vars.dns.provider
        )
        [
          labs.default
          labs.catalog
          blocky.kube
          blocky.native
          adguard.kube
          adguard.native
          technitium.kube
          technitium.native
        ]
      ) "the runtime and dns.provider pick the implementation")
      # dns.dnssec: on by default, and each provider's own `dnssec`
      # capability (core/dns/default.nix) - what docs/options read instead
      # of hardcoding which provider that is.
      (is (dnsOf labs.default).dnssec "dns.dnssec defaults to on")
      (is
        (
          coreDns.providers.pihole.dnssec
          && coreDns.providers.adguard.dnssec
          && coreDns.providers.technitium.dnssec
          && !coreDns.providers.blocky.dnssec
        )
        "dns.dnssec's provider capability: on for Pi-hole, AdGuard Home and Technitium DNS Server, off for Blocky (no DNSSEC validation support)"
      )
      (is (
        (piholeFtl catalogNative).dnssec && (chartValues catalogKube).ftl.dns_dnssec
      ) "Pi-hole maps dns.dnssec to FTL's own dns.dnssec, on both runtimes (default: on)")
    ]
    ++ blockyChecks
    ++ adguardChecks
    ++ technitiumChecks
    ++ [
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
        "default lab (Kubernetes): Pi-hole at dns.address, VPN clients use it, its own records only the VPN-only names (Longhorn's UI)"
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
    ++ providerImportChecks
    ++ topLevelChecks
    ++ contractOnlyChecks
  );
}
