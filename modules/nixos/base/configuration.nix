{
  config,
  lib,
  pkgs,
  inputs,
  username,
  userVars,
  ...
}@args:

{
  imports = [
    ./packages
    ./sops
    ./impermanence
    ./disko
    ./encryption
    ../cluster/k3s.nix
    ../cluster/isolation-drops.nix
    ../extras/nas
    ../extras/power
    ../extras/tailscale
    ../cluster/bootstrap
    ../cluster/backup-safety.nix
    ../cluster/leftovers.nix
    ../cluster/longhorn-update.nix
    ./auto-upgrade
  ];

  config = lib.mkMerge [
    (import ./system.nix args)
    (import ./nix.nix args)
    (import ./boot.nix args)
    (import ./services.nix args)
    (import ./networking.nix args)
    (import ./users-ssh.nix args)
  ];
}
