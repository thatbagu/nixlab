# Dex (sso.provider = "dex", the default): the VPN pod's own OIDC
# provider (kubernetes.nix), reachable only through Caddy, which vouches
# for a VPN user by address (its authproxy connector) instead of a
# password. No admin UI (its config is static YAML), no MFA or passkeys of
# its own, and no runtime outside Kubernetes (it lives in the VPN pod):
# capabilities, below, say so as data instead of nixlab asking whether a
# provider "is Dex".
{ lib }:

{
  title = "Dex";
  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix). No dedicated Dex icon in homarr-labs/
  # dashboard-icons: "kubernetes" stands in (Dex is Kubernetes only).
  description = "Zero-click single sign-on over the VPN: vouches for a connected VPN user by address, no password of its own.";
  homepage = "https://dexidp.io/";
  icon = "kubernetes";
  capabilities = {
    native = false;
    mfa = false;
    passkeys = false;
    adminUi = false;
  };
  # https://auth.<domain>, the same URL Dex's own config
  # (kubernetes.nix dexConfig) is built from - the same for every client
  # (its id, ignored): modules/vars/derived/features.nix sso.issuer calls
  # this, by the selected provider, for a provider whose issuer differs per
  # client (Kanidm's).
  issuer = derived: _clientId: "https://${derived.sso.host}";
  # No forward-auth endpoint of its own: apps.<name>.auth (modules/k8s/
  # apps/auth.nix) keeps the generic oauth2-proxy, a client of a public
  # provider, in front of those apps instead.
  forwardAuth = _: _: null;
  # Who's signing in: the VPN's own peers (wireguardUsers), vouched for by
  # address (core/vpn/'s Caddy; kubernetes.nix's caddyfile).
  usersSource = "vpn";
  # The VPN pod's own (not a standalone deployment: its kubernetesModule is
  # Dex-shaped, read only by its one consumer, modules/k8s/platform/vpn/).
  standalone = false;
  # Its Kubernetes deployment, unapplied (kubernetes.nix's own args: vars,
  # vpn, clients, dexSecrets, images).
  kubernetesModule = import ./kubernetes.nix;
  # No runtime outside Kubernetes (capabilities.native: false above).
  nativeModule = null;
  # sso.enable needs these on (modules/vars/derived/assertions.nix): Dex is
  # the VPN pod's own (vpn.enable), reachable only through Caddy's
  # certificate (certManager.enable; caddy.nix's sso-tls).
  requires = _: [
    "vpn"
    "certManager"
  ];
  # No native deployment at all (above): nothing for the generic native
  # oauth2-proxy to wait on.
  nativeProvisioningUnit = _: null;
}
