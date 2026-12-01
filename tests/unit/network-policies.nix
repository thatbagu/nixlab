# Apps are isolated from each other (lib/apps/isolation.nix): every app's
# namespace denies ingress but from its own pods, the gateway, the VPN (vpn
# apps), the status page, monitoring and allowFrom; Cilium's gateway gets a
# CiliumNetworkPolicy; the opt-outs.
{
  baseVars,
  expect,
  is,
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
in
{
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
