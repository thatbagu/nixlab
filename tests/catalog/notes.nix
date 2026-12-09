# A test-only catalog entry from a Helm chart with a NixOS form too (the
# runtime switch's generic test: tests/vm/handover-chart.nix): its chart
# (_charts/notes, local) mounts the claim nixlab gives it, in a directory of
# its (subPath), and what it needs beyond the defaults is in
# handover/notes.nix (the claim's value, the subPath, a conversion).

{
  meta = {
    category = "Testing";
    description = "Keeps notes (the runtime switch's test app, from a chart).";
    homepage = "https://github.com/traefik/whoami";
    health = "/health";
  };
  volumes.data = {
    size = "1Gi";
    native = "/var/lib/notes";
    kubernetes = "/data";
  };
  native = {
    port = 8081;
    nixos = _: {
      systemd.services.notes.environment.WHOAMI_PORT_NUMBER = "8081";
    };
    extra =
      _:
      { pkgs, ... }:
      {
        systemd.services.notes = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            ExecStart = "${pkgs.whoami}/bin/whoami";
            DynamicUser = true;
            StateDirectory = "notes";
          };
        };
      };
  };
  kubernetes = _: {
    chart = ./_charts/notes;
    values.persistence.subPath = "app";
    service = "notes";
    port = 80;
  };
  # (Both sides run whoami: the test is about its data.)
  parity = {
    native = config: {
      serves = baseNameOf (toString config.systemd.services.notes.serviceConfig.ExecStart);
    };
    kubernetes = _: { serves = "whoami"; };
  };
}
