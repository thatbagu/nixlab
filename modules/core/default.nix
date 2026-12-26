# Every core service behind one interface (docs/architecture.md, "Core
# services behind one interface"), together: dns/, gateway/, monitoring/,
# sso/, status/, vpn/. Each is a plain `{ lib }: { docs; implementations; for; ... }`,
# not part of the render's module system. Loaded once (lib/build/mk-nixlab.nix,
# as `nixlab.core`) instead of each caller importing its own copy.
#
# gitops and network aren't core services (docs/architecture.md calls them
# the Kubernetes backends instead: no native runtime, alternatives within
# Kubernetes only), but they're the same shape (their own folder, own
# options.nix, nixosModules/kubernetesModules: docs/architecture-direction.md,
# "One folder per feature"), and nixlab.core is the one place every aspect's
# enum (dns.provider, sso.provider, gitops.engine, network.stack) and
# every assertion across aspects reads its implementations from, instead of
# the second loader (modules/interfaces.nix, only ever read for docs).
{ lib }:

{
  dns = import ./dns { inherit lib; };
  gateway = import ./gateway { inherit lib; };
  gitops = import ../k8s/backends/gitops { inherit lib; };
  monitoring = import ./monitoring { inherit lib; };
  network = import ../k8s/backends/network { inherit lib; };
  sso = import ./sso { inherit lib; };
  status = import ./status { inherit lib; };
  vpn = import ./vpn { inherit lib; };
}
