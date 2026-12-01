# Apps are isolated from each other (lib/apps/isolation.nix): every app's
# namespace denies ingress but from its own pods, the gateway, the VPN (vpn
# apps), the status page, monitoring and allowFrom; Cilium's gateway gets a
# CiliumNetworkPolicy; the opt-outs.
{
  baseVars,
  expect,
  is,
  k8sVars,
  labs,
  lib,
  mkTestLab,
  object,
  typedVars,
}:

let
  # One lab: webApps (lan, internal, vpn, not isolated), databases (next to
  # an app, and alone), catalog apps (an image, a chart, a NixOS image), the
  # status page.
  lab = mkTestLab {
    extraCatalog = ../catalog;
    overrides = {
      nodes.tmaster.address = "192.168.1.10";
      statusPage.enable = true;
      apps = {
        whoami = {
          enable = true;
          allowFrom = [ "friend" ];
        };
        chartdemo.enable = true;
        vaultwarden = {
          enable = true;
          nixosImage = true;
        };
      };
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        let
          app =
            name: extra:
            nixlab.webApp (
              {
                inherit name;
                image = "docker.io/traefik/whoami:v1.11.0";
                port = 80;
              }
              // extra
            );
        in
        {
          imports = [
            (app "web" { allowFrom = [ "friend" ]; })
            (app "friend" { host = null; })
            (app "vpnapp" { exposure = "vpn"; })
            (app "open" {
              host = null;
              isolation = false;
            })
            (nixlab.database {
              name = "web-db";
              namespace = "web";
            })
            (nixlab.database {
              name = "lonely-db";
              allowFrom = [ "web" ];
            })
          ];
        }
      )
    ];
  };
  policyIn = l: app: object l app "NetworkPolicy" "nixlab-isolation-${app}";
  ciliumIn = l: app: object l app "CiliumNetworkPolicy" "nixlab-isolation-${app}-gateway";
  policy = policyIn lab;
  # The namespaces a policy lets in, and whether it lets its own pods in.
  sources =
    p:
    lib.concatMap (
      r:
      lib.concatMap (
        f:
        lib.optional (f ? namespaceSelector) f.namespaceSelector.matchLabels."kubernetes.io/metadata.name"
      ) (r.from or [ ])
    ) p.spec.ingress;
  ownPods = p: lib.any (r: lib.any (f: f == { podSelector = { }; }) (r.from or [ ])) p.spec.ingress;
  # Default-deny for every pod of the namespace, ingress only.
  denies =
    p: p != null && p.spec.podSelector == { } && p.spec.policyTypes == [ "Ingress" ] && ownPods p;
  lets =
    p: namespaces: denies p && lib.sort (a: b: a < b) (sources p) == lib.sort (a: b: a < b) namespaces;

  # The helpers alone, with settings of their own (cheap: no render).
  helpers =
    overrides:
    import ../../lib/apps {
      inherit lib;
      userVars = typedVars (lib.recursiveUpdate baseVars overrides);
    };
  objectsOf = m: name: map builtins.fromJSON m.applications.${name}.yamls;
  policyOf = m: name: lib.findFirst (o: o.kind == "NetworkPolicy") null (objectsOf m name);
  ciliumOf = m: name: lib.findFirst (o: o.kind == "CiliumNetworkPolicy") null (objectsOf m name);
  webWith =
    overrides: args:
    (helpers overrides).webApp (
      {
        name = "web";
        image = "docker.io/traefik/whoami:v1.11.0";
        port = 80;
      }
      // args
    );
  dbWith = overrides: (helpers overrides).database { name = "db"; };
  monitored.monitoring.enable = true;
  ciliumGateway = {
    network.stack = "cilium";
    ingress.implementation = "cilium";
    nodes.tmaster.address = "192.168.1.10";
    lanGatewayIp = "192.168.1.195";
  };
  # Every allow-from source on (the VPN, single sign-on, a vpn app, the
  # status page, monitoring, the edge proxy with its proxies): the platform's
  # namespaces still get no policy of nixlab's isolation. (The VPN's
  # LoadBalancer has externalTrafficPolicy Cluster: peers' UDP arriving at a
  # node without the pod is SNATed to that node's address, which any ingress
  # policy in wireguard-system would drop.)
  platformOverrides = {
    nodes.tmaster.address = "192.168.1.10";
    sso.enable = true;
    statusPage.enable = true;
    monitoring.enable = true;
    apps.telegram-proxy.enable = true;
    apps.signal-proxy.enable = true;
  };
  platformLab = mkTestLab {
    overrides = platformOverrides;
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "vault";
          image = "docker.io/traefik/whoami:v1.11.0";
          port = 80;
          exposure = "vpn";
        }
      )
    ];
  };
  platformVars = k8sVars platformOverrides;
  # Every policy rendered, with its application's namespace when it names
  # none.
  allPolicies = lib.concatLists (
    lib.mapAttrsToList (
      _: a:
      map (o: o // { ns = o.metadata.namespace or a.namespace; }) (
        lib.filter (
          o:
          lib.elem o.kind [
            "NetworkPolicy"
            "CiliumNetworkPolicy"
            "CiliumClusterwideNetworkPolicy"
          ]
        ) (a.objects or [ ])
      )
    ) platformLab.nixidyEnv.config.applications
  );
  policiesIn = ns: lib.filter (p: p.ns == ns) allPolicies;
  isIsolation = p: lib.hasPrefix "nixlab-isolation-" p.metadata.name;
  # nixlab's namespaces but the status page's (a webApp, isolated as any).
  platformNamespaces = lib.remove platformVars.namespaces.statusPage (
    lib.attrValues platformVars.namespaces
  );
  # The platform's own policies, older than isolation: Traefik only from
  # the edge proxy (its pods only, with the edge proxy on), and Longhorn's
  # (its chart's, with monitoring on, and nixlab's for its metrics).
  ownPolicy =
    p: p.metadata.name == "traefik-from-edge-only" || p.ns == platformVars.namespaces.longhorn;
