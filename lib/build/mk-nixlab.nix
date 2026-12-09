{ inputs }:

# Builds a whole nixlab from a set of vars: the Kubernetes render (nixidy),
# the NixOS configurations and the Colmena hive. flake.nix calls it with your
# vars.nix; the tests (tests/) call it with fake setups.
{
  vars, # contents of vars.nix
  extraVarsModules ? [ ], # modules adding settings of your own (options), checked like nixlab's
  secretsFile, # SOPS secrets file for the nodes
  secretsDir ? null, # the cluster's Secrets: SOPS-encrypted manifests, <dir>/<namespace>/<name>.yaml
  appsDir ? null, # apps/, picked up automatically
  hardwareConfig, # hostname -> hardware-configuration.nix
  extraAppModules ? [ ], # more nixidy app modules
  extraNixosModules ? [ ], # more NixOS modules for every node
  pinsDir ? null, # your pins: <dir>/default.nix and <dir>/lock.json, over nixlab's (docs/adding-charts.md)
  chartsDir ? null, # before pinsDir: your Helm charts, <dir>/<repo>/<chart>/default.nix (`nix run .#fix` moves them to pins/)
  extraSecrets ? [ ], # more Kubernetes Secrets (format: modules/k8s/secrets/default.nix)
  allowUnencryptedSecrets ? false, # tests only: plaintext Kubernetes Secrets may be rendered
  extraCatalog ? null, # your catalog entries (a directory or an attrset), over nixlab's: catalog/default.nix
}:

