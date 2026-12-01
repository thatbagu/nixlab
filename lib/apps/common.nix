# What the app helpers share: pod scheduling, and routes as their exposure
# says.
{ lib, vars }:

{
  # Kubernetes object, volume and container names (names.nix dnsLabel):
  # a valid one as it is, any other made into one.
  inherit (import ../names.nix { inherit lib; }) dnsLabel;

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
  # level; "none" and "vpn" drop it; "lan" lets only exposure.sourceRanges
  # in: with Traefik, through an ipAllowList middleware in the route's
  # namespace (first, before a login); with Cilium's gateway (which has no
  # per-route filter), by attaching it to the lan Gateway, whose address
  # only those ranges reach (modules/k8s/platform/core/gateway.nix).
  # "vpn": the VPN's Caddy serves its hosts instead, proxying to the route's
  # (first) backend Service (modules/k8s/platform/vpn/wireguard.nix), to
  # the VPN users of `vpnGroups` (null: all of them).
  # Returns the objects to deploy (the route, its middleware) and the
  # route's entry for the gateway (and the VPN).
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
      backend = lib.head (lib.head route.spec.rules).backendRefs;
      lan = exposure == "lan";
      cilium = vars.ingressImplementation == "cilium";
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
        spec.ipAllowList.sourceRange = vars.exposure.sourceRanges;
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
      }
      // lib.optionalAttrs (exposure == "vpn") {
        inherit vpnGroups;
        upstream = "http://${backend.name}.${backend.namespace or namespace}.svc.cluster.local:${toString backend.port}";
      };
    };
}
