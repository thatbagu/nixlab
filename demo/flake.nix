{
  description = "nixlab's demo lab (sh nixlab.sh try)";

  # Rewritten by tools/install/try.nix, in the writable copy it makes of
  # this directory, to the nixlab source `try` is already built from (no
  # second download): a real homelab repo instead has
  # github:nixlab-sh/nixlab/vX.Y.Z here (see template/flake.nix).
  inputs.nixlab.url = "NIXLAB_TRY_SELF_PATH";

  outputs =
    { nixlab, ... }:
    # README.md: age-key.txt and secrets.yaml here are a public, throwaway
    # fixture (the same one tests/vm uses) -- fine for this demo, on its own
    # domain and NAT-local git repository, never for a real one. The guard
    # (demo/guard.nix, shared with the downloadable demo image:
    # tools/install/demo-image.nix) refuses to build rather than carry that
    # key somewhere it could matter: a reused demo/ can edit apps and
    # runtimes (the tour), but not domain or gitRepository into something
    # real.
    nixlab.lib.mkFlake {
      src = ./.;
      vars = import ./guard.nix { vars = import ./vars.nix; };
    };
}
