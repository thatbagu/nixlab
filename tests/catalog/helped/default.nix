# A test-only entry in a directory of its own (catalog/<name>/default.nix),
# its NixOS settings in a helper next to it: the image's tag follows the
# helper too. (_helped-changed: the same entry, its helper changed.)
{
  meta = {
    category = "Testing";
    description = "An entry with a helper file (the tests').";
    homepage = "https://github.com/traefik/whoami";
    health = "/health";
  };
  native = {
    port = 8080;
    nixos = import ./helper.nix;
    # (Its helper sets up whoami's service: its main unit.)
    unit = "whoami";
  };
}
