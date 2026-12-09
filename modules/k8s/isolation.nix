# Isolation, completed with the whole render. lib/apps/isolation.nix makes
# each app's policy from what the app knows (the gateway, the VPN, the
# status page, monitoring, allowFrom as namespaces); this adds what only the
# whole render knows:
# - allowFrom by app: an app's name lets its namespace in (a namespace's
#   name still works; a name that's neither is an error),
# - calls: an app that names another in `calls` is let in by it (the
#   callee's policy gets the caller's namespace), so a dependency is
#   written once, on the caller,
# - automatic allows, read from every object rendered into an isolated
#   namespace (an app's, a chart's, raw manifests placed there):
#   - a webhook the API server calls (Validating/MutatingWebhookConfiguration,
#     an APIService, a CRD's conversion webhook) at a Service there: the
#     nodes may reach that Service's pods on its target port. The API
#     server runs on the masters, outside any pod: with flannel and
#     kube-router, a pod on the API server's node sees it as the node itself
#     (kube-router lets the local node in anyway), a pod on another node
#     sees the master's flannel.1 address, which is in the pod network
#     (10.42.N.0), so the pod network and the LAN are let in on that port;
#     with Cilium the traffic carries the kube-apiserver, remote-node or
#     host identity, which only a CiliumNetworkPolicy names (an ipBlock
#     doesn't select nodes: policy-cidr-match-mode is off),
#   - a LoadBalancer or NodePort Service with externalTrafficPolicy
#     Cluster (the default): anyone may reach its pods on its target ports.
#     That's what such a Service is: reachable at its address by anyone who
#     reaches the LAN, and its traffic arriving through another node comes
#     with that node's address (SNAT), which no rule can tell from a client.
#     (kube-router can't tell nodes' flannel addresses from pods' either, so
#     pods may connect to those ports directly too; with Cilium, the `all`
#     entity says the same.) externalTrafficPolicy Local keeps the clients'
#     addresses and gets nothing automatically: let its clients in yourself.
#   Each is a policy of its own next to the Service (in the same app),
#   selecting the Service's pods only, on those ports only.
# nixlab.isolationReport sums it up per namespace (nixlab status --offline shows it).
{
  lib,
  config,
  vars,
  ...
}:

