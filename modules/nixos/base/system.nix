{
  pkgs,
  userVars,
  ...
}:

let
  vars = userVars;
in
{
  environment.defaultPackages = [ ];

  time.timeZone = vars.timezone;

  environment.sessionVariables = {
    EDITOR = "vim";
    SOPS_AGE_KEY_FILE = "/persist/etc/sops-nix/keys.txt";
  };

  hardware.enableRedistributableFirmware = true;
  hardware.firmware = with pkgs; [ linux-firmware ];

  system.stateVersion = "24.05";
}
