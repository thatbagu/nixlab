# Single sign-on's standalone providers (core/sso/'s contract.nix,
# standalone = true: not the VPN pod's own, Dex's niche, modules/k8s/
# platform/vpn/): the selected provider's own Kubernetes deployment, picked
# up by its contract field alone, never by name. vars.features.sso is on
# natively too (a provider with capabilities.native, Authelia's: modules/
# vars/derived/platform.nix), so this Kubernetes side still needs its own
# `&& vars.kube` (the same gate every other platform service with both
# sides uses, e.g. modules/k8s/platform/core/app-backups.nix) - without
# it, Authelia's Deployment would still render with Kubernetes off.
{
  lib,
  vars,
  nixlab,
  ...
}:

let
  provider = nixlab.core.sso.providers.${vars.ssoProvider};
  on = vars.kube && vars.features.sso && provider.standalone;
  # Apps' server-side calls (discovery, exchanging a code) reach auth.
  # <domain> from inside the cluster too, never the browser's address:
  # providers/dex/kubernetes.nix's own rewrite (to its VPN pod's own
  # Service, never a route through the gateway: Dex is VPN-only) covers
  # Dex, never read here (standalone = false, picked up by modules/k8s/
  # platform/vpn/ instead). A standalone provider's own Service (its
  # contract's own `service`, Kanidm's, Authelia's) answers plain HTTP
  # on its own port, not 443 (nixlab.webApp's own Service), so this
  # rewrites to the gateway's own Service instead: the same route (its
  # HTTPRoute, its certificate) a browser's own request already takes,
  # just from inside the cluster - only with Traefik (apps.<name>.auth's
  # own hard requirement too, modules/k8s/apps/auth.nix), until there's
  # a Cilium equivalent to read this from generically.
  viaGateway = on && vars.layers.ingress && vars.gatewayImplementation == "traefik";
in
{
  imports = lib.optional on provider.kubernetesModule;

  config.applications.sso-coredns = lib.mkIf viaGateway {
    namespace = "kube-system";
    yamls = [
      (builtins.toJSON {
        apiVersion = "v1";
        kind = "ConfigMap";
        metadata = {
          name = "coredns-custom";
          namespace = "kube-system";
        };
        data."nixlab-sso.override" = "rewrite name exact ${vars.sso.host} ${
          nixlab.net.serviceHost {
            name = "traefik";
            namespace = vars.namespaces.gateway;
          }
        } answer auto";
      })
    ];
  };
}
