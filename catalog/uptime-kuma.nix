{
  meta = {
    category = "Monitoring";
    description = "Watch your sites and services, with notifications when one goes down.";
    homepage = "https://github.com/louislam/uptime-kuma";
    health = "/";
    exposure = "lan";
  };
  # Its data. (Named as its volume was before volumes had names: its claim
  # and backups keep theirs.)
  volumes.var-lib-uptime-kuma = {
    size = "2Gi";
    native = "/var/lib/uptime-kuma";
  };
  native = {
    port = 3001;
    nixos = app: {
      services.uptime-kuma = {
        enable = true;
        # The gateway may be on another node (the firewall still keeps the
        # port to it).
        settings = {
          HOST = "0.0.0.0";
          PORT = "3001";
        };
      };
    };
    # On Kubernetes, its NixOS image can't give it a DynamicUser (that needs
    # a mount namespace: lib/oci.nix): a user of its own there. (Natively it
    # stays as nixpkgs has it, its state in /var/lib/private.)
    extra =
      app:
      { lib, ... }:
      lib.mkIf ((app.runtime or null) == "kubernetes") {
        users.users.uptime-kuma = {
          isSystemUser = true;
          group = "uptime-kuma";
        };
        users.groups.uptime-kuma = { };
        systemd.services.uptime-kuma.serviceConfig = {
          DynamicUser = lib.mkForce false;
          User = "uptime-kuma";
          Group = "uptime-kuma";
        };
      };
  };
}
