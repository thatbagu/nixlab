# Single sign-on's standalone providers (core/sso/'s contract.nix,
# standalone = true: not the VPN pod's own, Dex's niche, modules/k8s/
# platform/vpn/): the selected provider's own Kubernetes deployment, picked
# up by its contract field alone, never by name.
{
  lib,
  vars,
  nixlab,
  ...
}:

let
  provider = nixlab.core.sso.providers.${vars.ssoProvider};
in
{
  imports = lib.optional (vars.features.sso && provider.standalone) provider.kubernetesModule;
}
