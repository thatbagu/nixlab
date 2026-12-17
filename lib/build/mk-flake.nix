{
  inputs,
  mkNixlab,
  mkTools,
  devPackages, # what nixlab's own `nix develop` has (flake.nix)
}:

# The whole flake of a homelab repo (see template/flake.nix):
#   outputs = { nixlab, ... }: nixlab.lib.mkFlake { src = ./.; };
# Reads vars.nix, secrets.yaml, secrets/k8s/,
# hosts/<hostname>/hardware-configuration.nix, apps/ and pins/ from `src`;
# each can be overridden.
{
  src,
  varsFile ? "vars.nix",
  vars ? import (src + "/${varsFile}"),
  secretsFile ? src + "/secrets.yaml",
  # Kubernetes Secrets, SOPS-encrypted manifests: <dir>/<namespace>/<name>.yaml
  secretsDir ? src + "/secrets/k8s",
  appsDir ? src + "/apps",
  # Your pins (docs/adding-charts.md): images, Helm charts and releases in
  # pins/default.nix, their hashes in pins/lock.json (`nix run .#fix`).
  pinsDir ? (if builtins.pathExists (src + "/pins/default.nix") then src + "/pins" else null),
  # Before pins/: Helm charts, one pinned file each (`nix run .#fix` moves
  # them into pins/default.nix).
  chartsDir ? (if builtins.pathExists (src + "/charts") then src + "/charts" else null),
  # Catalog entries of your own, one <name>.nix each (docs/catalog-entries.md),
  # over nixlab's of the same name: a directory, or an attrset of entries.
  extraCatalog ? (if builtins.pathExists (src + "/catalog") then src + "/catalog" else null),
  hardwareConfig ? hostname: src + "/hosts/${hostname}/hardware-configuration.nix",
  extraNixosModules ? [ ], # more NixOS modules for every node
  extraAppModules ? [ ], # more nixidy app modules (or override nixlab's)
  extraVarsModules ? [ ], # settings of your own for vars.nix (options), read in apps/ as userVars.<name>
  allowUnencryptedSecrets ? false, # tests only: render plaintext Kubernetes Secrets
  extraSecrets ? [ ],
  # more Kubernetes Secrets (secretsDir/<namespace>/<secretName>.yaml):
  #   [ { namespace; secretName; secretKey; } ]
}:

let
  system = "x86_64-linux";
  pkgs = inputs.nixpkgs.legacyPackages.${system};
  inherit (pkgs) lib;

  lab = mkNixlab {
    inherit
      vars
      secretsFile
      secretsDir
      appsDir
      pinsDir
      chartsDir
      hardwareConfig
      extraNixosModules
      extraAppModules
      extraVarsModules
      extraSecrets
      allowUnencryptedSecrets
      extraCatalog
      ;
  };
  tools = mkTools {
    inherit vars extraCatalog;
    inherit (lab) catalogApps;
    paths.vars = varsFile;
    secretsData = { inherit (lab.nixidyEnv.config.nixlab.secrets) declared values; };
    appsData = import ./apps-data.nix (
      {
        inherit lib pkgs;
        inherit (lab.nixidyEnv) config;
        catalog = lab.catalogApps;
      }
      // lib.optionalAttrs (lab.nixosConfigurations != { }) {
        inherit ((lib.head (lib.attrValues lab.nixosConfigurations)).config.system) stateVersion;
      }
    );
  };
in
{
  # Kubernetes manifests, rendered by CI (.github/workflows/k8s-render.yml)
  # into the branch Argo CD syncs from. Preview: nixlab render
  nixidyEnvs.${system} = lab.nixidyEnvs;
  inherit (lab) nixosConfigurations colmena;

  # nix run . -- <command> (nixlab <command>), or nix run .#<command> as before.
  apps.${system} =
    let
      apps = builtins.mapAttrs (_: drv: {
        type = "app";
        program = "${drv}/bin/${drv.name}";
      }) tools;
    in
    apps
    // {
      default = apps.nixlab;
      # Your master as a local VM (tools/install/local-vm.nix).
      vm = {
        type = "app";
        program = "${
          import ../../tools/install/local-vm.nix {
            inherit
              lib
              pkgs
              lab
              vars
              ;
          }
        }/bin/nixlab-vm";
      };
    };

  # `nix flake check`: your manifests render and every node's configuration
  # evaluates (CI also builds them; see .github/workflows/ci.yml).
  checks.${system} = {
    manifests = lab.nixidyEnv.environmentPackage;
  }
  // lib.mapAttrs' (
    name: node:
    lib.nameValuePair "node-${name}"
      # Evaluation only: without its string context, the derivation path
      # doesn't make the check depend on (and so build) the whole system.
      (
        pkgs.writeText "node-${name}" (
          builtins.unsafeDiscardStringContext node.config.system.build.toplevel.drvPath
        )
      )
  ) lab.nixosConfigurations
  // tools;

  # What `nix run .#fix` reads and builds to keep each catalog entry's
  # native package and image on one release (versions.nix): nixlab's
  # entries and yours, by your pins over nixlab's.
  legacyPackages.${system}.nixlabVersions = import ./versions.nix {
    inherit (lab.nixlabLib) catalog;
    inherit pkgs;
  };

  # `nix fmt`: your repo's Nix in nixfmt's style (the official one, RFC 166).
  formatter.${system} = pkgs.nixfmt-tree;

  # `nix develop`: nixlab, and everything the docs use.
  devShells.${system}.default = pkgs.mkShell {
    packages = devPackages ++ [ tools.nixlab ];
  };
}