let
  inherit (inputs) nixpkgs;
  inherit (nixpkgs) lib;
  # Where the Kubernetes manifests are rendered (CI, your workstation). Nodes
  # can be another platform: see nodeSystem.
  system = "x86_64-linux";
  pkgs = nixpkgs.legacyPackages.${system};

  # vars.nix against its typed options (vars/options.nix): wrong types are
  # reported by option name, unknown settings pointed out. allVars is yours
  # plus your extraVarsModules' settings.
  # The shared library (lib/), for the NixOS modules and mkNixlab itself.
  nixlabLib = import ../. {
    inherit lib;
    userPinsDir = pinsDir;
  };
  varsEval = import ../../modules/vars { inherit lib; } {
    inherit vars extraVarsModules extraCatalog;
  };
  allVars = varsEval.vars;

  # vars.nix mistakes (wrong types and the failed checks across settings,
  # modules/vars): nothing renders or builds until they're fixed, and every
  # one is listed at once.
  errors =
    let
      settingsErrors = allVars._nixlab.derived.errors;
      # With settings refused, the catalog's checks may not evaluate (a
      # refused setting is left out): theirs are listed if they do.
      catalogErrors' = builtins.tryEval (builtins.deepSeq catalogErrors catalogErrors);
    in
    settingsErrors
    ++ (
      if settingsErrors == [ ] then
        catalogErrors
      else if catalogErrors'.success then
        catalogErrors'.value
      else
        [ ]
    );
  # The catalog (catalog/, vars.nix apps): names it has, and somewhere to run.
  catalogErrors =
    let
      c = catalogChecks;
    in
    map (
      n:
      let
        # (lib.strings.levenshtein: levenshteinAtMost misses a doubled
        # letter, "jelyfin" for "jellyfin".)
        near = lib.filter (d: lib.strings.levenshtein n d <= 2) (lib.attrNames c.catalog);
      in
      "apps.${n}: there's no ${n} in nixlab's catalog (${
        lib.optionalString (near != [ ]) "did you mean apps.${lib.head near}? "
      }docs: App Catalog lists them). An app of your own: catalog/${n}.nix in your repo (docs/catalog-entries.md), or apps/${n}.nix (nixlab new-app)"
    ) c.unknown
    ++ c.formErrors
    ++ lib.concatMap (
      n:
      lib.optional (
        (allVars.apps.${n}.node or null) == null && c.defaultNode == null && !kube
      ) "apps.${n}: no node to run it on (give it apps.${n}.node, or a node master = true)"
    ) (lib.attrNames (lib.filterAttrs (_: a: a.enable or false) (allVars.apps or { })));
  # The catalog's apps as vars.nix turns them on: its mistakes (above) and
  # its warnings (overrides for the side an app doesn't run on).
  catalogChecks = import ../../modules/apps/catalog.nix {
    inherit lib extraCatalog;
    userVars = allVars;
  };
  # Without Kubernetes, every app must run natively.
  kube = allVars.kubernetes.enable;
  needsKubernetes =
    env:
    lib.attrNames (
      lib.filterAttrs (
        _: a:
        lib.any (
          o:
          lib.elem o.kind [
            "Deployment"
            "StatefulSet"
            "DaemonSet"
          ]
        ) a.objects
      ) env.config.applications
    );
  checked =
    x:
    if errors != [ ] then
      throw "nixlab: please fix vars.nix:\n${lib.concatMapStrings (e: "  - ${e}\n") errors}"
    # (checked also wraps the nodes' configurations: only the render has apps.)
    else if !kube && x ? environmentPackage && needsKubernetes x != [ ] then
      throw "nixlab: kubernetes.enable = false, but these apps run on Kubernetes: ${lib.concatStringsSep ", " (needsKubernetes x)}. Give them runtime = \"native\" (nixlab.app), or turn Kubernetes on."
    else
      lib.foldr lib.warn (varsEval.check x) (varsEval.warnings ++ catalogChecks.warnings);

  nixidyEnvs = builtins.mapAttrs (_: checked) (
    inputs.nixidy.lib.mkEnvs {
      inherit pkgs;
      extraSpecialArgs = {
        inherit
          inputs
          appsDir
          extraAppModules
          secretsDir
          extraSecrets
          allowUnencryptedSecrets
          extraCatalog
          ;
        userVars = allVars;
        # What nixlab derives from them (modules/vars/derived.nix), as the
        # nixidy modules read it: vars.layers.metallb, vars.exposure.of, ...
        vars = allVars._nixlab.derived;
        # The shared library, with the helpers for apps/ (nixlab.webApp, ...):
        # lib/.
        nixlab = import ../. {
          inherit (nixpkgs) lib;
          inherit extraCatalog;
          userVars = allVars;
          userPinsDir = pinsDir;
        };
      };
      envs.homelab.modules = [
        ../../modules/k8s/nixidy.nix
        # Helm charts, pinned in pins/default.nix (their hashes in
        # pins/lock.json): nixlab's, and yours (pinsDir; before it, chartsDir:
        # one file each) over them. Yours win on a clash, so you can also hold
        # back or move a platform chart. Modules get them as
        # charts.<repo>.<chart>.
        (
          { lib, ... }:
          let
            pins = import ../pins.nix { inherit lib; };
          in
          {
            nixidy.charts = lib.recursiveUpdate (pins.chartTree lib.helm (pins.merged pinsDir).charts) (
              lib.optionalAttrs (chartsDir != null) (
                lib.warn "charts/ is the old place for your Helm charts: `nix run .#fix` moves them into pins/default.nix" (
                  lib.helm.mkChartAttrs chartsDir
                )
              )
            );
          }
        )
      ];
    }
  );
  nixidyEnv = nixidyEnvs.homelab;

  # A node's entry in allVars.nodes, found by its hostname: the attribute name
  # (master, worker1, ...) may differ from it.
  nodeByHostname =
    hostname:
    let
      n = nixlabLib.nodes.byHostname allVars hostname;
    in
    if n == null then
      throw "nixlab: no node in vars.nix has hostname \"${hostname}\": add it to nodes (nodes.<name>.hostname = \"${hostname}\"), or build one of ${
        lib.concatMapStringsSep ", " (x: x.hostname) (lib.attrValues allVars.nodes)
      }"
    else
      n;

  specialArgsFor = hostname: {
    inherit
      inputs
      hostname
      nixidyEnv
      secretsFile
      secretsDir
      ;
    nixlab = nixlabLib;
    userVars = allVars;
    # What nixlab derives from them (modules/vars/derived.nix).
    inherit (allVars._nixlab) derived;
    nodeVars = nodeByHostname hostname;
    inherit (allVars) username;
  };

  # Each node's platform: allVars.nodes.<name>.system, x86_64-linux by default.
  nodeSystem = hostname: (nodeByHostname hostname).system or "x86_64-linux";

  # A node's hardware configuration, or what to do when it's missing.
  # Nix only sees files git knows: a file you made but didn't `git add` is
  # missing too.
  hardwareConfigChecked =
    hostname:
    let
      p = hardwareConfig hostname;
    in
    if builtins.isPath p && !(builtins.pathExists p) then
      throw (
        "nixlab: hosts/${hostname}/hardware-configuration.nix is missing (a node in vars.nix has hostname = \"${hostname}\").\n"
        + "  If you made it: git add it (Nix only sees files git knows).\n"
        + "  If not: nixlab install ${hostname} root@<its IP> reads it off the machine, or run nixos-generate-config --show-hardware-config there."
      )
    else
      p;

  modulesFor =
    hostname:
    [
      {
        networking.hostName = hostname;
        nixpkgs.hostPlatform = nodeSystem hostname;
        nixpkgs.config.allowUnfree = true;
      }
      ../../modules/nixos/base/node.nix
      (hardwareConfigChecked hostname)
      inputs.sops-nix.nixosModules.sops
      inputs.disko.nixosModules.disko
      inputs.impermanence.nixosModules.impermanence
      inputs.comin.nixosModules.default
    ]
    # The NixOS modules of the native apps assigned to this node: here, from
    # the hostname, not as the node module's imports (those can't depend on
    # module arguments, which tests set per machine).
    ++ map (a: a.nixos) (
      builtins.filter (a: a.node == hostname && a.nixos != null) (
        builtins.attrValues nixidyEnv.config.nixlab.nativeApps
      )
    )
    # The catalog's apps on Kubernetes as NixOS images: built here from their
    # NixOS modules (lib/catalog.nix, lib/oci.nix), for k3s to import at boot.
    ++ [
      (
        {
          pkgs,
          config,
          lib,
          ...
        }:
        let
          c = import ../../modules/apps/catalog.nix {
            inherit lib extraCatalog;
            userVars = allVars;
            nixpkgs = inputs.nixpkgs.narHash or "";
          };
          # (An entry with a Kubernetes side of its own pulls its image.)
          nixosImages = builtins.filter (a: a.kind == "nixos-image") c.kubernetesApps;
        in
        lib.mkIf (kube && nixosImages != [ ]) {
          services.k3s.images = map (
            a:
            nixlabLib.oci.image {
              # nixpkgs as the tag has it (its narHash): this node's
              # overlays would change the image under the same tag, and
              # differently on each node. (Its stateVersion is the
              # image's own: oci.nix.)
              pkgs =
                if config.nixpkgs.overlays == [ ] then
                  pkgs
                else
                  import inputs.nixpkgs {
                    inherit (pkgs.stdenv.hostPlatform) system;
                    config.allowUnfree = true;
                  };
              inherit (a) name;
              nixos = c.imageNixosOf a.name a.settings;
              tag = c.tagOf a.name a.settings;
            }
          ) nixosImages;
        }
      )
    ]
    ++ extraNixosModules
    # vars.nix overrides.nixos: your NixOS settings for every node, over
    # nixlab's (each value).
    ++ lib.optional ((allVars.overrides.nixos or { }) != { }) (
      nixlabLib.priorities.deepForce allVars.overrides.nixos
    );
