# Fixture for tests/unit/core-dns.nix: a provider folder with only
# contract.nix (no native.nix or kubernetes.nix yet), proving that the
# readDir + pathExists pattern (modules/core/dns/default.nix,
# modules/nixos/base/node.nix, modules/k8s/nixidy.nix) accepts it instead of
# erroring. Never imported; the test only reads this folder's listing, so
# its content doesn't matter.
{ lib }: { }
