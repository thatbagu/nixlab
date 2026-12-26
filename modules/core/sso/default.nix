# Single sign-on behind one interface (sso.*): the core services' pattern
# (docs/architecture.md, "Core services behind one interface"), with one
# axis so far:
#   provider    which identity provider (sso.provider), each in
#               providers/<provider>/:
#     authelia  Authelia (the default, providers/authelia/): the same VPN
#               users, signing in with a password of their own and a
#               second factor (TOTP or WebAuthn/passkeys); standalone (not
#               the VPN pod's own), on Kubernetes or natively (nixpkgs'
#               services.authelia)
#     dex       Dex (providers/dex/): the VPN pod's own OIDC provider,
#               automatic login over the VPN (its authproxy connector
#               vouches for a VPN user by address); no runtime of its own
#               outside Kubernetes, no admin UI, no MFA or passkeys
# Every provider is a folder here (providers/<provider>/), its contract.nix
# the interface below, its native.nix (if it has one) and a standalone
# one's kubernetes.nix this file's own topLevelModules (modules of nixlab's
# top-level evaluation, below): no hand list to keep in sync with
# providers/. A new provider needs its
# contract.nix (the fields below), its kubernetes.nix (and, once one needs
# it, its native.nix: capabilities.native = true) and the sso.provider value
# (modules/vars/options.nix reads providers' names, not a hand-written enum).
#
# What the rest of nixlab asks of a provider, instead of asking which one
# it is (a test checks every provider gives the whole interface):
#   title         what it's called in messages
#   tier          "core" (sso.provider's default; exactly one) or
#                 "standard" (docs/catalog-entries.md, "Core provider tiers").
#                 New providers default to "standard"
#   capabilities  what it can do, as data: every key in `capabilities`
#                 below, true or false (native: a non-Kubernetes
#                 deployment exists; mfa, passkeys: its own; adminUi: a
#                 web UI to manage it)
#   issuer        derived -> its OIDC issuer URL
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
#                 generically by topLevelModules below instead of every
#                 provider's name; false only for the VPN pod's own (Dex),
#                 read instead by its one consumer (modules/k8s/platform/
#                 vpn/)
#   kubernetesModule
#                 its Kubernetes deployment, unapplied: standalone, a
#                 module of the top-level evaluation (nixlab.modules.
#                 nixidy.sso, self-gated, like a DNS provider's
#                 kubernetes.nix); not standalone, the function
#                 providers/dex/kubernetes.nix is, for its one consumer
#                 (modules/k8s/platform/vpn/default.nix, which gives it the
#                 VPN's values, its clients and its secrets)
#   nativeModule  its native deployment, unapplied: a module of the
#                 top-level evaluation (nixlab.modules.nixos.sso,
#                 self-gated, like a DNS provider's native.nix), or null
#                 without capabilities.native
#   requires      derived -> what sso.enable needs on (modules/vars/
#                 derived/assertions.nix: layer names, as `need` checks
#                 them), the provider's own: Dex is the VPN pod's own,
#                 behind its certificate (vpn, certManager); Authelia
#                 needs neither (its users are data, its own TLS - the
#                 native gateway's, or optional on Kubernetes)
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
  # The whole SSO aspect as modules of nixlab's top-level evaluation
  # (modules/top-level.nix; docs/architecture-direction.md, step F): its
  # settings (options.nix: nixlab.modules.vars.sso), then every provider's
  # NixOS module (native.nix, self-gated: nixlab.modules.nixos.sso; Dex has
  # none, capabilities.native = false), then every standalone provider's
  # nixidy module (kubernetes.nix, self-gated: nixlab.modules.nixidy.sso),
  # providers/'s own lexical order. A provider that isn't standalone
  # (Dex's) has no nixidy module of its own: its kubernetes.nix is a
  # function its one consumer (modules/k8s/platform/vpn/) calls directly,
  # with its own arguments (its contract's kubernetesModule). Nothing else
  # imports these files: node.nix, nixidy.nix and modules/vars/options.nix
  # each import their class's collected modules, whichever features they
  # come from.
  topLevelModules =
    let
      filesNamed =
        file: names:
        lib.concatMap (
          p:
          lib.optional (builtins.pathExists (./providers + "/${p}/${file}")) (./providers + "/${p}/${file}")
        ) names;
      names = lib.attrNames providers;
    in
    [ ./options.nix ]
    ++ filesNamed "native.nix" names
    ++ filesNamed "kubernetes.nix" (lib.filter (p: providers.${p}.standalone) names);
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
    "tier"
    "capabilities"
    "issuer"
    "forwardAuth"
    "usersSource"
    "standalone"
    "kubernetesModule"
    "nativeModule"
    "requires"
  ];
  # Every provider declares every one of these (a test checks it).
  capabilities = [
    "native"
    "mfa"
    "passkeys"
    "adminUi"
  ];

  docs = {
    summary = "Single sign-on (OIDC) at https://auth.<domain>: Authelia (a password and a second factor of your own, on Kubernetes or natively) or Dex (zero-click, over the VPN).";
    switch = {
      kind = "downtime";
      how = "turning kubernetes.enable off disables Dex (it's Kubernetes only); Authelia moves to its node at the next deploy. Sign in to protected apps another way first (apps.<name>.auth, a public identity provider) before you do.";
      test = null;
    };
    provider = {
      setting = "sso.provider";
      summary = "Which identity provider runs single sign-on: Authelia (the default, its own login, MFA and passkeys, also native) or Dex (zero-click over the VPN; docs/sso.md).";
      switch = {
        kind = "config-only";
        how = "change sso.provider and deploy: the new provider takes over auth.<domain>, with the same OIDC clients; nothing is moved (each keeps its own users and sessions).";
        test = null;
      };
    };
  };

  selected = derived: providers.${derived.ssoProvider};
}
