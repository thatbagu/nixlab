# Single sign-on behind one interface (sso.*): the core services' pattern
# (docs/architecture.md, "Core services behind one interface"), with one
# axis so far:
#   provider    which identity provider (sso.provider), each in
#               providers/<provider>/:
#     dex       Dex (the default, providers/dex/): the VPN pod's own OIDC
#               provider, automatic login over the VPN (its authproxy
#               connector vouches for a VPN user by address); no runtime of
#               its own outside Kubernetes, no admin UI, no MFA or passkeys
#     authelia  Authelia (providers/authelia/): the same VPN users, signing
#               in with a password of their own and a second factor (TOTP
#               or WebAuthn/passkeys); standalone (not the VPN pod's own),
#               on Kubernetes or natively (nixpkgs' services.authelia)
#     kanidm    Kanidm (providers/kanidm/): the same VPN users, with a
#               generated password and an optional passkey or TOTP of
#               their own; standalone, on Kubernetes or natively
#               (nixpkgs' services.kanidm). Its own issuer is per client
#               (https://<host>/oauth2/openid/<client_id>), unlike Dex's
#               and Authelia's single one; it never accepts a secret
#               nixlab generates (no admin-set password or client secret,
#               by its own design), so every client here is public (PKCE,
#               no secret, docs/sso.md)
# Every provider is a folder here (providers/<provider>/), its contract.nix
# the interface below, its native.nix (if it has one) this file's own
# nixosModules (modules/nixos/base/node.nix imports it in one line): no
# hand list to keep in sync with providers/. A new provider needs its
# contract.nix (the fields below), its kubernetes.nix (and, once one needs
# it, its native.nix: capabilities.native = true) and the sso.provider value
# (modules/vars/options.nix reads providers' names, not a hand-written enum).
#
# What the rest of nixlab asks of a provider, instead of asking which one
# it is (a test checks every provider gives the whole interface):
#   title         what it's called in messages
#   capabilities  what it can do, as data: every key in `capabilities`
#                 below, true or false (native: a non-Kubernetes
#                 deployment exists; mfa, passkeys: its own; adminUi: a
#                 web UI to manage it)
#   issuer        derived -> clientId -> its OIDC issuer URL for that
#                 client: the same URL for every client (Dex's, Authelia's,
#                 ignoring clientId) or one per client (Kanidm's own issuer
#                 is https://<host>/oauth2/openid/<client_id>)
#   forwardAuth   derived -> net (nixlab.net, its caller's own: this
#                 contract loads before nixlab is built) -> its
#                 forward-auth endpoint for apps.<name>.auth (modules/k8s/
#                 apps/auth.nix, modules/core/gateway/caddy), or null:
#                 that stays the generic oauth2-proxy, a client of a
#                 public provider, when a provider has none (Dex)
#   usersSource   where it gets who's signing in ("vpn": the VPN's own
#                 peers, by identityOf - vouched for by address (Dex), or
#                 with a password and a second factor of their own
#                 (Authelia): usersSource alone doesn't say which)
#   standalone    its own Deployment/NixOS service (true), picked up
#                 generically by modules/k8s/platform/core/sso.nix and
#                 modules/nixos/base/node.nix instead of every provider's
#                 name; false only for the VPN pod's own (Dex), read
#                 instead by its one consumer (modules/k8s/platform/vpn/)
#   kubernetesModule
#                 its Kubernetes deployment, unapplied: standalone, a
#                 nixidy module (self-gated, like a DNS provider's
#                 kubernetes.nix); not standalone, the function
#                 providers/dex/kubernetes.nix is, for its one consumer
#                 (modules/k8s/platform/vpn/default.nix, which gives it the
#                 VPN's values, its clients and its secrets)
#   nativeModule  its native deployment, unapplied: a NixOS module
#                 (self-gated, like a DNS provider's native.nix), or null
#                 without capabilities.native
#   requires      derived -> what sso.enable needs on (modules/vars/
#                 derived/assertions.nix: layer names, as `need` checks
#                 them), the provider's own: Dex is the VPN pod's own,
#                 behind its certificate (vpn, certManager); Authelia
#                 needs neither (its users are data, its own TLS - the
#                 native gateway's, or optional on Kubernetes)
#   nativeProvisioningUnit
#                 derived -> its native.nix's own provisioning systemd
#                 unit, or null: the generic native oauth2-proxy
#                 (modules/core/gateway/caddy, apps.<name>.auth without a
#                 forward-auth endpoint of its own) waits on it before its
#                 own first start, when it isn't null. Only a provider
#                 whose OIDC discovery depends on a client already
#                 existing there needs one (Kanidm's per-client issuer,
#                 unlike Dex's and Authelia's single one: discovering
#                 /oauth2/openid/<client_id>/.well-known/openid-
#                 configuration 404s until that client is provisioned) -
#                 null for Dex and Authelia, whose issuer never depends on
#                 a client's own existence.
#
# OIDC clients (who an app is, to the provider) are never a provider's own
# business: every catalog entry with `meta.sso` and the platform's own web
# UIs (modules/k8s/platform/core/web-uis.nix) register through
# nixlab.sso.clients (modules/k8s/platform/vpn/default.nix), the data
# every provider's kubernetesModule reads the same way (Dex's own
# staticClients, Authelia's identity_providers.oidc.clients).
{ lib }:

