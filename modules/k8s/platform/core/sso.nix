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
in
{
  imports = lib.optional (
    vars.kube && vars.features.sso && provider.standalone
  ) provider.kubernetesModule;
}