in
{
  platform-no-isolation = expect "platform-no-isolation" [
    (is
      (
        platformVars.layers.vpn
        && platformVars.features.sso
        && platformVars.monitoring.enable
        && platformVars.features.statusPage
        && platformVars.edge.enable
        && (policyIn platformLab "vault") != null
      )
      "the lab has every allow-from source on (VPN, SSO, a vpn app, the status page, monitoring, the edge proxy)"
    )
    (is (
      policiesIn "wireguard-system" == [ ]
    ) "no policy in wireguard-system (the VPN's SNATed peers, Dex for SSO)")
    (is (policiesIn "pihole-system" == [ ]) "no policy in pihole-system")
    (is (map (p: p.metadata.name) (policiesIn "gateway-system") == [ "traefik-from-edge-only" ])
      "in gateway-system only the edge proxy's own policy for Traefik's pods (older than isolation), no isolation policy"
    )
    (is (lib.all (
      p: p.kind == "NetworkPolicy" && p.spec.podSelector.matchLabels."app.kubernetes.io/name" == "traefik"
    ) (policiesIn "gateway-system")) "that one selects Traefik's pods only")
    (is (policiesIn "signal-proxy" == [ ] && policiesIn "telegram-proxy" == [ ])
      "the catalog's module entries (signal-proxy, telegram-proxy) get no isolation policy: Traefik's passthrough and HAProxy still reach them"
    )
    (is (lib.all (
      p: !(isIsolation p) || !(lib.elem p.ns platformNamespaces)
    ) allPolicies) "no isolation policy in any platform namespace")
    (is (lib.all (p: isIsolation p || ownPolicy p) allPolicies)
      "every other policy is one of the platform's own, older ones (Traefik's from the edge proxy, Longhorn's in longhorn-system)"
    )
    (is (lib.all (p: p.kind != "CiliumClusterwideNetworkPolicy") allPolicies) "no cluster-wide policy")
  ];

  network-policies = expect "network-policies" [
    # webApps
    (is (lets (policy "web") [
      "gateway-system"
      "status"
      "friend"
    ]) "a lan webApp lets in its own pods, the gateway (Traefik), the status page and allowFrom")
    (is (lets (policy "friend")
      [ ]
    ) "a webApp without a route lets in only its own pods (no gateway, no status page)")
    (is (lets (policy "vpnapp") [
      "wireguard-system"
      "status"
    ]) "a vpn webApp lets in the VPN's Caddy (no gateway: it has no route there) and the status page")
    (is (
      (policy "open").spec.ingress == [ { } ] && (policy "open").spec.podSelector == { }
    ) "isolation = false lets everyone into its namespace")
    (is (lib.all (a: ciliumIn lab a == null) [
      "web"
      "vpnapp"
    ]) "with Traefik, no CiliumNetworkPolicy")
    # databases
    (is (
      lets (policy "web-db") [ ] && (policy "web-db").metadata.namespace == "web"
    ) "a database next to its app: its namespace, its own pods (the app reaches it)")
    (is (lets (policy "lonely-db") [
      "web"
    ]) "a database in a namespace of its own: allowFrom lets its app in")
    # catalog apps
    (is (lets (policy "whoami") [
      "gateway-system"
      "status"
      "friend"
    ]) "a catalog app (image): the gateway, the status page, apps.<name>.allowFrom")
    (is (lets (policy "chartdemo") [
      "gateway-system"
      "status"
    ]) "a catalog app (chart): every pod of the chart, its own namespace's components between them")
    (is (lets (policy "vaultwarden") [
      "wireguard-system"
      "status"
    ]) "a catalog app (NixOS image), vpn by default: the VPN's Caddy")
    # nixlab's own apps built on webApp
    (is (lets (policy "status") [
      "gateway-system"
      "status"
    ]) "the status page itself: the gateway (and its own namespace)")
    # Cilium's gateway: its Envoy has the `ingress` identity, which only a
    # CiliumNetworkPolicy names.
    (is
      (
        let
          c = ciliumIn labs.cilium-gateway "private";
        in
        c != null
        && c.spec.endpointSelector == { }
        && c.spec.ingress == [ { fromEntities = [ "ingress" ]; } ]
        && lets (policyIn labs.cilium-gateway "private") [ ]
        && ciliumIn labs.cilium-gateway "open" != null
      )
      "with Cilium's gateway, a lan or public app lets in the ingress entity (a CiliumNetworkPolicy), not the gateway's namespace"
    )
    (is (
      ciliumIn labs.cilium-gateway "vault" == null
      && ciliumIn labs.cilium-gateway "hidden" == null
      && lets (policyIn labs.cilium-gateway "vault") [ "wireguard-system" ]
    ) "with Cilium's gateway, a vpn app or one without a route gets no gateway policy")
    (is (
      let
        m = webWith {
          network.stack = "cilium";
          nodes.tmaster.address = "192.168.1.10";
        } { };
      in
      ciliumOf m "web" == null && lets (policyOf m "web") [ "gateway-system" ]
    ) "Cilium as the network with Traefik: the plain NetworkPolicy, Traefik's namespace")
    # The helpers, with settings of their own
    (is (
      ciliumOf (webWith ciliumGateway { }) "web" != null
      && ciliumOf (webWith ciliumGateway { host = null; }) "web" == null
      && ciliumOf (webWith ciliumGateway { isolation = false; }) "web" == null
    ) "the Cilium form only for an isolated app the gateway routes")
    (is (
      lets (policyOf (webWith monitored { }) "web") [
        "gateway-system"
        "monitoring"
      ]
      && lets (policyOf (dbWith monitored) "db") [ ]
    ) "with monitoring, Prometheus may scrape an app (not a database)")
    (is
      (lets (policyOf (webWith {
        edge = {
          enable = true;
          tcp."2222" = "web.web.svc.cluster.local:22";
        };
      } { host = null; }) "web") [ "gateway-system" ])
      "with edge.tcp ports, the edge proxy (in the gateway's namespace) reaches apps without a route too"
    )
    (is (
      policyOf (webWith { networkPolicies.enable = false; } { }) "web" == null
      && policyOf (dbWith { networkPolicies.enable = false; }) "db" == null
      && ciliumOf (webWith (ciliumGateway // { networkPolicies.enable = false; }) { }) "web" == null
    ) "networkPolicies.enable = false: no policies at all")
    (is (
      !(builtins.tryEval (
        builtins.deepSeq (objectsOf (webWith { } { allowFrom = "friend"; }) "web") true
      )).success
    ) "allowFrom must be a list")
  ];
}
