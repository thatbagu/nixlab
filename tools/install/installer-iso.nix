# nixlab's ready-made installer, as a USB image (ISO): the NixOS installer
# with pairing (installer-pairing.nix), so one image, built by CI and
# published with each release, works for everyone. `nixlab start` writes it
# to a stick; the machine boots it, shows its pairing code, and is found and
# installed from your computer.
#
# Build: nix build .#installer-iso (x86_64-linux, or aarch64-linux for ARM
# machines).
{ pkgs }:

let
  system = pkgs.nixos (
    { lib, modulesPath, ... }:
    {
      imports = [
        (modulesPath + "/installer/cd-dvd/installation-cd-minimal.nix")
        ./installer-pairing.nix
      ];
      # zstd 19 (the default) takes a long time on a CI runner; 6 is many
      # times faster, and the image is only a little bigger.
      isoImage.squashfsCompression = "zstd -Xcompression-level 6";
      image.baseName = lib.mkForce "nixlab-installer-${pkgs.stdenv.hostPlatform.system}";
      # Nothing to type at the machine: the screen only shows the code.
      services.getty.autologinUser = lib.mkForce null;
      documentation.enable = lib.mkForce false;
      # The installer profile can mount ZFS pools; never force-import them.
      boot.zfs.forceImportRoot = false;
      system.stateVersion = lib.trivial.release;
    }
  );
in
system.config.system.build.isoImage
