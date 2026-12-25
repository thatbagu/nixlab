# nixlab's app catalog: popular self-hosted apps, each turned on with one
# line in vars.nix:
#
#   apps.jellyfin.enable = true;
#
# and reached at https://<name>.<domain> through the gateway, with its data
# kept across reboots and backed up, like any app. Each app is a file here,
# <name>.nix (modules/apps/catalog.nix turns it into an app). Your own
# entries have the same format (mkFlake { extraCatalog = ./catalog; }) and
# win over nixlab's of the same name. docs/catalog-entries.md is the guide.
#
# An entry is an attrset, or a function returning one, called with what it
# asks for of { lib, images } (images.<name>: the pinned images, pins/):
#   meta = { category, description, homepage, health (the path that answers
#            when the app is up: the status page and the tests use it),
#            exposure ? "lan", sso ? { redirectPaths }, guide ? (its page in
#            docs/, linked from the catalog's), runtimes ?,
#            title ? (its display name, e.g. "Uptime Kuma"; default the
#            entry's name), icon ? (its name in pins/default.nix icons.names,
#            an icon of homarr-labs/dashboard-icons; default none, its
#            initial instead), tier ("popular": full runtime switching,
#            native + a real Kubernetes side, handover and parity below;
#            "standard": one recommended form - required, yours (extraCatalog)
#            default "standard"; docs/catalog-entries.md, "Catalog tiers") };
#   settings ? { <name> = lib.mkOption { type; default; description; }; }:
#     its own settings, typed, with explicit defaults: apps.<name>.<setting>
#     in vars.nix (checked, and listed in the Settings Reference). Both
#     sides below get them, with their defaults, in `app`.
#   secrets ? { <secret>.<key> = { generate = <bytes>; } or "<value name>"; }:
#     its own secrets (lib/catalog.nix secrets): the Secret <app>-<secret> in
#     its namespace, a file of its own, each key a value named
#     <app>_<secret>_<key> (nixlab secrets get), generated like the
#     platform's (or one you set, by its name). Its NixOS form reads each
#     key's file at app.secretFiles.<secret>.<key> (root's: LoadCredential).
#   volumes ? { <volume> = { size; native ? <path natively>;
#                            kubernetes ? <path on Kubernetes, default native's>;
#                            backup ? true; }; } (or app: { ... }):
#     its data, one description for both sides: what it keeps across
#     reboots and backs up natively, its claims (<app>-<volume>) on
#     Kubernetes, and how the lab carries it when the runtime changes (one
#     restic repository per volume, <namespace>-<app>-<volume>, both sides').
#     backup = false: kept but left out of backups (a database's live files,
#     backed up as its dumps).
#   native = { port, nixos = app: <NixOS settings>, extra ? app: <module>,
#              unit ? "<its main systemd service>" };
#     its NixOS module, as it runs natively. unit: when its module has no
#     service named like the app nor one with its state (what its backup
#     stops, its env goes to, nixlab logs shows: lib/native-state.nix).
#   kubernetes ? app: { image = "<image>"; <nixlab.webApp arguments> }
#              or app: { chart = "<repo>/<chart>" (a pin in charts/) or
#                          { repo; chart; version; chartHash; };
#                        values ? { }; service ? <name>; port ? 80;
#                        secrets ? { }; extraResources ? [ ]; }
#     its real Kubernetes deployment: its official image, or its upstream
#     Helm chart. The platform's part (host, exposure, vpnGroups, auth,
#     health, single sign-on, storage and its backups) is applied by
#     modules/apps/catalog.nix, not repeated here. An image mounts each
#     volume at its Kubernetes path; a chart gets nixlab's claims through
#     its values (claims, in catalog/handover/<name>.nix).
#     Without it, it runs on Kubernetes only if you allow its NixOS image
#     (apps.<name>.nixosImage: its NixOS module under systemd, lib/oci.nix).
#   What its data needs beyond that is in catalog/handover/<name>.nix, only
#   for an app that needs something special (lib/catalog.nix handoverOf):
#   a chart's claims.<volume>, volumes.<volume>.{subPath,owner,exclude},
#   convert (handover.sqlite / handover.postgres: data that isn't the same
#   files both ways), move = { enable = false; reason = "<why>"; }.
#   version ? { follows ? "nixpkgs" | "image"; image ? <name>; package ? <name>;
#               tagPrefix ? ""; tagSuffix ? ""; sources ? { <source> = { owner;
#               repo; tagPrefix ? ""; npm ? false; cargo ? false; nuget ? false; }; };
#               override ? { pkgs, version, sources }: <package>; }:
#     which side's version is the source of truth (lib/catalog.nix): nixpkgs'
#     package (`nix run .#fix` pins the image's tag to it, Renovate doesn't
#     bump it), or the image's tag (the native package overridden to it, fix
#     computing its hashes into pins/lock.json). Its NixOS form gets the
#     package as app.nativePackage pkgs. Optional: an entry without it keeps
#     both sides in step itself (parity still compares them).
#   parity ? { native = config: { ... }; kubernetes = k: { ... }; }: the
#     defaults both sides set, by the same names, from the NixOS config and
#     the Kubernetes arguments (the catalog-parity check compares them; an
#     entry with both a NixOS form and a Kubernetes side must have it).
# where `app` is its settings (vars.nix apps.<name>) with the defaults filled
# in: host, node, runtime, proxies (where its requests come from: the
# gateway's and the VPN's addresses), sso (with single sign-on: issuer,
# clientId, secretFile, caFile; with a Kubernetes side also secretName and
# secretKey, the client secret's Secret), secretFiles (with secrets), plus
# its own.
# It runs as apps.<name>.runtime says: by default "kubernetes" when the lab
# runs k3s, else "native". An entry the platform routes itself (the proxies)
# has `module` instead: a nixidy module, with meta.runtimes = [ "kubernetes" ].
# The platform's apps (Pi-hole, the VPN, ...) aren't here: they have their
# own settings.
# (The entries are loaded by lib/catalog.nix, as yours are: catalog.load.)
{
  lib,
  # modules/apps/handover and modules/interfaces.nix (lib/ no longer
  # reaches into modules/ itself): given by the caller, free to import
  # modules/ directly (nothing in catalog/ or lib/ calls this file today).
  handover,
  interfaces,
}:

(import ../lib { inherit lib handover interfaces; }).catalog.nixlabEntries