let
  on = vars.networkPolicies;
  cilium = vars.networkStack == "cilium";
  entries = config.nixlab.isolation;
  fromNamespace = ns: { namespaceSelector.matchLabels."kubernetes.io/metadata.name" = ns; };
  sorted = lib.sort (a: b: a < b);

  # Every application but nixidy's own (the app of apps, the bootstrap).
  applications = lib.filterAttrs (
    n: _: n != config.nixidy.appOfApps.name && !lib.hasPrefix "__" n
  ) config.applications;
  nsOfApp = lib.mapAttrs (_: a: a.namespace) applications;
  appsIn = ns: sorted (lib.attrNames (lib.filterAttrs (_: n: n == ns) nsOfApp));
  namespaces = lib.unique (
    lib.attrValues nsOfApp
    ++ lib.attrValues vars.namespaces
    ++ [
      "kube-system"
      "default"
    ]
  );

  # An allowFrom entry: the app's namespace, the namespace of that name, or
  # both (a namespace that was meant keeps working).
  resolve =
    n:
    lib.unique (lib.optional (nsOfApp ? ${n}) nsOfApp.${n} ++ lib.optional (lib.elem n namespaces) n);
  unknownAllowFrom = lib.concatLists (
    lib.mapAttrsToList (
      app: e: map (n: "${app}: allowFrom \"${n}\"") (lib.filter (n: resolve n == [ ]) e.allowFrom)
    ) entries
  );
  unknownCalls = lib.concatLists (
    lib.mapAttrsToList (
      app: e: map (n: "${app}: calls \"${n}\"") (lib.filter (n: !(nsOfApp ? ${n})) e.calls)
    ) entries
  );

  # The policy that lets a callee's callers in: the callee's own, else the
  # first app's in its namespace (null: none there, the namespace isn't
  # isolated by nixlab).
  ownerFor =
    callee:
    let
      ns = nsOfApp.${callee};
      inNs = sorted (lib.attrNames (lib.filterAttrs (_: e: e.namespace == ns) entries));
    in
    if entries ? ${callee} && entries.${callee}.namespace == ns then
      callee
    else if inNs == [ ] then
      null
    else
      lib.head inNs;
  calls = lib.filter (c: c.owner != null && c.from != nsOfApp.${c.callee}) (
    lib.concatLists (
      lib.mapAttrsToList (
        caller: e:
        map (callee: {
          inherit caller callee;
          owner = ownerFor callee;
          from = e.namespace;
        }) (lib.filter (n: nsOfApp ? ${n}) e.calls)
      ) entries
    )
  );
  # The namespaces an app's policy lets in beyond its own render.
  extraFrom =
    app:
    lib.unique (
      lib.concatMap resolve entries.${app}.allowFrom
      ++ map (c: c.from) (lib.filter (c: c.owner == app) calls)
    );
  # Its rule's sources, completed: the allowFrom names the app rendered as
  # namespaces that aren't one (an app's name, or unknown) give way to
  # what they resolve to.
  completed =
    app: rule:
    let
      stale = lib.filter (n: !(lib.elem n (resolve n))) entries.${app}.allowFrom;
      kept = lib.filter (f: !(f ? namespaceSelector && lib.elem (nsOfSource f) stale)) (rule.from or [ ]);
      have = lib.concatMap (f: lib.optional (f ? namespaceSelector) (nsOfSource f)) kept;
    in
    kept ++ map fromNamespace (lib.filter (n: !(lib.elem n have)) (extraFrom app));
  nsOfSource = f: f.namespaceSelector.matchLabels."kubernetes.io/metadata.name";
  edgeRule =
    o:
    lib.optional (edgeUnresolved o.metadata.namespace != [ ]) {
      from = [ (fromNamespace vars.namespaces.gateway) ];
    };

  # The app whose isolation policy this object is (null: none).
  ownerOf =
    o:
    let
      app = lib.removePrefix "nixlab-isolation-" o.metadata.name;
    in
    if
      o.kind == "NetworkPolicy"
      && lib.hasPrefix "nixlab-isolation-" o.metadata.name
      && entries ? ${app}
      && entries.${app}.namespace == (o.metadata.namespace or null)
      && entries.${app}.isolation
    then
      app
    else
      null;

  # Namespaces nixlab isolates: an isolated app's, unless an app there has
  # isolation = false (then everyone gets in anyway).
  isolatedNamespaces = lib.subtractLists (map (e: e.namespace) (
    lib.filter (e: !e.isolation) (lib.attrValues entries)
  )) (lib.unique (map (e: e.namespace) (lib.filter (e: e.isolation) (lib.attrValues entries))));
  isolated = ns: lib.elem ns isolatedNamespaces;

  # Every object rendered (nixidy's, before transforms).
  allObjects = lib.concatMap (a: a.objects) (lib.attrValues applications);
  # What the API server calls back, at a Service in an isolated namespace.
  callback = o: s: {
    inherit (s) namespace name;
    port = s.port or 443;
    by = "${o.kind} ${o.metadata.name}";
  };
  callbacks = lib.filter (c: isolated c.namespace) (
    lib.concatMap (
      o:
      if
        lib.elem o.kind [
          "ValidatingWebhookConfiguration"
          "MutatingWebhookConfiguration"
        ]
      then
        map (w: callback o w.clientConfig.service) (
          lib.filter (w: (w.clientConfig.service or null) != null) (o.webhooks or [ ])
        )
      else if o.kind == "APIService" && (o.spec.service or null) != null then
        [ (callback o o.spec.service) ]
      else if
        o.kind == "CustomResourceDefinition"
        && (o.spec.conversion.webhook.clientConfig.service or null) != null
      then
        [ (callback o o.spec.conversion.webhook.clientConfig.service) ]
      else
        [ ]
    ) allObjects
  );

  # The edge proxy's raw TCP ports (edge.tcp), by the Service they forward
  # to: "<service>.<namespace>[.svc[.cluster.local]]:<port>". (An address
  # or a bare name isn't an app's Service: nothing to let in.)
  edgeTargets = lib.filter (t: t != null) (
    lib.mapAttrsToList (
      edgePort: target:
      let
        m = builtins.match "([^:]+):([0-9]+)" target;
        labels = lib.splitString "." (lib.head m);
      in
      if m == null || builtins.match "[0-9.]+" (lib.head m) != null || lib.length labels < 2 then
        null
      else
        {
          inherit edgePort;
          name = lib.head labels;
          namespace = lib.elemAt labels 1;
          port = lib.toInt (lib.elemAt m 1);
        }
    ) (lib.optionalAttrs vars.edge.enable vars.edge.tcp)
  );
  # Those whose Service isn't in the render: the edge proxy gets into its
  # whole namespace (it can't know the pods or their port).
  edgeUnresolved =
    ns:
    lib.filter (
      t:
      t.namespace == ns
      && !(lib.any (
        o: o.kind == "Service" && o.metadata.name == t.name && (o.metadata.namespace or "") == ns
      ) allObjects)
    ) edgeTargets;

  # A Service's automatic allows: [ { kind; ports; why; policy; } ].
  autoOf =
    svc:
    let
      inherit (svc.metadata) name namespace;
      ports = svc.spec.ports or [ ];
      targetsOf = map (p: {
        port = p.targetPort or p.port;
        protocol = p.protocol or "TCP";
      });
      hooks = lib.filter (c: c.namespace == namespace && c.name == name) callbacks;
      hookPorts = lib.unique (targetsOf (lib.filter (p: lib.elem p.port (map (c: c.port) hooks)) ports));
      edged = lib.filter (t: t.namespace == namespace && t.name == name) edgeTargets;
      edgePorts = lib.unique (targetsOf (lib.filter (p: lib.elem p.port (map (t: t.port) edged)) ports));
      type = svc.spec.type or "ClusterIP";
      exposed =
        lib.elem type [
          "LoadBalancer"
          "NodePort"
        ]
        && (svc.spec.externalTrafficPolicy or "Cluster") == "Cluster"
        && ports != [ ];
      selector = svc.spec.selector or { };
      portList = ps: lib.concatMapStringsSep "," (p: toString p.port) ps;
      mk =
        {
          kind,
          ports,
          from,
          # Cilium's form, for sources a NetworkPolicy can't name there
          # (null: the NetworkPolicy on both stacks).
          entities ? null,
          why,
        }:
        let
          policyName = "nixlab-isolation-${kind}-${name}";
          annotations."nixlab.dev/allows" = why;
        in
        {
          inherit kind ports why;
          service = name;
          policy =
            if cilium && entities != null then
              {
                apiVersion = "cilium.io/v2";
                kind = "CiliumNetworkPolicy";
                metadata = {
                  name = policyName;
                  inherit namespace;
                  annotations = annotations // {
                    "argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
                  };
                };
                spec = {
                  endpointSelector = lib.optionalAttrs (selector != { }) { matchLabels = selector; };
                  ingress = [
                    {
                      fromEntities = entities;
                      toPorts = [
                        {
                          ports = map (p: {
                            port = toString p.port;
                            inherit (p) protocol;
                          }) ports;
                        }
                      ];
                    }
                  ];
                };
              }
            else
              {
                apiVersion = "networking.k8s.io/v1";
                kind = "NetworkPolicy";
                metadata = {
                  name = policyName;
                  inherit namespace annotations;
                };
                spec = {
                  podSelector = lib.optionalAttrs (selector != { }) { matchLabels = selector; };
                  policyTypes = [ "Ingress" ];
                  ingress = [
                    {
                      inherit from;
                      inherit ports;
                    }
                  ];
                };
              };
        };
    in
    lib.optional (hookPorts != [ ]) (mk {
      kind = "webhook";
      ports = hookPorts;
      from = map (cidr: { ipBlock = { inherit cidr; }; }) (
        lib.unique [
          vars.lan.subnet
          vars.gateway.podCidr
        ]
      );
      entities = [
        "kube-apiserver"
        "remote-node"
        "host"
      ];
      why = "the nodes, to ${name} on ${portList hookPorts}: the API server calls it (${
        lib.concatStringsSep ", " (lib.unique (map (c: c.by) hooks))
      })";
    })
    ++ lib.optional exposed (mk {
      kind = "lb";
      ports = targetsOf ports;
      from = [ { ipBlock.cidr = "0.0.0.0/0"; } ];
      entities = [ "all" ];
      why = "anyone, to ${name} on ${portList (targetsOf ports)}: a ${type} Service with externalTrafficPolicy Cluster (reachable at its address, its clients' addresses replaced by a node's)";
    })
    # (HAProxy is a pod in the gateway's namespace: a NetworkPolicy names it
    # on both stacks.)
    ++ lib.optional (edgePorts != [ ]) (mk {
      kind = "edge";
      ports = edgePorts;
      from = [ (fromNamespace vars.namespaces.gateway) ];
      why = "the edge proxy (${vars.namespaces.gateway}), to ${name} on ${portList edgePorts}: edge.tcp ${
        lib.concatMapStringsSep ", " (t: t.edgePort) edged
      } forwards to it";
    });
  autoFor = o: if o.kind == "Service" && isolated (o.metadata.namespace or "") then autoOf o else [ ];

  # Per namespace with an app of nixlab's: who gets in.
  label =
    ns:
    if ns == vars.namespaces.gateway then
      "gateway"
    else if ns == vars.namespaces.wireguard then
      "VPN"
    else if ns == vars.namespaces.statusPage then
      "status page"
    else if ns == vars.namespaces.monitoring then
      "monitoring"
    else
      let
        apps = appsIn ns;
      in
      if apps == [ ] then "namespace ${ns}" else "app ${lib.concatStringsSep "," apps}";
  policyOfApp =
    app: suffix: kind:
    lib.findFirst (o: o.kind == kind && o.metadata.name == "nixlab-isolation-${app}${suffix}") null (
      applications.${app}.objects or [ ]
    );
  report = map (
    ns:
    let
      apps = sorted (lib.attrNames (lib.filterAttrs (_: e: e.namespace == ns) entries));
      own = lib.filter (a: entries.${a}.isolation) apps;
      fromPolicies = lib.unique (
        lib.concatMap (
          a:
          let
            p = policyOfApp a "" "NetworkPolicy";
          in
          lib.optionals (p != null) (
            map nsOfSource (lib.filter (f: f ? namespaceSelector) (completed a (lib.head p.spec.ingress)))
          )
        ) own
      );
      ciliumGateway = lib.any (a: policyOfApp a "-gateway" "CiliumNetworkPolicy" != null) own;
      auto = lib.concatMap autoFor (
        lib.filter (o: o.kind == "Service" && (o.metadata.namespace or "") == ns) allObjects
      );
    in
    {
      namespace = ns;
      inherit apps;
      isolated = isolated ns;
      letsIn =
        if !(isolated ns) then
          [ "everyone (isolation = false)" ]
        else
          [ "its own pods" ]
          ++ lib.optional ciliumGateway "gateway"
          ++ lib.optional (
            edgeUnresolved ns != [ ]
          ) "the edge proxy (edge.tcp, its Service not in the render)"
          ++ lib.unique (map label fromPolicies)
          ++ map (
            a:
            if a.kind == "webhook" then
              "the nodes on ${a.service}:${lib.concatMapStringsSep "," (p: toString p.port) a.ports} (webhook)"
            else if a.kind == "edge" then
              "the edge proxy on ${a.service}:${
                lib.concatMapStringsSep "," (p: toString p.port) a.ports
              } (edge.tcp)"
            else
              "anyone on ${a.service}:${
                lib.concatMapStringsSep "," (p: toString p.port) a.ports
              } (LoadBalancer/NodePort, Cluster)"
          ) auto;
    }
  ) (sorted (lib.unique (map (e: e.namespace) (lib.attrValues entries))));
