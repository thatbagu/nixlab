# Apps are isolated from each other (networkPolicies.enable): every app's
# namespace gets a NetworkPolicy that selects all its pods and lets in only
# - its own namespace's pods (the app, its database, sidecars, a chart's
#   other components, its backup movers),
# - the gateway's namespace, for an app the gateway routes (Traefik),
# - the edge proxy (HAProxy, in the gateway's namespace), into an edge.tcp
#   target, on its Service's port only,
# - Cilium's gateway: its Envoy isn't a pod; its traffic carries Cilium's
#   reserved `ingress` identity, which a NetworkPolicy can't name, so a
#   CiliumNetworkPolicy lets that entity in (fromEntities: ingress),
# - the VPN's namespace, for a vpn app (its Caddy proxies to the app),
# - the status page's, for an app with a route (Gatus checks its Service),
# - monitoring's (Prometheus scrapes what a chart or you monitor),
# - allowFrom: apps (their namespace) or namespaces,
# - the apps that name it in their `calls` (their namespace),
# - automatically, what the render says must reach it: the nodes, for a
#   webhook the API server calls, and anyone, for a LoadBalancer or
#   NodePort Service with externalTrafficPolicy Cluster.
# The edge proxy's and the last three need the whole render (other apps' namespaces, every
# object): modules/k8s/isolation.nix completes the policies there. Here:
# the policy with what one app knows, and the app's entry for that module.
# Policies add up: each app in a namespace renders its own, so the namespace
# lets in what any of them allows (the namespace is the unit of isolation).
# Ingress only: egress stays open (DNS, the internet, S3, single sign-on).
# The kubelet's probes come from the node itself, which both network stacks
# let through whatever the policies say (kube-router: its "from local node"
# rule; Cilium: allow-localhost, on by default).
# isolation = false: a policy that lets everyone in, so the namespace stays
# open even next to an isolated app.
{ lib, vars }:

let
  # apps.<name>.isolation, when null: shared with modules/apps/catalog.nix
  # and catalog/_apps-page.nix (lib/apps/common-defaults.nix), so this
  # function's own default can never disagree with what the page says it
  # resolves to.
  commonDefaults = import ./common-defaults.nix;
  fromNamespace = ns: { namespaceSelector.matchLabels."kubernetes.io/metadata.name" = ns; };
  # Its entry in nixlab.isolation (modules/k8s/isolation.nix).
  entry =
    {
      name,
      namespace,
      isolation ? commonDefaults.isolation,
      allowFrom ? [ ],
      calls ? [ ],
    }:
    assert lib.assertMsg (
      builtins.isList calls && lib.all builtins.isString calls
    ) "nixlab app ${name}: calls is a list of the apps it connects to, e.g. [ \"postgres\" ]";
    lib.optionalAttrs vars.networkPolicies {
      ${name} = {
        inherit
          namespace
          isolation
          allowFrom
          calls
          ;
      };
    };
in
{
  inherit entry;
  policies =
    {
      name,
      namespace,
      # common.routeFor's result (null: no route): who reaches it from outside.
      routing ? null,
      isolation ? commonDefaults.isolation,
      allowFrom ? [ ],
      # Monitoring may scrape it (not for a database).
      scraped ? true,
    }:
    let
      routes = routing != null && routing.registered;
      viaGateway = routing != null && routing.viaGateway;
      cilium = vars.gatewayImplementation == "cilium";
      namespaces = lib.unique (
        # (The edge proxy, there too, gets into an edge.tcp target on its
        # Service's port only: modules/k8s/isolation.nix.)
        lib.optional (viaGateway && !cilium) vars.namespaces.gateway
        ++ lib.optional (routes && routing.level == "vpn") vars.namespaces.wireguard
        ++ lib.optional (routes && vars.features.statusPage) vars.namespaces.statusPage
        ++ lib.optional (scraped && vars.monitoring.enable) vars.namespaces.monitoring
        ++ allowFrom
      );
      policyName = "nixlab-isolation-${name}";
      policy = {
        apiVersion = "networking.k8s.io/v1";
        kind = "NetworkPolicy";
        metadata = {
          name = policyName;
          inherit namespace;
        };
        spec = {
          podSelector = { };
          policyTypes = [ "Ingress" ];
          ingress =
            if isolation then
              [ { from = [ { podSelector = { }; } ] ++ map fromNamespace namespaces; } ]
            else
              [ { } ];
        };
      };
      ciliumGateway = {
        apiVersion = "cilium.io/v2";
        kind = "CiliumNetworkPolicy";
        metadata = {
          name = "${policyName}-gateway";
          inherit namespace;
          annotations."argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
        };
        spec = {
          endpointSelector = { };
          ingress = [ { fromEntities = [ "ingress" ]; } ];
        };
      };
    in
    assert lib.assertMsg (
      builtins.isList allowFrom && lib.all builtins.isString allowFrom
    ) "nixlab app ${name}: allowFrom is a list of apps or namespaces, e.g. [ \"homepage\" ]";
    lib.optionals vars.networkPolicies (
      [ policy ] ++ lib.optional (isolation && viaGateway && cilium) ciliumGateway
    );
}
