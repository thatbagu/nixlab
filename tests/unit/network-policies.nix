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
  master,
  mkTestLab,
  object,
  typedVars,
  whoamiApp,
}:

let
  # net (nixlab.net, at its real call sites): tests/ aren't scanned by
  # no-cross-imports, so this is the direct import. edge.tcp's own targets
  # are free text (whatever address you give it), but these two name a
  # real in-cluster Service, so built the same way nixlab would.
  net = import ../../lib/network/net.nix { inherit lib; };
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
        vaultwarden.enable = true;
        jellyfin = {
          enable = true;
          nixosImage = true;
        };
      };
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        let
          app = whoamiApp nixlab;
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
    let
      userVars = typedVars (lib.recursiveUpdate baseVars overrides);
      nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
    in
    import ../../lib/apps {
      inherit lib userVars;
      inherit (nixlabDeps) core;
      handover = nixlabDeps.appHandoverFor userVars;
    };
  objectsOf = m: name: map builtins.fromJSON m.applications.${name}.yamls;
  policyOf = m: name: lib.findFirst (o: o.kind == "NetworkPolicy") null (objectsOf m name);
  ciliumOf = m: name: lib.findFirst (o: o.kind == "CiliumNetworkPolicy") null (objectsOf m name);
  webWith = overrides: args: whoamiApp (helpers overrides) "web" args;
  dbWith = overrides: (helpers overrides).database { name = "db"; };
  monitored.monitoring.enable = true;
  ciliumGateway = {
    network.stack = "cilium";
    gateway.implementation = "cilium";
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
    # Dex for SSO (below): sso.provider's default is Authelia now
    # (modules/core/sso/options.nix), so pin Dex explicitly - this fixture
    # is about the VPN pod's own namespace (wireguard-system), Dex's.
    sso = {
      enable = true;
      provider = "dex";
    };
    statusPage.enable = true;
    monitoring.enable = true;
    apps.telegram-proxy.enable = true;
    apps.signal-proxy.enable = true;
  };
  platformLab = mkTestLab {
    overrides = platformOverrides;
    extraAppModules = [
      ({ nixlab, ... }: whoamiApp nixlab "vault" { exposure = "vpn"; })
    ];
  };
  platformVars = k8sVars platformOverrides;
  # Every policy rendered (after nixlab's transforms: the automatic allows
  # too), with its application's namespace when it names none.
  transformed = platformLab.nixidyEnv.config.build._transformedObjects;
  allPolicies = lib.concatLists (
    lib.mapAttrsToList (
      name: a:
      map (o: o // { ns = o.metadata.namespace or a.namespace; }) (
        lib.filter (
          o:
          lib.elem o.kind [
            "NetworkPolicy"
            "CiliumNetworkPolicy"
            "CiliumClusterwideNetworkPolicy"
          ]
        ) (transformed.${name} or [ ])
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

  # The render after nixlab's transforms (modules/k8s/isolation.nix).
  rendered = l: app: l.nixidyEnv.config.build._transformedObjects.${app};
  renderedIn =
    l: app: kind: name:
    lib.findFirst (o: o.kind == kind && o.metadata.name == name) null (rendered l app);

  # Automatic allows: a chart with webhooks (MetalLB's: its controller's
  # and frr-k8s' status cleaner's), Services of every kind next to an app
  # (a LoadBalancer with Local, a NodePort with Cluster, and from an
  # application of their own placed in its namespace, a LoadBalancer
  # without a policy: Cluster), and a chart with a webhook in a namespace
  # that isn't isolated.
  autoModules = [
    (
      { nixlab, charts, ... }:
      {
        imports = [
          (nixlab.chartApp {
            name = "hooked";
            chart = charts.metallb.metallb;
          })
          (nixlab.chartApp {
            name = "hooked-open";
            chart = charts.metallb.metallb;
            isolation = false;
          })
          (nixlab.webApp {
            name = "lbapp";
            image = "docker.io/traefik/whoami:v1.11.0";
            port = 80;
            host = null;
            extraResources = [
              (svc "local" {
                type = "LoadBalancer";
                externalTrafficPolicy = "Local";
                ports = [ { port = 25; } ];
              })
              (svc "nodeport" {
                type = "NodePort";
                externalTrafficPolicy = "Cluster";
                ports = [
                  {
                    port = 80;
                    targetPort = "http";
                  }
                ];
              })
              (svc "internal" { ports = [ { port = 8080; } ]; })
            ];
          })
        ];
        applications.lbextra = {
          namespace = "lbapp";
          yamls = [
            (builtins.toJSON (
              svc "cluster" {
                type = "LoadBalancer";
                ports = [
                  {
                    port = 53;
                    targetPort = 5353;
                    protocol = "UDP";
                  }
                ];
              }
            ))
          ];
        };
      }
    )
  ];
  svc = name: spec: {
    apiVersion = "v1";
    kind = "Service";
    metadata = {
      inherit name;
      namespace = "lbapp";
    };
    spec = {
      selector."app.kubernetes.io/name" = "lbapp";
    }
    // spec;
  };
  autoLab = mkTestLab {
    overrides.nodes.tmaster.address = "192.168.1.10";
    extraAppModules = autoModules;
  };
  autoCilium = mkTestLab {
    overrides = {
      nodes.tmaster.address = "192.168.1.10";
      network.stack = "cilium";
    };
    extraAppModules = autoModules;
  };
  metallbController = {
    "app.kubernetes.io/component" = "controller";
    "app.kubernetes.io/instance" = "hooked";
    "app.kubernetes.io/name" = "metallb";
  };
  autoPolicies =
    l:
    lib.filter (
      o:
      lib.hasPrefix "nixlab-isolation-webhook-" o.metadata.name
      || lib.hasPrefix "nixlab-isolation-lb-" o.metadata.name
    ) (lib.concatLists (lib.attrValues l.nixidyEnv.config.build._transformedObjects));

  # Who may connect, by app: allowFrom with apps' names and namespaces,
  # calls, and names that are neither.
  namesLab = mkTestLab {
    extraCatalog = ../catalog;
    overrides = {
      nodes.tmaster.address = "192.168.1.10";
      apps.whoami = {
        enable = true;
        # An app's name (its namespace: whoami's own), and a namespace.
        allowFrom = [ "client" ];
        calls = [ "pg" ];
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
                host = null;
              }
              // extra
            );
        in
        {
          imports = [
            # An app in a namespace not named like it.
            (app "client" {
              namespace = "clients";
              calls = [
                "api"
                "pg"
                "neighbour"
              ];
            })
            (app "api" {
              # By app, by namespace.
              allowFrom = [
                "client"
                "monitoring"
              ];
            })
            # Calls into its own namespace: nothing to add.
            (app "neighbour" { namespace = "clients"; })
            (nixlab.database { name = "pg"; })
          ];
        }
      )
    ];
  };
  failedAssertions =
    l: map (a: a.message) (lib.filter (a: !a.assertion) l.nixidyEnv.config.nixidy.assertions);
  unknownLab = mkTestLab {
    overrides.nodes.tmaster.address = "192.168.1.10";
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "lost";
          image = "docker.io/traefik/whoami:v1.11.0";
          port = 80;
          allowFrom = [ "nosuchapp" ];
          calls = [ "nosuchcallee" ];
        }
      )
    ];
  };
  # The edge proxy's raw TCP ports: one to an app's Service, one to a
  # Service the render doesn't have (in another app's namespace).
  edgeLab = mkTestLab {
    overrides = {
      nodes.tmaster.address = "192.168.1.10";
      edge = {
        enable = true;
        tcp = {
          "2222" = "${
            net.serviceHost {
              name = "tcpapp";
              namespace = "tcpapp";
            }
          }:80";
          "9000" = "missing.ghost.svc:9000";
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
                host = null;
              }
              // extra
            );
        in
        {
          imports = [
            (app "tcpapp" { })
            (app "other" { })
            (app "ghost" { })
            (app "routed" { host = "routed.yourdomain.example.com"; })
          ];
        }
      )
    ];
  };
  reportOf =
    l: ns: lib.findFirst (r: r.namespace == ns) null l.nixidyEnv.config.nixlab.isolationReport;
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
    ]) "a catalog app (its image), vpn by default: the VPN's Caddy")
    (is (lets (policy "jellyfin") [
      "gateway-system"
      "status"
    ]) "a catalog app (NixOS image): the gateway, the status page")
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
          tcp."2222" = "${
            net.serviceHost {
              name = "web";
              namespace = "web";
            }
          }:22";
        };
      } { host = null; }) "web") [ ])
      "edge.tcp alone doesn't put the gateway's namespace into an app's policy (the edge proxy's allow is scoped: network-policies-edge)"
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

  # What the render says must get in, allowed automatically, next to the
  # Service it's for (modules/k8s/isolation.nix).
  network-policies-auto = expect "network-policies-auto" [
    (is
      (
        let
          p = renderedIn autoLab "hooked" "NetworkPolicy" "nixlab-isolation-webhook-metallb-webhook-service";
        in
        p != null
        && p.metadata.namespace == "hooked"
        && p.spec.podSelector == { matchLabels = metallbController; }
        && p.spec.policyTypes == [ "Ingress" ]
        &&
          p.spec.ingress == [
            {
              from = [
                { ipBlock.cidr = "192.168.1.0/24"; }
                { ipBlock.cidr = "10.42.0.0/16"; }
              ];
              ports = [
                {
                  port = 9443;
                  protocol = "TCP";
                }
              ];
            }
          ]
      )
      "flannel: a chart's webhook Service lets the nodes (the LAN, and the pod network for their flannel addresses) reach its pods, on its target port only"
    )
    (is (
      (renderedIn autoLab "hooked" "NetworkPolicy" "nixlab-isolation-webhook-frr-k8s-webhook-service")
      .spec.ingress == [
        {
          from = [
            { ipBlock.cidr = "192.168.1.0/24"; }
            { ipBlock.cidr = "10.42.0.0/16"; }
          ];
          ports = [
            {
              port = "webhook";
              protocol = "TCP";
            }
          ];
        }
      ]
    ) "every webhook of the chart, a named target port as named")
    (is
      (
        let
          p =
            renderedIn autoCilium "hooked" "CiliumNetworkPolicy"
              "nixlab-isolation-webhook-metallb-webhook-service";
        in
        p != null
        && p.spec.endpointSelector == { matchLabels = metallbController; }
        &&
          p.spec.ingress == [
            {
              fromEntities = [
                "kube-apiserver"
                "remote-node"
                "host"
              ];
              toPorts = [
                {
                  ports = [
                    {
                      port = "9443";
                      protocol = "TCP";
                    }
                  ];
                }
              ];
            }
          ]
        &&
          renderedIn autoCilium "hooked" "NetworkPolicy" "nixlab-isolation-webhook-metallb-webhook-service"
          == null
      )
      "Cilium: the same as a CiliumNetworkPolicy from the kube-apiserver, remote-node and host entities (an ipBlock doesn't select nodes there)"
    )
    (is
      (
        let
          p = renderedIn autoLab "lbextra" "NetworkPolicy" "nixlab-isolation-lb-cluster";
        in
        p != null
        && p.metadata.namespace == "lbapp"
        && p.spec.podSelector == { matchLabels."app.kubernetes.io/name" = "lbapp"; }
        &&
          p.spec.ingress == [
            {
              from = [ { ipBlock.cidr = "0.0.0.0/0"; } ];
              ports = [
                {
                  port = 5353;
                  protocol = "UDP";
                }
              ];
            }
          ]
      )
      "a LoadBalancer Service (externalTrafficPolicy unset: Cluster), from an application of its own placed in an app's namespace: anyone, on its target ports"
    )
    (is (
      (renderedIn autoLab "lbapp" "NetworkPolicy" "nixlab-isolation-lb-nodeport").spec.ingress == [
        {
          from = [ { ipBlock.cidr = "0.0.0.0/0"; } ];
          ports = [
            {
              port = "http";
              protocol = "TCP";
            }
          ];
        }
      ]
    ) "a NodePort Service with Cluster: the same")
    (is (
      renderedIn autoLab "lbapp" "NetworkPolicy" "nixlab-isolation-lb-local" == null
      && renderedIn autoLab "lbapp" "NetworkPolicy" "nixlab-isolation-lb-internal" == null
    ) "a LoadBalancer with Local (its clients' addresses kept) and a ClusterIP Service get nothing")
    (is (
      (renderedIn autoCilium "lbextra" "CiliumNetworkPolicy" "nixlab-isolation-lb-cluster").spec.ingress
      == [
        {
          fromEntities = [ "all" ];
          toPorts = [
            {
              ports = [
                {
                  port = "5353";
                  protocol = "UDP";
                }
              ];
            }
          ];
        }
      ]
    ) "Cilium: the LoadBalancer's as the all entity")
    (is (lib.all (p: p.metadata.namespace != "hooked-open") (
      autoPolicies autoLab
    )) "nothing in a namespace that isn't isolated (isolation = false)")
    (is
      (
        lib.sort (a: b: a < b) (map (p: p.metadata.name) (autoPolicies autoLab)) == [
          "nixlab-isolation-lb-cluster"
          "nixlab-isolation-lb-nodeport"
          "nixlab-isolation-webhook-frr-k8s-webhook-service"
          "nixlab-isolation-webhook-metallb-webhook-service"
        ]
      )
      "only those (the platform's own webhooks and LoadBalancers, in namespaces nixlab doesn't isolate, get none)"
    )
    (is (
      (reportOf autoLab "hooked").letsIn == [
        "its own pods"
        "the nodes on frr-k8s-webhook-service:webhook (webhook)"
        "the nodes on metallb-webhook-service:9443 (webhook)"
      ]
      &&
        (reportOf autoLab "lbapp").letsIn == [
          "its own pods"
          "anyone on nodeport:http (LoadBalancer/NodePort, Cluster)"
          "anyone on cluster:5353 (LoadBalancer/NodePort, Cluster)"
        ]
      && (reportOf autoLab "hooked-open").letsIn == [ "everyone (isolation = false)" ]
      && !(reportOf autoLab "hooked-open").isolated
    ) "the report (nixlab routes) names them")
  ];

  # allowFrom by app or namespace, calls, and names that are neither.
  network-policies-names = expect "network-policies-names" [
    (is
      (lets (renderedIn namesLab "api" "NetworkPolicy" "nixlab-isolation-api") [
        "clients"
        "monitoring"
      ])
      "allowFrom: an app's name lets its namespace in (client's: clients), a namespace's name still works"
    )
    (is (lets (renderedIn namesLab "whoami" "NetworkPolicy" "nixlab-isolation-whoami") [
      "gateway-system"
      "clients"
    ]) "a catalog app's apps.<name>.allowFrom, by app")
    (is (lets (renderedIn namesLab "pg" "NetworkPolicy" "nixlab-isolation-pg") [
      "clients"
      "whoami"
    ]) "calls: each app that calls it gets in (an own app's, and a catalog app's apps.<name>.calls)")
    (is (lets (renderedIn namesLab "neighbour" "NetworkPolicy" "nixlab-isolation-neighbour") [
    ]) "calling an app in its own namespace adds nothing")
    (is
      (
        renderedIn namesLab "neighbour" "NetworkPolicy" "nixlab-isolation-neighbour"
        == policyIn namesLab "neighbour"
        && renderedIn lab "web" "NetworkPolicy" "nixlab-isolation-web" == policyIn lab "web"
      )
      "with nothing to resolve (no allowFrom, or one naming a namespace that's an app's too), the policy stays as the app rendered it"
    )
    (is (failedAssertions namesLab == [ ]) "known names: no error")
    (is (
      let
        errors = failedAssertions unknownLab;
      in
      lib.length errors == 2
      && lib.hasPrefix "nixlab: lost: allowFrom \"nosuchapp\": neither an app nor a namespace of your lab (apps: " (
        lib.elemAt errors 0
      )
      && lib.hasPrefix "nixlab: lost: calls \"nosuchcallee\": not an app of your lab (apps: " (
        lib.elemAt errors 1
      )
    ) "an unknown name in allowFrom or calls is an error, naming the apps there are")
    (is (
      (reportOf namesLab "clients").apps == [
        "client"
        "neighbour"
      ]
      &&
        (reportOf namesLab "pg").letsIn == [
          "its own pods"
          "app client,neighbour"
          "app whoami"
        ]
      &&
        (reportOf namesLab "api").letsIn == [
          "its own pods"
          "monitoring"
          "app client,neighbour"
        ]
    ) "the report names who gets in, by app")
  ];

  # edge.tcp: the edge proxy (HAProxy, in the gateway's namespace) gets
  # into the Service it forwards to, on that Service's port only, not into
  # every isolated app.
  network-policies-edge = expect "network-policies-edge" [
    (is
      (
        let
          p = renderedIn edgeLab "tcpapp" "NetworkPolicy" "nixlab-isolation-edge-tcpapp";
          svc = renderedIn edgeLab "tcpapp" "Service" "tcpapp";
        in
        p != null
        && p.spec.podSelector == { matchLabels = svc.spec.selector; }
        &&
          p.spec.ingress == [
            {
              from = [ { namespaceSelector.matchLabels."kubernetes.io/metadata.name" = "gateway-system"; } ];
              ports = [
                {
                  port = (lib.head svc.spec.ports).targetPort or 80;
                  protocol = "TCP";
                }
              ];
            }
          ]
      )
      "the app an edge.tcp port forwards to lets the gateway's namespace in, to its Service's pods, on that Service's target port"
    )
    (is (lets (renderedIn edgeLab "tcpapp" "NetworkPolicy"
      "nixlab-isolation-tcpapp"
    ) [ ]) "its own policy doesn't (no route through Traefik)")
    (is
      (
        lets (renderedIn edgeLab "other" "NetworkPolicy" "nixlab-isolation-other") [ ]
        && lib.all (o: !(lib.hasPrefix "nixlab-isolation-edge-" o.metadata.name)) (rendered edgeLab "other")
      )
      "another app without a route: no gateway, edge.tcp or not (before: every isolated app's policy let it in)"
    )
    (is (lets (renderedIn edgeLab "routed" "NetworkPolicy" "nixlab-isolation-routed") [
      "gateway-system"
    ]) "an app Traefik routes: the gateway's namespace, as before")
    (is
      (
        let
          p = renderedIn edgeLab "ghost" "NetworkPolicy" "nixlab-isolation-ghost";
        in
        lib.length p.spec.ingress == 2
        &&
          lib.elemAt p.spec.ingress 1 == {
            from = [ { namespaceSelector.matchLabels."kubernetes.io/metadata.name" = "gateway-system"; } ];
          }
      )
      "a target whose Service isn't in the render: the edge proxy gets into that namespace only (its pods and port unknown)"
    )
    (is (
      lib.elem "the edge proxy on tcpapp:${toString ((lib.head (renderedIn edgeLab "tcpapp" "Service" "tcpapp").spec.ports).targetPort or 80)} (edge.tcp)" (reportOf edgeLab "tcpapp")
      .letsIn
      && lib.elem "the edge proxy (edge.tcp, its Service not in the render)" (reportOf edgeLab "ghost")
      .letsIn
      && (reportOf edgeLab "other").letsIn == [ "its own pods" ]
    ) "the report names the edge proxy where it gets in, only there")
  ];

  # Refused connections in the node's journal (modules/nixos/cluster/
  # isolation-drops.nix): ulogd reads kube-router's NFLOG group 100, with
  # flannel and the policies on; not with Cilium (no NFLOG), nor without
  # policies.
  isolation-drops = expect "isolation-drops" [
    (is (
      let
        u = (master labs.default).services.ulogd;
      in
      u.enable
      && u.settings.log1.group == 100
      &&
        u.settings.global.stack == [
          "log1:NFLOG,base1:BASE,ifi1:IFINDEX,ip2str1:IP2STR,print1:PRINTPKT,sys1:SYSLOG"
        ]
    ) "flannel with network policies: ulogd logs kube-router's refused packets to the journal")
    (is (!(master labs.cilium).services.ulogd.enable) "Cilium: no ulogd (its agent shows drops)")
    (is (
      !(master (mkTestLab {
        overrides.networkPolicies.enable = false;
      })).services.ulogd.enable
    ) "networkPolicies.enable = false: no ulogd")
  ];
}
