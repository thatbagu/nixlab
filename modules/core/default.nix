# Every core service behind one interface (docs/architecture.md, "Core
# services behind one interface"), together: dns/, gateway/, monitoring/,
# sso/, status/, vpn/. Each is a plain `{ lib }: { docs; implementations; for; ... }`,
# not part of the render's module system. Loaded once (lib/build/mk-nixlab.nix,
# as `nixlab.core`) instead of each caller importing its own copy.
{ lib }:

{
  dns = import ./dns { inherit lib; };
  gateway = import ./gateway { inherit lib; };
  monitoring = import ./monitoring { inherit lib; };
  sso = import ./sso { inherit lib; };
  status = import ./status { inherit lib; };
  vpn = import ./vpn { inherit lib; };
}
