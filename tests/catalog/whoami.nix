# A test-only catalog entry (tests/unit/catalog.nix, through extraCatalog),
# in the full format (catalog/default.nix): a nixlab setting of its own,
# its NixOS form, its Kubernetes side (an image, through nixlab.webApp)
# with the same defaults, where its data is on each side, and the defaults
# both sides must agree on.
{ lib, ... }:

{
  meta = {
    category = "Testing";
    description = "Answers with what it got (the tests' app).";
    homepage = "https://github.com/traefik/whoami";
    health = "/health";
    exposure = "lan";
  };
  # nixlab's setting for it, the same on both sides.
  settings.greeting = lib.mkOption {
    type = lib.types.str;
    default = "nixlab";
    description = "The name it answers with.";
  };
  native = {
    port = 8080;
    nixos = app: {
      systemd.services.whoami.environment = {
        WHOAMI_NAME = app.greeting;
        WHOAMI_PORT_NUMBER = "8080";
      };
    };
    extra =
      _:
      { pkgs, ... }:
      {
        systemd.services.whoami = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            ExecStart = "${pkgs.whoami}/bin/whoami";
            DynamicUser = true;
            StateDirectory = "whoami";
          };
        };
      };
  };
  kubernetes = app: {
    image = "docker.io/traefik/whoami:v1.11.0";
    env = {
      WHOAMI_NAME = app.greeting;
      WHOAMI_PORT_NUMBER = "8080";
    };
  };
  # Its data: /var/lib/whoami natively is /data in its image.
  volumes.data = {
    size = "1Gi";
    native = "/var/lib/whoami";
    kubernetes = "/data";
  };
  # The defaults both sides agree on (the catalog-parity check).
  parity = {
    native = config: {
      inherit (config.systemd.services.whoami.environment) WHOAMI_NAME WHOAMI_PORT_NUMBER;
    };
    kubernetes = k: { inherit (k.args.env) WHOAMI_NAME WHOAMI_PORT_NUMBER; };
  };
}
