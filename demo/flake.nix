{
  description = "nixlab's demo lab (sh nixlab.sh try)";

  # Rewritten by tools/install/try.nix, in the writable copy it makes of
  # this directory, to the nixlab source `try` is already built from (no
  # second download): a real homelab repo instead has
  # github:nixlab-sh/nixlab/vX.Y.Z here (see template/flake.nix).
  inputs.nixlab.url = "NIXLAB_TRY_SELF_PATH";

  outputs =
    { nixlab, ... }:
    let
      # README.md: age-key.txt and secrets.yaml here are a public,
      # throwaway fixture (the same one tests/vm uses) -- fine for this
      # demo, on its own domain and NAT-local git repository, never for a
      # real one. Refuse to build rather than carry that key somewhere it
      # could matter: a reused demo/ can edit apps and runtimes (the
      # tour), but not domain or gitRepository into something real.
      vars = import ./vars.nix;
      localHosts = [
        "10.0.2.2" # QEMU usermode networking's NAT gateway: the host, from the VM
        "127.0.0.1"
        "localhost"
        "192.168.1.1"
        "192.168.1.2" # the CI VM test's own network (tests/vm/try-demo.nix)
      ];
      gitMatch = builtins.match "https?://([^/:]+).*" vars.gitRepository;
      gitHost = if gitMatch == null then "" else builtins.head gitMatch;
      refuse =
        why:
        throw "demo/flake.nix: ${why} This demo's age key and secrets (demo/README.md) are a public fixture, never for a real lab: start one with `sh nixlab.sh new` instead.";
    in
    if vars.domain != "nixlab.test" then
      refuse "vars.nix domain is \"${vars.domain}\", not this demo's own (\"nixlab.test\")."
    else if !(builtins.elem gitHost localHosts) then
      refuse "vars.nix gitRepository (\"${vars.gitRepository}\") isn't one of this demo's local addresses."
    else
      nixlab.lib.mkFlake { src = ./.; };
}
