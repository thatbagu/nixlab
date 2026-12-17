# nixlab's own Prometheus alerts (on top of kube-prometheus-stack's standard
# Kubernetes and node alerts), by area, next to this file (plain data, so
# promtool tests it as is: tests/promtool/):
#   rules-disks.nix         every node's disks (SMART included)
#   rules-backups.nix       Longhorn's backups, per-app backups, the
#                           master's backup maintenance and etcd snapshots
#   rules-storage.nix       Longhorn's volumes and disks, its gated updates
#   rules-certificates.nix  cert-manager's certificates
#   rules-gitops.nix        the GitOps controller in use (Argo CD or Flux)
#   rules-upgrades.nix      every node's nightly upgrade, its gated rollout
#   rules-native-apps.nix   apps running natively as NixOS services
#   rules-handover.nix      the runtime switch (Kubernetes <-> native)
# This file only puts their groups together, in this order: which runtime
# loads which group is `runtimesOf` in core/monitoring/default.nix.
{
  groups =
    (import ./rules-disks.nix).groups
    ++ (import ./rules-backups.nix).groups
    ++ (import ./rules-storage.nix).groups
    ++ (import ./rules-certificates.nix).groups
    ++ (import ./rules-gitops.nix).groups
    ++ (import ./rules-upgrades.nix).groups
    ++ (import ./rules-native-apps.nix).groups
    ++ (import ./rules-handover.nix).groups;
}
