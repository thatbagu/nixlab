{
  description = "nixlab: a NixOS + k3s homelab platform. Start a homelab with: nix flake init -t github:nixlab-sh/nixlab/v0.40.0";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "nixpkgs";
      # Only for impermanence's home-manager module, which nixlab doesn't use.
      inputs.home-manager.follows = "";
    };
    # Continuous deploys of the nodes (autoUpgrade.mode = "continuous").
    comin = {
      url = "github:nlewo/comin";
      inputs.nixpkgs.follows = "nixpkgs";
      # comin's formatter setup, not needed to use its NixOS module.
      inputs.treefmt-nix.follows = "";
    };
    nixidy = {
      url = "github:arnarg/nixidy/v0.23.1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, ... }@inputs:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      nixidyCli = inputs.nixidy.packages.${system}.default;
      # `nix develop`: everything the docs use (a homelab's shell adds nixlab:
      # mkFlake).
      devPackages =
        (with pkgs; [
          age
          sops
          colmena
          kubectl
          wireguard-tools
          mkpasswd
          openssl
          crane
        ])
        ++ [ nixidyCli ];

      # Everything (render, nodes, Colmena) from a set of vars.
      mkNixlab = import ./lib/build/mk-nixlab.nix { inherit inputs; };
      # The core services behind one interface, and the Kubernetes backends
      # (modules/core/default.nix, now also dns.provider's, sso.provider's,
      # gitops.engine's and network.stack's own providers/engines/stacks),
      # and handover: picked once here, not per caller below, so nothing
      # re-derives its own copy (docs/architecture-direction.md).
      core = import ./modules/core { inherit (pkgs) lib; };
      handover = import ./modules/apps/handover {
        inherit (pkgs) lib;
        names = import ./lib/helpers/names.nix { inherit (pkgs) lib; };
      };
      # The core services behind one, and the Kubernetes backends
      # (docs/interfaces.md, modules/interfaces.nix): only ever read for
      # docs generation (nixlab.interfaces) - reusing the same `core`
      # above instead of importing it again.
      interfaces = import ./modules/interfaces.nix {
        inherit (pkgs) lib;
        inherit core;
      };
      # The shared library (lib/), as a `nixlab` ready for a vars
      # evaluation (modules/vars): every aspect's enum (dns.provider,
      # sso.provider, gitops.engine, network.stack) and the checks across
      # them (modules/vars/derived/) read nixlab.core directly, not
      # nixlab.interfaces - built from one place, instead of each caller
      # below (mkTools, the docs packages) repeating `import ./lib {...}
      # // { inherit core; }` by hand and risking leaving core out
      # (docs/architecture-direction.md: this is exactly the gap DNS and
      # SSO left open, closed for every caller through this one helper).
      mkDocsNixlab =
        extraCatalog:
        (import ./lib {
          inherit (pkgs) lib;
          inherit handover interfaces extraCatalog;
        })
        // {
          inherit core;
        };
      # The `nix run` helpers, built for a given vars.nix (tools/).
      # (They read the typed settings, like the rest of nixlab: modules/vars.)
      mkTools =
        {
          vars,
          mode ? "consumer",
          paths ? { },
          installerImage ? null,
          secretsData ? null,
          appsData ? null,
          extraCatalog ? null, # your catalog entries (mkFlake's)
          catalogApps ? null, # the lab's catalog, evaluated (mkNixlab's catalogApps)
        }:
        let
          typed = import ./modules/vars {
            inherit (pkgs) lib;
            nixlab = mkDocsNixlab extraCatalog;
          } { inherit vars; };
        in
        import ./tools {
          inherit
            pkgs
            nixidyCli
            mode
            paths
            installerImage
            secretsData
            appsData
            extraCatalog
            catalogApps
            ;
          inherit (typed) vars;
        };
      # The whole flake of a homelab repo (template/flake.nix uses it).
      mkFlake = import ./lib/build/mk-flake.nix {
        inherit
          inputs
          mkNixlab
          mkTools
          devPackages
          ;
      };
      # The shared library (lib/), nixlab's own catalog and pins.
      nixlabLib = import ./lib {
        inherit (pkgs) lib;
        inherit handover interfaces;
      };
      # tests/: the checks, and the index of what tests what (lib below).
      tests = import ./tests {
        inherit
          inputs
          pkgs
          mkNixlab
          mkFlake
          mkTools
          ;
      };

      # The downloadable demo image (docs/getting-started.md, "Try it"):
      # demo/vars.nix and its variants, each its own lab (mkNixlab, the same
      # way mkFlake builds one for a real homelab repo: lib/build/mk-flake.nix),
      # folded into one appliance (demo/appliance.nix) with the demo's own
      # master, then built as a qcow2 and an OVA (tools/install/demo-image.nix).
      # Same throwaway-key guard as `sh nixlab.sh try` (demo/guard.nix).
      demoLab = import ./demo/lab.nix {
        inherit mkNixlab;
        inherit (pkgs) lib;
      };
      demoInitial = demoLab { };
      demoKubernetes = demoLab {
        apps.vaultwarden = {
          enable = true;
          exposure = "lan";
        };
      };
      demoNative = demoLab {
        apps.vaultwarden = {
          enable = true;
          exposure = "lan";
          runtime = "native";
        };
      };
      # Chapter 5's real error (a misspelled app name) and, for the variant
      # actually running in the image (demoNative), that it has none: both
      # evaluated here, not inside the image (tests/vm/try-demo.nix's own
      # chapter 5 needs no VM state for the same reason).
      demoTypo = demoLab {
        apps = {
          vaultwarden = {
            enable = true;
            exposure = "lan";
          };
          vualtwarden.enable = true;
        };
      };
      demoMasterName = pkgs.lib.findFirst (n: (import ./demo/vars.nix).nodes.${n}.master or false) null (
        pkgs.lib.attrNames (import ./demo/vars.nix).nodes
      );
      demoApplianceModule = import ./demo/appliance.nix {
        inherit pkgs;
        vars = import ./demo/guard.nix { vars = import ./demo/vars.nix; };
        masterHostname = (import ./demo/vars.nix).nodes.${demoMasterName}.hostname;
        initialEnv = demoInitial.nixidyEnv.environmentPackage;
        kubernetesEnv = demoKubernetes.nixidyEnv.environmentPackage;
        nativeEnv = demoNative.nixidyEnv.environmentPackage;
        nativeToplevel = demoNative.nixosConfigurations.${demoMasterName}.config.system.build.toplevel;
        typoError = pkgs.lib.concatStringsSep "\n" demoTypo.errors;
        nativeErrors = pkgs.lib.concatStringsSep "\n" demoNative.errors;
      };
      demoAppliance = demoInitial.nixosConfigurations.${demoMasterName}.extendModules {
        modules = [ demoApplianceModule ];
      };
      demoImages = import ./tools/install/demo-image.nix {
        inherit pkgs;
        inherit (pkgs) lib;
        applianceNode = demoAppliance;
        ageKeyFile = ./demo/age-key.txt;
      };
    in
    {
      lib = {
        inherit mkFlake mkNixlab mkTools;
        # What tests what (tests/generate): "<kind>/<name>" -> { checks;
        # vmChecks; sources; labs; pins; }, each definition's number of checks
        # (and why none, when it says), and the checks no definition claims.
        # Names and paths only: evaluating them builds no lab.
        testIndex = tests.index;
        testCoverage = tests.coverage;
        testIndexUnmapped = tests.unmapped;
        # Whether a pull request's changed files are too broad for
        # testIndex's sources to place (lib/tests/affected.nix): ci.yml's
        # "changes" job calls it to decide the VM matrix.
        inherit (import ./lib/tests/affected.nix { inherit (pkgs) lib; }) isFullRun;
      };

      # For machines outside the lab: the VPS end of the tunnel (vars.nix tunnel).
      nixosModules.tunnel-server = ./modules/nixos/extras/tunnel/server.nix;

      # nix flake init -t github:nixlab-sh/nixlab/v0.40.0
      templates.default = {
        path = ./template;
        description = "A homelab built with nixlab";
        welcomeText = ''
          # Your nixlab homelab

          Next: `nix run .#init` (keys and encrypted secrets), fill in `vars.nix`,
          add each node's `hosts/<hostname>/hardware-configuration.nix`, push.
          Guide: https://nixlab.sh/docs/getting-started.html
        '';
      };

      # For nixlab itself: the weekly update (platform digests, VM test
      # images), and `nix run .#fix`: everything that follows from pins/,
      # the generated docs, nixfmt (a check that's out of date says to run
      # it); `nix run .#new`: a catalog app or a platform service from a
      # skeleton (tools/dev/new.nix).
      apps.${system} =
        pkgs.lib.mapAttrs
          (_: tool: {
            type = "app";
            program = "${tool}/bin/${tool.name}";
          })
          {
            inherit
              (mkTools {
                vars = import ./template/vars.nix;
                mode = "library";
              })
              update
              fix
              new
              check
              ;
            # `sh nixlab.sh try` / `nix run .#try`: a whole lab, locally, no
            # hardware, no GitHub, no disk wipe (docs: Try it;
            # tools/install/try.nix).
            try = import ./tools/install/try.nix {
              inherit pkgs;
              inherit (pkgs) lib;
              inherit self;
            };
          };

      # docs/options/: every vars.nix setting by topic, from modules/vars/options.nix.
      # Regenerate: rm -r docs/options && cp -r "$(nix build --print-out-paths .#options-doc)" docs/options && chmod -R u+w docs/options
      # docs/apps/: one page per catalog entry, from catalog/_apps-page.nix.
      # Regenerate: rm -r docs/apps && cp -r "$(nix build --print-out-paths .#apps-doc)" docs/apps && chmod -R u+w docs/apps
      packages =
        let
          # The typed settings' option tree (modules/vars/doc.nix and
          # catalog/_apps-page.nix both render from it): the same
          # handover and interfaces (hoisted above) as the two outputs
          # below, so its catalog matches apps-doc's own, and nixlab.core
          # (mkDocsNixlab, above) for options.nix's aspect enums.
          nixlab = mkDocsNixlab null;
          optionsModel = import ./modules/vars/options-model.nix { inherit pkgs nixlab; };
        in
        {
          ${system} = {
            options-doc = import ./modules/vars/doc.nix { inherit pkgs nixlab; };
            apps-doc = import ./catalog/_apps-page.nix {
              inherit pkgs optionsModel;
              inherit (pkgs) lib;
              inherit handover interfaces;
            };
            # nixlab's ready-made installer, the USB image `nixlab start` writes
            # (pairing, no key inside): one per kind of machine, built by CI
            # and published with each release.
            installer-iso = import ./tools/install/installer-iso.nix { inherit pkgs; };
            # The downloadable demo image (demoImages, above): a qcow2
            # (Proxmox, virt-manager, UTM) and an OVA (VirtualBox), built
            # by CI and published with each release.
            demo-image-qcow2 = demoImages.qcow2;
            demo-image-ova = demoImages.ova;
            # The website's Apps page builds its cards from this (tools/ci/
            # build-site.sh, tools/ci/apps-page.py): $out/catalog.json and
            # $out/icons/<name>.svg, from the catalog's entries alone.
            catalog-site = import ./lib/build/catalog-site.nix {
              inherit pkgs;
              inherit (pkgs) lib;
              inherit (nixlabLib)
                catalog
                icons
                interfaces
                platformServices
                ;
            };
          };
          aarch64-linux.installer-iso = import ./tools/install/installer-iso.nix {
            pkgs = inputs.nixpkgs.legacyPackages.aarch64-linux;
          };
        };

      # What `nix run .#fix` reads and builds to keep each catalog entry's
      # native package and image on one release (lib/build/versions.nix).
      legacyPackages.${system}.nixlabVersions = import ./lib/build/versions.nix {
        inherit (nixlabLib) catalog;
        inherit pkgs;
      };

      # `nix flake check` runs everything in tests/ (see tests/default.nix).
      checks.${system} = tests.checks;

      # `nix fmt`: nixfmt (the official Nix style, RFC 166) over the whole
      # tree, through treefmt; CI checks it
      # (tests/unit/repo.nix: formatting).
      formatter.${system} = pkgs.nixfmt-tree;

      devShells.${system}.default = pkgs.mkShell { packages = devPackages; };
    };
}
