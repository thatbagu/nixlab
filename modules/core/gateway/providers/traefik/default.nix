# Traefik as the Gateway API's implementation (ingress.implementation =
# "traefik"): its own Helm release, serving the Gateway (built by the
# dispatcher, modules/k8s/platform/core/gateway.nix) and the Gateway API's
# install, plus the edge proxy's NetworkPolicy when it's in front. A plain
# function (not a module: see the dispatcher's own header on why), merged
# into the dispatcher's config with Cilium's own (../cilium) by
# lib.mkMerge.
{
  lib,
  config,
  charts,
  vars,
  nixlab,
  gw,
  namespace,
  cilium,
  ports,
  lanRoutes,
  gateway,
  gatewayApiInstall,
  httpsRedirect,
  lanAssertions,
  shared,
}:

let
  traefikImage = nixlab.imageParts nixlab.images.traefik;
  # The network stack (fixed LB address, k8s/backends/network/).
  lb = nixlab.network.lbService {
    ip = vars.ipPools.nginxExternal;
    sharingKey = "gateway-svc";
  };
  # k3s' servicelb masquerades clients to its own pod's address: on one
  # machine Traefik takes ports 80 and 443 on the node itself (host ports,
  # which keep the client's address) instead of a LoadBalancer Service.
  hostPorts = vars.gateway.serviceLb && vars.single && !vars.edge.enable;

  traefikValues = {
    # Pinned to a digest so the image can't change without a commit
    # (pins/default.nix).
    image = {
      inherit (traefikImage) registry repository tag;
    };
    deployment.replicas = 1;
    # No version checks or usage reports.
    global = {
      checkNewVersion = false;
      sendAnonymousUsage = false;
    };
    # Gateway API is the way in; nixlab defines the Gateway itself.
    providers.kubernetesGateway = {
      enabled = true;
      # Report nginxIp in the Gateway's status, so external-dns publishes an
      # address LAN clients reach (also behind the edge proxy).
      statusAddress = {
        ip = vars.ipPools.nginxExternal;
        service.enabled = false;
      };
    };
    gateway.enabled = false;
    gatewayClass = {
      enabled = true;
      name = "traefik";
    };
    # Plain Ingress objects keep working (class "traefik", the default).
    providers.kubernetesIngress = {
      enabled = true;
      ingressEndpoint.ip = vars.ipPools.nginxExternal;
      publishedService.enabled = false;
    };
    ingressClass = {
      enabled = true;
      isDefaultClass = true;
      name = "traefik";
    };
    # Only for nixlab's middlewares: the login's (apps with auth = true) and
    # the lan apps' allow-lists.
    providers.kubernetesCRD = {
      enabled = config.nixlab.auth.apps != { } || lanRoutes != [ ];
      allowCrossNamespace = false;
    };

    ports =
      lib.mapAttrs (
        name: port:
        {
          inherit port;
          exposedPort = if name == "web" then 80 else 443;
        }
        // lib.optionalAttrs hostPorts {
          hostPort = if name == "web" then 80 else 443;
        }
        // lib.optionalAttrs vars.edge.enable {
          # The edge proxy passes each client's real address; only it may.
          proxyProtocol.trustedIPs = [ gw.podCidr ];
        }
      ) ports
      // {
        # Not exposed: the dashboard/metrics entry point.
        traefik.expose.default = false;
      };

    service =
      if vars.edge.enable then
        {
          # Behind the edge proxy (edge.nix), which owns nginxIp.
          spec.type = "ClusterIP";
        }
      else if hostPorts then
        {
          # On the node's ports themselves (hostPorts above).
          spec.type = "ClusterIP";
        }
      else
        {
          spec = {
            type = "LoadBalancer";
            inherit (lb) loadBalancerIP;
            # Local keeps the client's source IP (no SNAT to a node IP).
            externalTrafficPolicy = "Local";
          };
          inherit (lb) annotations;
        };

    resources = {
      requests = {
        cpu = "100m";
        memory = "128Mi";
      };
      limits.memory = "512Mi";
    };
  }
  // lib.optionalAttrs hostPorts {
    # A new pod can't take the node's ports while the old one holds them:
    # replace it instead of starting the new one first.
    updateStrategy = {
      type = "RollingUpdate";
      rollingUpdate = {
        maxUnavailable = 1;
        maxSurge = 0;
      };
    };
  };

  # Behind the edge proxy, Traefik's listeners trust the PROXY protocol (the
  # client's address) from the pod network: only HAProxy may connect to them,
  # or any pod could claim any address. Its own entry point (8080: probes,
  # ping) and metrics stay open. (Enforced by k3s' network policy controller
  # with flannel, by Cilium with Cilium.)
  edgeOnly = {
    apiVersion = "networking.k8s.io/v1";
    kind = "NetworkPolicy";
    metadata = {
      name = "traefik-from-edge-only";
      inherit namespace;
    };
    spec = {
      podSelector.matchLabels."app.kubernetes.io/name" = "traefik";
      policyTypes = [ "Ingress" ];
      ingress = [
        {
          from = [ { podSelector.matchLabels.app = "haproxy"; } ];
          ports = map (port: {
            protocol = "TCP";
            inherit port;
          }) (lib.attrValues ports);
        }
        {
          ports =
            map
              (port: {
                protocol = "TCP";
                inherit port;
              })
              [
                8080
                9100
              ];
        }
      ];
    };
  };
in
{
  applications.traefik = lib.mkIf (vars.layers.ingress && !cilium) {
    inherit namespace;
    syncWave = 1;
    # The Gateway API's CRDs are too big for client-side apply's annotation.
    syncPolicy.syncOptions.serverSideApply = true;
    assertions = lanAssertions;
    helm.releases.traefik = {
      chart = charts.traefik.traefik;
      values = traefikValues;
    };
    yamls = [
      gatewayApiInstall
    ]
    ++ map builtins.toJSON (
      [ gateway ] ++ lib.optional shared.redirect httpsRedirect ++ lib.optional vars.edge.enable edgeOnly
    );
  };
}
