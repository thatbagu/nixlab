# A catalog entry of your own (docs: Writing a catalog entry): an app turned
# on like nixlab's, apps.<name>.enable = true in vars.nix. Rename this file
# to <name>.nix to use it (files starting with "_" are skipped); one with
# the name of one of nixlab's entries replaces it.
{
  meta = {
    category = "Testing";
    description = "Answers with what it got.";
    homepage = "https://github.com/traefik/whoami";
    health = "/health";
  };
  # Natively: its NixOS settings (`app`: host, node, ... with defaults).
  native = {
    port = 8080;
    state."/var/lib/whoami" = "1Gi";
    nixos = _: {
      systemd.services.whoami.environment.WHOAMI_PORT_NUMBER = "8080";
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
  # On Kubernetes: its official image (nixlab.webApp arguments); nixlab adds
  # the route, exposure, health check, volumes and backups.
  kubernetes = _: {
    image = "docker.io/traefik/whoami:v1.11.0";
    env.WHOAMI_PORT_NUMBER = "8080";
  };
  # Where its data is on Kubernetes.
  stateMap."/var/lib/whoami" = "/data";
}
