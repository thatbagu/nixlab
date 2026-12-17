{
  lib,
  userVars,
  ...
}:

let
  vars = userVars;
in
{
  # The journal held ~240 MB of RAM on a busy node: cap it (in RAM and on
  # disk). Old logs go first.
  services.journald.extraConfig = ''
    RuntimeMaxUse=64M
    SystemMaxUse=1G
  '';

  # Disk health (SMART) for monitoring. Alerts: nixlab.disks in
  # core/monitoring/rules.nix.
  services.prometheus.exporters.smartctl = lib.mkIf vars.monitoring.enable {
    enable = true;
    openFirewall = false;
  };
  i18n.defaultLocale = "en_US.UTF-8";
  console = {
    font = "Lat2-Terminus16";
    keyMap = "us";
  };

  services.avahi = {
    enable = true;
    nssmdns4 = true;
    publish = {
      enable = true;
      addresses = true;
      workstation = true;
    };
  };
}
