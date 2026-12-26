# One of the demo lab's variants (demo/vars.nix, with vars.nix-shaped
# overrides over it), built the same way mkFlake builds a real homelab
# repo's (lib/build/mk-flake.nix's own defaults for src = ./demo), but with
# mkNixlab directly: the downloadable demo image (tools/install/demo-image.nix,
# flake.nix) and its own VM test (tests/vm/try-demo-image.nix) both need a
# few variants of the same lab (uptime-kuma alone, with Vaultwarden added,
# Vaultwarden native, a typo), not just the one `sh nixlab.sh try` runs.
# Same throwaway-key guard either way (demo/guard.nix).
{ mkNixlab, lib }:

overrides:
mkNixlab {
  vars = import ./guard.nix { vars = lib.recursiveUpdate (import ./vars.nix) overrides; };
  secretsFile = ./secrets.yaml;
  secretsDir = ./secrets/k8s;
  appsDir = ./apps;
  pinsDir = null;
  chartsDir = null;
  extraCatalog = null;
  hardwareConfig = hostname: ./hosts/${hostname}/hardware-configuration.nix;
  extraNixosModules = [ ];
  extraAppModules = [ ];
  extraVarsModules = [ ];
  extraSecrets = [ ];
  allowUnencryptedSecrets = false;
}