rec {
  providers = lib.genAttrs (lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./providers)
  )) (p: import (./providers + "/${p}/contract.nix") { inherit lib; });
  # Every provider's own NixOS module (native.nix, self-gated: Authelia's -
  # Dex has none, capabilities.native = false), providers/'s own lexical
  # order: modules/nixos/base/node.nix needs one line to import it, instead
  # of re-deriving this same providers/ listing itself (docs/architecture-
  # direction.md, "One folder per feature"). No kubernetesModules here
  # (unlike core/dns/): a standalone provider's kubernetes.nix is picked up
  # by contract field alone (modules/k8s/platform/core/sso.nix, the
  # selected provider's own, never every provider's at once), and Dex's
  # isn't a self-gated nixidy module at all - its one consumer
  # (modules/k8s/platform/vpn/) calls it directly, with its own arguments.
  nixosModules = lib.concatMap (
    p:
    lib.optional (builtins.pathExists (./providers + "/${p}/native.nix")) (
      ./providers + "/${p}/native.nix"
    )
  ) (lib.attrNames providers);
  # Every client in nixlab.sso.clients is nixlab's own (above): either your
  # own sso.clients, a catalog app it generated the client for, or a
  # platform web UI's login - never a third party asking a user to approve
  # access to their account. So nobody is shown a consent/approval screen
  # for any of them: each provider maps this once, true today, to its own
  # setting (Dex's oauth2.skipApprovalScreen; Authelia's per-client
  # consent_mode) instead of a provider-name special case here or a literal
  # in providers/<p>/kubernetes.nix.
  clientsAreFirstParty = true;
  # No runtime axis yet (sso.provider alone picks the implementation).
  implementations = providers;
  interface = [
    "title"
    "capabilities"
    "issuer"
    "forwardAuth"
    "usersSource"
    "standalone"
    "kubernetesModule"
    "nativeModule"
    "requires"
    "nativeProvisioningUnit"
  ];
  # Every provider declares every one of these (a test checks it).
  capabilities = [
    "native"
    "mfa"
    "passkeys"
    "adminUi"
  ];

  docs = {
    summary = "Single sign-on (OIDC) at https://auth.<domain>: Dex (zero-click, over the VPN), Authelia or Kanidm (a password and a second factor of your own, on Kubernetes or natively).";
    switch = {
      kind = "downtime";
      how = "turning kubernetes.enable off disables Dex (it's Kubernetes only); Authelia and Kanidm move to their node at the next deploy. Sign in to protected apps another way first (apps.<name>.auth, a public identity provider) before you do.";
      test = null;
    };
    provider = {
      setting = "sso.provider";
      summary = "Which identity provider runs single sign-on: Dex (the default, zero-click over the VPN), Authelia or Kanidm (your own login, MFA and passkeys, also native; docs/sso.md).";
      switch = {
        kind = "config-only";
        how = "change sso.provider and deploy: the new provider takes over auth.<domain>, with the same OIDC clients; nothing is moved (each keeps its own users and sessions).";
        test = null;
      };
    };
  };

  selected = derived: providers.${derived.ssoProvider};
}
