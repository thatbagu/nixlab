# The demo's throwaway-key guard, shared by demo/flake.nix (sh nixlab.sh
# try) and tools/install/demo-image.nix (the downloadable demo image): its
# age key and secrets (demo/README.md) are a public, throwaway fixture --
# fine for a lab on its own domain, talking only to a local git repository
# and S3, never for a real one. Refuse to build rather than carry that key
# somewhere it could matter.
{ vars }:

let
  # QEMU usermode networking's NAT gateway (the host, from the VM) and the
  # demo's own loopback addresses it also answers on; the CI VM test's own
  # network (tests/vm/try-demo.nix) and the downloadable image's own
  # loopback alias (tools/install/demo-image.nix) count too.
  localHosts = [
    "10.0.2.2"
    "127.0.0.1"
    "localhost"
    "192.168.1.1"
    "192.168.1.2"
  ];
  gitMatch = builtins.match "https?://([^/:]+).*" vars.gitRepository;
  gitHost = if gitMatch == null then "" else builtins.head gitMatch;
  refuse =
    why:
    throw "demo: ${why} This demo's age key and secrets (demo/README.md) are a public fixture, never for a real lab: start one with `sh nixlab.sh new` instead.";
in
if vars.domain != "nixlab.test" then
  refuse "vars.nix domain is \"${vars.domain}\", not this demo's own (\"nixlab.test\")."
else if !(builtins.elem gitHost localHosts) then
  refuse "vars.nix gitRepository (\"${vars.gitRepository}\") isn't one of this demo's local addresses."
else
  vars
