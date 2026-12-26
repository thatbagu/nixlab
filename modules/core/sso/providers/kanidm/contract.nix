# Kanidm (sso.provider = "kanidm"): the same VPN users (wireguardUsers,
# usersSource "vpn") as Authelia's, each with a generated password
# (recovered into Kanidm with its own `kanidmd recover-account`, never a
# value Kanidm is asked to accept over its API - verified against its
# docs, below) and an optional passkey (WebAuthn) or TOTP of their own,
# registered from its own self-service portal. Standalone (not the VPN
# pod's own, Dex's niche): its own Deployment (kubernetes.nix) or nixpkgs'
# services.kanidm on its node (native.nix) - capabilities.native: true.
#
# Verified against Kanidm's docs (kanidm.github.io/kanidm) and nixpkgs'
# services.kanidm module: WebAuthn/FIDO2 passkeys and TOTP (both its own,
# like Authelia's), PKCE required for every public client (never
# disabled: kanidm.github.io/kanidm/stable/integrations/oauth2.html), a
# consent prompt by default (every client here is first-party, so every
# provider skips it: core/sso/default.nix clientsAreFirstParty - disabled
# the same way Dex's and Authelia's are, kubernetes.nix/native.nix), a
# self-service WebUI but no admin one (its README: "a WebUI for user
# self-service", administration is its CLI/API, unlike Dex's and
# Authelia's files - the same capabilities.adminUi: false). Kanidm never
# accepts an admin-supplied secret: no CLI or API sets a person's password
# or an OAuth2 client's own (only `show-basic-secret` reads the one it
# generated itself), so every client here is public (PKCE, no secret) -
# nixlab's own clients may ask for a generated one (sso.clients isn't
# told which provider is selected), but Kanidm never reads it back
# (docs/sso.md, Limits).
{ lib }:

let
  # Its own service, defined once (modules/vars/derived/platform.nix
  # namespaces, like Authelia's): its name and namespace, and the port its
  # own HTTPS listener answers on (kubernetes.nix's container, native.nix's
  # server.settings.bindaddress) - Kanidm refuses plain HTTP, unlike Dex's
  # and Authelia's backends, so both runtimes give it a certificate of its
  # own (kubernetes.nix: cert-manager's; native.nix: a self-generated one,
  # like the lab's own CA) instead of the gateway's terminating it for them.
  service = derived: {
    name = "kanidm";
    namespace = derived.namespaces.kanidm;
    port = 8443;
  };
in
{
  title = "Kanidm";
  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix).
  description = "Your own generated password, plus a passkey or TOTP as a credential of its own (not only a second factor), on Kubernetes or natively.";
  homepage = "https://kanidm.com/";
  # homarr-labs/dashboard-icons' svg/kanidm.svg (pins/default.nix icons).
  icon = "kanidm";
  inherit service;
  capabilities = {
    native = true;
    mfa = true;
    passkeys = true;
    adminUi = false;
  };
  # https://<host>/oauth2/openid/<client_id>: Kanidm's own issuer is per
  # client, unlike Dex's and Authelia's single one (kanidm.github.io/kanidm/
  # stable/integrations/oauth2.html). modules/vars/derived/features.nix's
  # sso.issuer calls this, by the selected provider, with the client's id.
  issuer = derived: clientId: "https://${derived.sso.host}/oauth2/openid/${clientId}";
  # No forward-auth endpoint of its own (unlike Authelia's): apps.<name>.auth
  # keeps the generic oauth2-proxy, a client of Kanidm, the same as Dex's.
  forwardAuth = _: _: null;
  # Who's signing in: the VPN's own peers (wireguardUsers), the same
  # identity Dex would vouch for (identityOf) - here, with a generated
  # password and an optional second factor of their own.
  usersSource = "vpn";
  # Not the VPN pod's own: a standalone deployment, picked up generically by
  # modules/k8s/platform/core/sso.nix and modules/nixos/base/node.nix,
  # instead of every provider's name.
  standalone = true;
  kubernetesModule = import ./kubernetes.nix;
  nativeModule = import ./native.nix;
  # sso.enable needs none of these (modules/vars/derived/assertions.nix):
  # like Authelia's, its users are data and its TLS is its own (cert-
  # manager's on Kubernetes, self-generated natively), never a hard
  # requirement.
  requires = _: [ ];
  # kanidm-provision.service (native.nix): the generic native oauth2-proxy
  # (modules/core/gateway/caddy, Kanidm has no forward-auth of its own)
  # waits on it before its first start - its own OIDC client (apps.<name>.
  # auth's login) doesn't exist at Kanidm's per-client issuer
  # (/oauth2/openid/<client_id>) until this unit provisions it, and
  # discovery there 404s until it does.
  nativeProvisioningUnit = _: "kanidm-provision.service";
}
