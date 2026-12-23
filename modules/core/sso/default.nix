# Single sign-on behind one interface (sso.*): the core services' pattern
# (docs/architecture.md, "Core services behind one interface"), with one
# axis so far:
#   provider  which identity provider (sso.provider), each in
#             providers/<provider>/:
#     dex     Dex (the default, providers/dex/): the VPN pod's own OIDC
#             provider, automatic login over the VPN (its authproxy
#             connector vouches for a VPN user by address); no runtime of
#             its own outside Kubernetes
# A new provider is a folder in providers/ with its contract.nix (the
# fields below) and its kubernetes.nix (and, once one needs it, its
# native.nix: capabilities.native = true), the sso.provider value
# (modules/vars/options.nix).
#
# What the rest of nixlab asks of a provider, instead of asking which one
# it is (a test checks every provider gives the whole interface):
#   title         what it's called in messages
#   capabilities  what it can do, as data: every key in `capabilities`
#                 below, true or false (native: a non-Kubernetes
#                 deployment exists; mfa, passkeys: its own; adminUi: a
#                 web UI to manage it)
#   issuer        derived -> its OIDC issuer URL
#   forwardAuth   derived -> its forward-auth endpoint for apps.<name>.auth
#                 (modules/k8s/apps/auth.nix), or null: that stays the
#                 generic oauth2-proxy, a client of a public provider,
#                 when a provider has none (Dex)
#   usersSource   where it gets who's signing in ("vpn": the VPN's own
#                 peers, vouched for by address)
#   kubernetesModule
#                 its Kubernetes deployment, unapplied: the function
#                 providers/<provider>/kubernetes.nix is (its own args:
#                 today's consumer, modules/k8s/platform/vpn/default.nix,
#                 gives it the VPN's values, its clients and its secrets)
#
# OIDC clients (who an app is, to the provider) are never a provider's own
# business: every catalog entry with `meta.sso` and the platform's own web
# UIs (modules/k8s/platform/core/web-uis.nix) register through
# nixlab.sso.clients (modules/k8s/platform/vpn/default.nix), the data
# every provider's kubernetesModule is given and reads the same way (Dex's
# own staticClients).
{ lib }:

rec {
  providers = {
    dex = import ./providers/dex/contract.nix { inherit lib; };
  };
  # No runtime axis yet (sso.provider alone picks the implementation).
  implementations = providers;
  interface = [
    "title"
    "capabilities"
    "issuer"
    "forwardAuth"
    "usersSource"
    "kubernetesModule"
  ];
  # Every provider declares every one of these (a test checks it).
  capabilities = [
    "native"
    "mfa"
    "passkeys"
    "adminUi"
  ];

  docs = {
    summary = "Single sign-on (OIDC) at https://auth.<domain>: Dex today, with automatic login over the VPN.";
    switch = {
      kind = "downtime";
      how = "turning kubernetes.enable off disables single sign-on: it's Kubernetes only. Sign in to protected apps another way first (apps.<name>.auth, a public identity provider) before you do.";
      test = null;
    };
    provider = {
      setting = "sso.provider";
      summary = "Which identity provider runs single sign-on: Dex (the default) today; more are planned (docs/sso.md).";
      switch = {
        kind = "config-only";
        how = "change sso.provider and deploy; only \"dex\" exists today, so there's nothing yet to move.";
        test = null;
      };
    };
  };

  selected = derived: providers.${derived.ssoProvider};
}