in
{
  inherit nixidyEnvs nixidyEnv extraCatalog;
  # Every vars.nix mistake, as the build lists them (for the tests: each
  # says how to fix it).
  inherit errors;
  # The typed settings, as the modules get them (userVars).
  vars = allVars;
  # The typed options, for docs/options/.
  varsOptions = varsEval.options;
  # A node's modules and special arguments, e.g. to boot it in a NixOS VM test.
  inherit modulesFor specialArgsFor;

  nixosConfigurations = builtins.mapAttrs (
    _: node:
    checked (
      nixpkgs.lib.nixosSystem {
        specialArgs = specialArgsFor node.hostname;
        modules = modulesFor node.hostname;
      }
    )
  ) allVars.nodes;

  colmena = {
    meta = {
      nixpkgs = pkgs;
      nodeSpecialArgs = builtins.mapAttrs (_: node: specialArgsFor node.hostname) allVars.nodes;
    };
  }
  // builtins.mapAttrs (_: node: {
    imports = modulesFor node.hostname;
    deployment = {
      # Its fixed address, else its mDNS name.
      targetHost = nixlabLib.nodes.sshAddress node;
      targetUser = allVars.username;
      privilegeEscalationCommand = [
        "sudo"
        "-S"
      ];
      inherit (node) tags;
    };
  }) allVars.nodes;
}
