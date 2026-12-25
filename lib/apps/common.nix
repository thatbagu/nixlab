# What the app helpers share: pod scheduling, routes as their exposure
# says, and what nixlab.app and nixlab.composeApp share natively.
{
  lib,
  vars,
  # The gateway behind one interface (modules/core/gateway), given once
  # (lib/default.nix).
  core,
}:

let
  coreGateway = core.gateway;
in
rec {
  # Kubernetes object, volume and container names (names.nix dnsLabel):
  # a valid one as it is, any other made into one.
  inherit (import ../helpers/names.nix { inherit lib; }) dnsLabel;

  # Settings as environment variables' values: true/false as "true" and
  # "false" (not toString's "1" and ""), a float as JSON writes it (0.5, not
  # "0.500000"), anything else as toString has it; a null one is left out
  # (unset, not empty).
  envValues =
    env:
    lib.mapAttrs (
      _: v:
      if builtins.isBool v then
        lib.boolToString v
      else if builtins.isFloat v then
        builtins.toJSON v
      else
        toString v
    ) (lib.filterAttrs (_: v: v != null) env);

  # Pod affinity that prefers worker nodes (labelled node-role=worker by
  # nixlab), keeping the master free for the control plane. Preferred, not
  # required: pods still run on the master when no worker can take them.
  workerAffinity = {
    nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution = [
      {
        weight = 100;
        preference.matchExpressions = [
          {
            key = "node-role";
            operator = "In";
            values = [ "worker" ];
          }
        ];
      }
    ];
  };

  # A route as its exposure says (vars.nix exposure): annotated with its
  # level; "none" and "vpn" drop it; "lan" lets only the gateway's lan
  # sources in (core/gateway lanSources): with Traefik, through an ipAllowList middleware in the route's
  # namespace (first, before a login); with Cilium's gateway (which has no
  # per-route filter), by attaching it to the lan Gateway, whose address
  # only those ranges reach (modules/k8s/platform/core/gateway.nix).
  # "vpn": the VPN's Caddy serves its hosts instead, proxying to the route's
  # (first) backend Service (modules/k8s/platform/vpn/caddy.nix), to
  # the VPN users of `vpnGroups` (null: all of them).
  # Returns the objects to deploy (the route, its middleware) and the
  # route's entry for the gateway (and the VPN): what core/gateway's
  # Kubernetes side reads, its upstream (the first backend), response
  # headers (the first rule's) and whether it's behind the login.
  # `setting` says where its level is changed, for error messages.
  exposeRoute =
    {
      name,
      namespace,
      exposure,
      route,
      setting ? "${name}: exposure",
      vpnGroups ? null,
    }:
    let
      errors = vars.exposure.errors name exposure ++ vars.exposure.vpnGroupErrors name exposure vpnGroups;
      firstRule = lib.head route.spec.rules;
      backend = lib.head firstRule.backendRefs;
      filters = lib.concatMap (r: r.filters or [ ]) route.spec.rules;
      lan = exposure == "lan";
      cilium = vars.gatewayImplementation == "cilium";
      middlewareName = "nixlab-lan-${name}";
      middleware = {
        apiVersion = "traefik.io/v1alpha1";
        kind = "Middleware";
        metadata = {
          name = middlewareName;
          inherit namespace;
          annotations."argocd.argoproj.io/sync-options" = "SkipDryRunOnMissingResource=true";
        };
        # Traefik sees the client's own address: through the edge proxy by
        # the PROXY protocol, otherwise because the gateway's Service keeps
        # it (externalTrafficPolicy Local, or host ports with k3s'
        # servicelb). The address only: not X-Forwarded-For, which anyone
        # can write.
        spec.ipAllowList.sourceRange = coreGateway.lanSources "kubernetes" vars;
      };
      allowList = {
        type = "ExtensionRef";
        extensionRef = {
          group = "traefik.io";
          kind = "Middleware";
          name = middlewareName;
        };
      };
      spec =
        route.spec
        // lib.optionalAttrs (lan && cilium) {
          parentRefs = map (p: p // { name = vars.gateway.lanName; }) route.spec.parentRefs;
        }
        // lib.optionalAttrs (lan && !cilium) {
          rules = map (r: r // { filters = [ allowList ] ++ (r.filters or [ ]); }) route.spec.rules;
        };
      exposed =
        lib.recursiveUpdate route {
          metadata.annotations.${vars.exposure.annotation} = exposure;
        }
        // {
          inherit spec;
        };
    in
    assert lib.assertMsg (errors == [ ]) (lib.concatStringsSep "\n" errors);
    {
      objects = lib.optionals (vars.exposure.routed exposure) (
        [ exposed ] ++ lib.optional (lan && !cilium) middleware
      );
      gateway.${namespace + "/" + name} = {
        hosts = route.spec.hostnames or [ ];
        inherit exposure setting;
        backend = {
          inherit (backend) name port;
          namespace = backend.namespace or namespace;
        };
        # Its rules as written (before the allow-list), for core/gateway's
        # rules.nix.
        inherit (route.spec) rules;
        responseHeaders = lib.listToAttrs (
          lib.concatMap (f: map (h: lib.nameValuePair h.name h.value) (f.responseHeaderModifier.set or [ ])) (
            lib.filter (f: f.type == "ResponseHeaderModifier") (firstRule.filters or [ ])
          )
        );
        # (nixlab-auth: an app's auth = true; nixlab-admin-login: a platform
        # web UI behind single sign-on, platform/core/web-uis.nix.)
        auth = lib.any (
          f:
          f.type == "ExtensionRef"
          && lib.elem f.extensionRef.name [
            "nixlab-auth"
            "nixlab-admin-login"
          ]
        ) filters;
      }
      // lib.optionalAttrs (exposure == "vpn") { inherit vpnGroups; };
    };

  # An app's HTTPRoute at `host` (null: none) to `backend`, a Service ({
  # name; port; }), with `rules` (by default one, to it), through the
  # gateway's listener for its host, as its exposure says (exposeRoute).
  # nixlab.webApp's, nixlab.chartApp's, native apps' and Grafana's.
  # Returns its level (exposure), whether the gateway routes it (routed),
  # gives it a listener (viaGateway) or the gateway or VPN serves it at all
  # (registered), the objects to deploy, and its nixlab.gateway entry.
  routeFor =
    {
      name,
      namespace,
      host,
      backend,
      rules ? [ { backendRefs = [ backend ]; } ],
      exposure,
      vpnGroups,
      labels ? { },
      setting ? "${name}: exposure",
    }:
    let
      level = vars.exposure.of host exposure;
      routed = host != null && vars.layers.ingress;
      # A vpn app needs no gateway: the VPN serves it.
      registered = host != null && (vars.layers.ingress || level == "vpn");
      exposed = exposeRoute {
        inherit
          name
          namespace
          route
          vpnGroups
          setting
          ;
        exposure = level;
      };
      route = {
        apiVersion = "gateway.networking.k8s.io/v1";
        kind = "HTTPRoute";
        metadata = {
          inherit name namespace;
        }
        // lib.optionalAttrs (labels != { }) { inherit labels; };
        spec = {
          # Its host's HTTPS listener (HTTP without cert-manager).
          parentRefs = [
            {
              inherit (vars.gateway) name namespace;
              sectionName = if vars.layers.certManager then vars.gateway.listener host else "http";
            }
          ];
          hostnames = [ host ];
          inherit rules;
        };
      };
    in
    {
      inherit level routed registered;
      viaGateway = routed && vars.exposure.routed level;
      # Without the gateway there's nothing to serve it.
      objects = lib.optionals routed exposed.objects;
      gateway.exposures = lib.optionalAttrs registered exposed.gateway;
    };

  # nixlab.app's and nixlab.composeApp's checks of where they run (`who`:
  # "nixlab.app <name>"): runtime is one of the two; natively, on a node;
  # stateOn = "nas" natively only.
  runtimeChecks =
    {
      who,
      runtime,
      args,
    }:
    assert lib.assertMsg (lib.elem runtime [
      "kubernetes"
      "native"
    ]) "${who}: runtime is \"kubernetes\" or \"native\", not \"${runtime}\"";
    assert lib.assertMsg (runtime == "kubernetes" || (args.node or null) != null)
      "${who}: native apps need a node: node = \"<hostname>\" (one of your nodes), or runtime = \"kubernetes\"";
    assert lib.assertMsg (
      runtime == "native" || (args.stateOn or "node") == "node"
    ) "${who}: stateOn = \"nas\" is for native apps (runtime = \"native\")";
    true;

  # The settings both handle themselves natively (nativeSettings' own).
  nativeOwn = [
    "name"
    "port"
    "host"
    "namespace"
    "runtime"
    "node"
    "stateOn"
    "env"
    "secretEnv"
    "secrets"
    "syncWave"
    "exposure"
    "vpnGroups"
    "healthcheck"
    # (Who may connect to it on Kubernetes: natively the node's firewall.)
    "allowFrom"
    "calls"
    "isolation"
    # (Behind the login: the gateway's, Traefik's or Caddy's.)
    "auth"
  ];

  # A native app: `entry` in nixlab.nativeApps with its exposure, VPN
  # groups and login (auth), its Secrets and its healthcheck. Stops on the
  # errors of its nativeSettings (`settings`), and on auth = true for a
  # VPN-only app (as nixlab.webApp: the login is the gateway's, in front of
  # lan and public routes).
  nativeApp =
    {
      name,
      namespace,
      host,
      args,
      settings,
      entry,
    }:
    let
      exposure = vars.exposure.of host (args.exposure or null);
      auth = args.auth or false;
    in
    assert lib.assertMsg (settings.errors == [ ]) (lib.concatStringsSep "\n" settings.errors);
    assert lib.assertMsg (!(auth && exposure == "vpn"))
      "nixlab.app ${name}: auth = true doesn't work with exposure = \"vpn\" (the login is the gateway's, in front of lan and public apps): it's reached only by your VPN users already; remove auth, or use \"lan\"/\"public\"";
    {
      nixlab.nativeApps.${name} = entry // {
        inherit exposure auth;
        vpnGroups = args.vpnGroups or null;
      };
      nixlab.appSecrets = lib.mapAttrs (_: keys: { inherit namespace keys; }) (args.secrets or { });
      nixlab.healthchecks = lib.optionalAttrs (args ? healthcheck) { ${name} = args.healthcheck; };
    };
}
