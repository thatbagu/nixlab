{
  description = "nixlab: a NixOS + k3s homelab platform. Start a homelab with: nix flake init -t github:thatbagu/nixlab/v0.39.0";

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
          # The core services behind one interface, and the Kubernetes
          # backends (modules/core/default.nix, now also dns.provider's,
          # sso.provider's, gitops.engine's and network.stack's own
          # providers/engines/stacks), picked once: options.nix's enums
          # read nixlab.core directly (not nixlab.interfaces, only built
          # below for docs generation).
          core = import ./modules/core { inherit (pkgs) lib; };
          typed = import ./modules/vars {
            inherit (pkgs) lib;
            nixlab =
              (import ./lib {
                inherit (pkgs) lib;
                inherit extraCatalog;
                handover = import ./modules/apps/handover {
                  inherit (pkgs) lib;
                  names = import ./lib/helpers/names.nix { inherit (pkgs) lib; };
                };
                interfaces = import ./modules/interfaces.nix { inherit (pkgs) lib core; };
              })
              // {
                inherit core;
              };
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
        handover = import ./modules/apps/handover {
          inherit (pkgs) lib;
          names = import ./lib/helpers/names.nix { inherit (pkgs) lib; };
        };
        interfaces = import ./modules/interfaces.nix {
          inherit (pkgs) lib;
          core = import ./modules/core { inherit (pkgs) lib; };
        };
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

      # nix flake init -t github:thatbagu/nixlab/v0.39.0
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
          handover = import ./modules/apps/handover {
            inherit (pkgs) lib;
            names = import ./lib/helpers/names.nix { inherit (pkgs) lib; };
          };
          core = import ./modules/core { inherit (pkgs) lib; };
          interfaces = import ./modules/interfaces.nix { inherit (pkgs) lib core; };
          # The typed settings' option tree (modules/vars/doc.nix and
          # catalog/_apps-page.nix both render from it): the same
          # handover and interfaces as the two outputs below, so its
          # catalog matches apps-doc's own. options.nix's aspect enums
          # (dns.provider, sso.provider, gitops.engine, network.stack)
          # read nixlab.core directly (not nixlab.interfaces): the same
          # object mkNixlab gives (lib/build/mk-nixlab.nix).
          nixlab =
            (import ./lib {
              inherit (pkgs) lib;
              inherit handover interfaces;
            })
            // {
              inherit core;
            };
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
