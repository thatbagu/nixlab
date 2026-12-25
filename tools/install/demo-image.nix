# The downloadable demo image (docs/getting-started.md, "Try it"): the same
# appliance (demo/appliance.nix) as a qcow2 (Proxmox, virt-manager, UTM) and
# an OVA (VirtualBox), built with nixpkgs' own image tooling --
# make-disk-image.nix (qcow2) and the virtualbox-image.nix module (OVA,
# itself built on make-disk-image.nix): no new flake input, the same way
# the installer ISO is nixpkgs' own cd-dvd image (installer-iso.nix).
#
# Build: nix build .#packages.<system>.demo-image-qcow2 (or -ova).
{
  pkgs,
  lib,
  applianceNode, # the demo's own master (demo/appliance.nix), already folded in (flake.nix)
  ageKeyFile, # demo/age-key.txt: the same public, throwaway fixture demo/guard.nix allows
}:

let
  # Both formats boot the exact same system otherwise. disko and
  # impermanence (modules/nixos/base/disko, .../impermanence) are for a
  # real install, partitioning a disk nixlab finds itself; this image
  # already has one, partitioned the ordinary nixpkgs way below, so
  # they're disabled rather than fought. /persist is then a plain directory
  # on the one root filesystem: everything under it (sops, k3s, the
  # catalog apps) still works, it's just not wiped at boot -- which the
  # tour's chapter 2 ("nothing drifts") never needed either: /etc/hostname
  # and the rest of environment.etc come back from the declared config at
  # boot regardless of impermanence.
  diskoOff = {
    disabledModules = [
      ../../modules/nixos/base/disko
      ../../modules/nixos/base/impermanence
    ];
    # The demo's own throwaway age key, baked in instead of shared from
    # your machine the way `nix run .#vm` does it (tools/install/local-vm.nix):
    # there's no "your machine" once this image is standalone.
    system.activationScripts.nixlabDemoAgeKey = {
      text = ''
        install -D -m 0400 ${ageKeyFile} /persist/etc/sops-nix/keys.txt
      '';
      deps = [ ];
    };
    system.activationScripts.setupSecrets.deps = [ "nixlabDemoAgeKey" ];
    system.activationScripts.setupSecretsForUsers.deps = [ "nixlabDemoAgeKey" ];
  };

  qcow2Config =
    (applianceNode.extendModules {
      modules = [
        diskoOff
        {
          fileSystems."/" = {
            device = "/dev/disk/by-label/nixos";
            fsType = "ext4";
            autoResize = true;
          };
          fileSystems."/boot" = {
            device = "/dev/disk/by-label/ESP";
            fsType = "vfat";
          };
          swapDevices = lib.mkForce [ ];
          boot.growPartition = true;
        }
      ];
    }).config;

  ovaConfig =
    (applianceNode.extendModules {
      modules = [
        diskoOff
        (
          { lib, ... }:
          {
            imports = [ (pkgs.path + "/nixos/modules/virtualisation/virtualbox-image.nix") ];
            # The OVA's own BIOS boot (that module's own default,
            # boot.loader.grub.device = "/dev/sda"): nixlab's base config
            # (modules/nixos/base/boot.nix) otherwise sets GRUB for UEFI,
            # for a real machine's own disk.
            boot.loader.grub.device = lib.mkForce "/dev/sda";
            boot.loader.grub.efiSupport = lib.mkForce false;
            boot.loader.efi.canTouchEfiVariables = lib.mkForce false;
          }
        )
      ];
    }).config;
in
{
  qcow2 = import (pkgs.path + "/nixos/lib/make-disk-image.nix") {
    inherit pkgs lib;
    config = qcow2Config;
    partitionTableType = "efi";
    format = "qcow2";
    name = "nixlab-demo-${pkgs.stdenv.hostPlatform.system}";
    baseName = "nixlab-demo-${pkgs.stdenv.hostPlatform.system}";
  };

  ova = ovaConfig.system.build.virtualBoxOVA;
}