in
{
  options.nixlab.isolation = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          namespace = lib.mkOption { type = lib.types.str; };
          isolation = lib.mkOption { type = lib.types.bool; };
          allowFrom = lib.mkOption { type = lib.types.listOf lib.types.str; };
          calls = lib.mkOption { type = lib.types.listOf lib.types.str; };
        };
      }
    );
    default = { };
    description = "Per app isolated by nixlab (lib/apps/isolation.nix): its namespace, whether it's isolated, allowFrom and calls, completed here.";
  };

  options.nixlab.isolationReport = lib.mkOption {
    type = lib.types.listOf lib.types.attrs;
    readOnly = true;
    default = report;
    description = "Per namespace with an app of nixlab's: its apps, whether it's isolated and who gets in (nixlab status --offline).";
  };

  config = lib.mkIf on {
    nixidy.assertions = [
      {
        assertion = unknownAllowFrom == [ ];
        message = "nixlab: ${lib.concatStringsSep "; " unknownAllowFrom}: neither an app nor a namespace of your lab (apps: ${lib.concatStringsSep ", " (sorted (lib.attrNames nsOfApp))}): fix the name, or remove it";
      }
      {
        assertion = unknownCalls == [ ];
        message = "nixlab: ${lib.concatStringsSep "; " unknownCalls}: not an app of your lab (apps: ${lib.concatStringsSep ", " (sorted (lib.attrNames nsOfApp))}): fix the name, or remove it";
      }
    ];

    # allowFrom by app, and the callers.
    nixidy.objectTransforms.nixlab-isolation-sources = {
      match = o: ownerOf o != null;
      update =
        o:
        let
          rule = lib.head o.spec.ingress;
          from = completed (ownerOf o) rule;
        in
        lib.optionalAttrs (from != rule.from || edgeRule o != [ ]) {
          spec.ingress = [ (rule // { inherit from; }) ] ++ lib.tail o.spec.ingress ++ edgeRule o;
        };
    };

    # The automatic allows, next to their Service.
    nixidy.objectTransforms.nixlab-isolation-auto = {
      match = o: autoFor o != [ ];
      replace = o: [ o ] ++ map (a: a.policy) (autoFor o);
    };
  };
}
