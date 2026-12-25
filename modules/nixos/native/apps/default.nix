# Native apps (nixlab.app runtime = "native", modules/k8s/native-apps.nix),
# on the node they're assigned to:
# - the app itself: its NixOS module, or its image under Podman (a systemd
#   unit), its port on the node, its data under /var/lib/nixlab/<app>;
# - its data kept across reboots (the root is wiped at boot) and, with
#   per-app backups on, restic into the same S3 target as Kubernetes apps'
#   volumes, in the same repositories: one per volume, named after it
#   (<repo>/<namespace>-<app>-<volume>, as its claim on Kubernetes). The app
#   stops while it's backed
#   up. Data on the NAS (stateOn = "nas") isn't: the NAS's snapshots keep it;
# - the runtime switch's node side (modules/apps/handover): for an app running
#   here, its takeover before it starts; for an app now on Kubernetes whose
#   native side is here (its node, or the NAS node), its retire step, while
#   its data is still here;
# - its Secrets: sops-nix reads the same secrets/k8s/ files the cluster gets.
# The gateway reaches it over the pod network, which the nodes trust, or
# from another node's address: the port is opened to the nodes only, not
# your LAN. (A container's published port is forwarded by Podman before the
# firewall's input rules see it: a forward rule below keeps it to the lab's
# own machines.)
#
# Split by concern into the sibling files below, but kept as ONE NixOS
# module (this one): each sibling is a plain function (not a module import)
# that returns a config attrset, merged here with lib.mkMerge, the same way
# this module's own mkMerge list worked before the split. That matters:
# list/`lines`-typed options such as networking.firewall.extraInputRules or
# environment.systemPackages, which other modules (e.g.
# modules/nixos/native/{gateway,vpn,monitoring}) also define, concatenate
# in the module system's import-graph order, not in textual order. Using
# `imports` for the split would turn each sibling into its own graph node,
# moving them (as a group) relative to those other modules and changing
# that concatenation order, even though nothing here changed semantically.
# Keeping this module whole (no `imports`) keeps its position in that graph
# exactly as before. (Native apps' own NixOS modules are added by mkNixlab:
# modulesFor.) routes.nix's own extraInputRules now also wraps its text in
# `lib.mkOrder config.nixlab.order.native` (lib/helpers/order.nix, given as
# a config option: lib/build/mk-nixlab.nix), same as gateway/vpn/monitoring's:
# explicit, so this comment's "import-graph order" can't silently change if
# a later refactor moves this module.
args@{
  lib,
  # Not used directly here: common.nix (every sibling below, through its own
  # `args`) still needs it for nativeState, nodes, handover and cron, so
  # this file must still receive and forward it.
  nixlab,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

{
  config = lib.mkMerge [
    (import ./assertions.nix args)
    (import ./containers.nix args)
    (import ./routes.nix args)
    (import ./volumes.nix args)
    (import ./secrets.nix args)
    (import ./monitoring.nix args)
    (import ./backups.nix args)
    (import ./handover.nix args)
  ];
}
