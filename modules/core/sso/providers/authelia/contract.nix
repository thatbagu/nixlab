# Authelia (sso.provider = "authelia"), on each runtime (over
# kubernetes.nix's and native.nix's fields): a real identity provider, not
# Dex's zero-click VPN vouching. The same VPN users (wireguardUsers,
# identityOf) sign in with a password of their own (generated, sops) and a
# second factor of their own (TOTP or WebAuthn/passkeys): capabilities,
# below, say so as data instead of nixlab asking whether a provider "is
# Authelia". No admin UI (its configuration is files, like Dex's), standalone
# (not the VPN pod's own, unlike Dex): its own Deployment at auth.<domain>
# (kubernetes.nix), or nixpkgs' services.authelia on its node (native.nix).
# Verified against Authelia v4.39's docs (authelia.com): WebAuthn security
# keys and passwordless passkeys (passkeys, since v4.39), TOTP (mfa), no
# built-in admin UI (configuration is files, per its docs), and nixpkgs'
# services.authelia.instances (native).
{ lib }:

{
  title = "Authelia";
  capabilities = {
    native = true;
    mfa = true;
    passkeys = true;
    adminUi = false;
  };
  # https://auth.<domain>, the same URL Dex's own issuer is (modules/vars/
  # derived/features.nix sso.issuer): switching sso.provider moves nothing.
  issuer = derived: derived.sso.issuer;
  # Its own forward-auth endpoint (authelia.com/configuration/miscellaneous/
  # server-endpoints-authz): apps.<name>.auth (modules/k8s/apps/auth.nix,
  # modules/nixos/native/gateway) read this instead of keeping the generic
  # oauth2-proxy, on whichever runtime is selected.
  forwardAuth =
    derived:
    if derived.kube then
      "http://authelia.authelia.svc.cluster.local/api/authz/forward-auth"
    else
      "http://127.0.0.1:9091/api/authz/forward-auth";
  # Who's signing in: the VPN's own peers (wireguardUsers), the same identity
  # Dex would vouch for (identityOf) - here, with a password and a second
  # factor of their own, instead of vouching by address.
  usersSource = "vpn";
  # Not the VPN pod's own (Dex's niche, kubernetesModule's Dex-shaped
  # consumer, modules/k8s/platform/vpn/): a standalone deployment, picked up
  # generically by its own consumer (modules/k8s/platform/core/sso.nix,
  # modules/nixos/base/node.nix) instead of every provider's name.
  standalone = true;
  # Its Kubernetes deployment, unapplied (a nixidy module, self-gated:
  # kubernetes.nix).
  kubernetesModule = import ./kubernetes.nix;
  # Its native deployment, unapplied (a NixOS module, self-gated:
  # native.nix) - capabilities.native: true, unlike Dex's.
  nativeModule = import ./native.nix;
}
