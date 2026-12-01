# Apps are isolated from each other (networkPolicies.enable): every app's
# namespace gets a NetworkPolicy that selects all its pods and lets in only
# - its own namespace's pods (the app, its database, sidecars, a chart's
#   other components, its backup movers),
# - the gateway's namespace, for an app the gateway routes (Traefik) or
#   with edge.tcp ports (the edge proxy forwards those to services),
# - Cilium's gateway: its Envoy isn't a pod; its traffic carries Cilium's
#   reserved `ingress` identity, which a NetworkPolicy can't name, so a
#   CiliumNetworkPolicy lets that entity in (fromEntities: ingress),
# - the VPN's namespace, for a vpn app (its Caddy proxies to the app),
# - the status page's, for an app with a route (Gatus checks its Service),
# - monitoring's (Prometheus scrapes what a chart or you monitor),
# - the namespaces in allowFrom (another app's: its name).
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
  fromNamespace = ns: { namespaceSelector.matchLabels."kubernetes.io/metadata.name" = ns; };
in
{
  name,
  namespace,
  # common.routeFor's result (null: no route): who reaches it from outside.
  routing ? null,
  isolation ? true,
  allowFrom ? [ ],
  # Monitoring may scrape it (not for a database).
  scraped ? true,
}:
let
  routes = routing != null && routing.routes != { };
  viaGateway = routing != null && routing.gateway.hosts != [ ];
  cilium = vars.ingressImplementation == "cilium";
  namespaces = lib.unique (
    lib.optional (
      (viaGateway && !cilium) || (vars.edge.enable && vars.edge.tcp != { })
    ) vars.namespaces.gateway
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
assert lib.assertMsg (builtins.isList allowFrom && lib.all builtins.isString allowFrom)
  "nixlab app ${name}: allowFrom is a list of namespaces (another app's: its name), e.g. [ \"homepage\" ]";
lib.optionals vars.networkPolicies (
  [ policy ] ++ lib.optional (isolation && viaGateway && cilium) ciliumGateway
)
