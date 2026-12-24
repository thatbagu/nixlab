{
  description = "nixlab's demo lab (sh nixlab.sh try)";

  # Rewritten by tools/install/try.nix, in the writable copy it makes of
  # this directory, to the nixlab source `try` is already built from (no
  # second download): a real homelab repo instead has
  # github:thatbagu/nixlab/vX.Y.Z here (see template/flake.nix).
  inputs.nixlab.url = "NIXLAB_TRY_SELF_PATH";

  outputs = { nixlab, ... }: nixlab.lib.mkFlake { src = ./.; };
}
