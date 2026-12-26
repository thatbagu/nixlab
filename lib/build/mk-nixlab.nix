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

  # The core services behind one interface (modules/core/: dns, gateway,
  # monitoring, status, vpn), picked once for the whole lab, the same as
  # `network` below: nothing it reads depends on vars.nix.
  core = import ../../modules/core { inherit lib; };
  # Generic name helpers (lib/names.nix), given to modules/apps/handover
  # (which can't reach into lib/ itself: tests/unit/repo.nix no-cross-imports)
  # instead of it importing them itself.
  names = import ../helpers/names.nix { inherit lib; };
  # The runtime switch's names and scripts (modules/apps/handover), picked
  # once for the whole lab, the same as `core`: nothing it reads depends on
  # vars.nix.
  handover = import ../../modules/apps/handover { inherit lib names; };
  # The core services behind one interface, and the Kubernetes backends
  # (docs/interfaces.md, modules/interfaces.nix), reusing `core` above:
  # only ever read for docs generation (nixlab.interfaces), but lib/
  # requires it anyway (it has no pure fallback: that would reach from
  # lib/ into modules/ itself).
  interfaces = import ../../modules/interfaces.nix { inherit lib core; };
  # vars.nix against its typed options (vars/options.nix): wrong types are
  # reported by option name, unknown settings pointed out. allVars is yours
  # plus your extraVarsModules' settings.
  # The shared library (lib/), for the NixOS modules, the typed settings
  # (with your catalog entries' settings) and mkNixlab itself.
  nixlabLib = import ../. {
    inherit
      lib
      extraCatalog
      core
      handover
      interfaces
      ;
    userPinsDir = pinsDir;
  };
  varsEval =
    import ../../modules/vars
      {
        inherit lib;
        # Every aspect's enum (dns.provider, sso.provider, gitops.engine,
        # network.stack) and the checks across them (modules/vars/derived/
        # assertions.nix, platform.nix) read nixlab.core directly, the
        # same object nixidyEnv's and specialArgsFor's own `nixlab` gets
        # below - not nixlab.interfaces, the second loader only ever read
        # for docs generation (docs/architecture-direction.md).
        nixlab = nixlabLib // {
          inherit core;
        };
      }
      {
        inherit vars extraVarsModules;
      };
  allVars = varsEval.vars;
  # The runtime switch's platform side (modules/apps/handover/app.nix), this
  # lab's vars (allVars) given once instead of lib/apps building its own.
  # images: the same lib/images.nix import app.nix used to make itself
  # (without userPinsDir: nixlabLib's images.volsync isn't yours to override).
  appHandover = import ../../modules/apps/handover/app.nix {
    inherit lib names;
    inherit (import ../images.nix { inherit lib; }) images;
    vars = allVars._nixlab.derived;
  };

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
      c = catalogApps;
    in
    map (
      n:
      let
        near = (import ../helpers/strings.nix { inherit lib; }).near (lib.attrNames c.catalog) n;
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
    ) (lib.attrNames (lib.filterAttrs (_: a: a.enable or false) (allVars.apps or { })))
    # A node it's pinned to that isn't one: it would run nowhere (natively,
    # no node has it; on Kubernetes, no node matches its nodeSelector nor
    # loads its NixOS image).
    ++ lib.concatLists (
      lib.mapAttrsToList (
        n: a:
        lib.optional ((a.enable or false) && (a.node or null) != null && !(lib.elem a.node hostnames))
          "apps.${n}.node = \"${a.node}\" isn't one of your nodes (give its hostname: ${lib.concatStringsSep ", " hostnames})"
      ) (allVars.apps or { })
    );
  hostnames = lib.catAttrs "hostname" (lib.attrValues allVars.nodes);
  # The catalog's apps as vars.nix turns them on, evaluated once for the
  # whole lab: its mistakes (above), its warnings (overrides for the side an
  # app doesn't run on), the render's app modules (nixidy.nix) and the
  # nodes' NixOS images (modulesFor). From the settings alone, never the
  # render (checked wraps the render). nixpkgs as the NixOS images' tags
  # hash it (lib/catalog.nix tagOf): its narHash.
  catalogApps = import ../../modules/apps/catalog.nix {
    inherit lib extraCatalog;
    userVars = allVars;
    nixpkgs = inputs.nixpkgs.narHash or "";
  };
  # The pod network and load balancer (nixlab.core.network, reused instead
  # of importing k8s/backends/network a second time), picked once for the
  # whole lab: vars (nixidy's) and derived (NixOS') are both
  # allVars._nixlab.derived, so this is the same value either module reads
  # it as.
  network = core.network.selected allVars._nixlab.derived;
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
      lib.foldr lib.warn (varsEval.check x) (varsEval.warnings ++ catalogApps.warnings);

  # The shared library, with the helpers for apps/ (nixlab.webApp, ...):
  # lib/; the catalog's apps (catalogApps); and the platform services
  # `nix run .#new` left to fill in, which the render refuses
  # (unfinished). The render's `nixlab`, and the top-level evaluation's
  # nixlab.lab.library (below).
  renderLib =
    import ../. {
      inherit (nixpkgs) lib;
      inherit
        extraCatalog
        core
        handover
        interfaces
        appHandover
        ;
      userVars = allVars;
      userPinsDir = pinsDir;
    }
    // {
      inherit
        catalogApps
        network
        core
        handover
        ;
      unfinished = import ./unfinished.nix { inherit lib; };
    };

  # nixlab's top-level evaluation (modules/top-level.nix, step F of
  # docs/architecture-direction.md): nixlab.core.top, which every feature
  # converted so far is a module of, given this lab. The bridge
  # (nixlab.lab): what's still computed here, outside it - the typed
  # settings, the shared library, the render - handed in as plain values,
  # so a converted feature already reads them from the top-level
  # configuration; each moves inside it as the features computing it are
  # converted, until nothing is left to hand in. Every NixOS system and the
  # nixidy env below are built from its collected modules
  # (nixlab.modules.<class>), and get it as their own nixlab.top option.
  top = core.top.extendModules {
    modules = [
      {
        nixlab.lab = {
          library = renderLib;
          settings = allVars;
          render = nixidyEnv.config;
          inherit secretsDir;
        };
      }
    ];
  };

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
        # The shared library (renderLib, above).
        nixlab = renderLib;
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
        # The top-level configuration (top, above), for the modules it
        # collected: they read the lab from this option, not from
        # extraSpecialArgs.
        { nixlab.top = top.config.nixlab; }
      ]
      # Every converted feature's nixidy modules (nixlab.modules.nixidy).
      ++ lib.attrValues top.config.nixlab.modules.nixidy;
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
    # With the catalog's apps (catalogApps), for the modules' config only:
    # VM tests set these as _module.args, which imports can't use.
    nixlab = nixlabLib // {
      inherit
        catalogApps
        network
        core
        handover
        ;
      # The top-level configuration, for modulesFor's bridge to nixlab.top
      # (below): here, not set there directly, so a VM test that points a
      # node at another lab (its _module.args, from that lab's
      # specialArgsFor) points its nixlab.top there too.
      top = top.config.nixlab;
    };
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

  # The catalog's apps on Kubernetes as NixOS images (this lab's
  # catalogApps, not the nixlab argument: tests may set another lab's
  # arguments), built from their NixOS modules (lib/catalog.nix,
  # lib/oci.nix): once per node platform (the enum of nodes.<name>.system),
  # not per node. Lazy: a platform no node has is never evaluated.
  # (An entry with a Kubernetes side of its own pulls its image.)
  # Their nixpkgs is nixpkgs as the tag has it (its narHash), never a node's:
  # a node's overlays would change the image under the same tag, and
  # differently on each node. (Its stateVersion is the image's own: oci.nix.)
  imagePkgs = lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (
    system:
    import inputs.nixpkgs {
      inherit system;
      config.allowUnfree = true;
    }
  );
  imagesBySystem = builtins.mapAttrs (
    _: pkgs:
    builtins.mapAttrs (
      name: a:
      nixlabLib.oci.image {
        inherit pkgs name;
        inherit (a) nixos tag;
      }
    ) catalogApps.nixosImages
  ) imagePkgs;
  # The images a node loads: of the apps it can run, never fewer than the
  # scheduler may put on it (imagePullPolicy Never: a missing image is
  # ErrImageNeverPull). Every Kubernetes node may run an app not pinned
  # (no taints, only a preferred affinity: lib/apps/common.nix); a pinned
  # one (apps.<name>.node, a hostname) runs only there (the Deployment's
  # nodeSelector kubernetes.io/hostname: lib/apps/web-app.nix).
  imagesFor =
    hostname:
    lib.attrValues (
      lib.filterAttrs (
        name: _:
        lib.elem catalogApps.nixosImages.${name}.node [
          null
          hostname
        ]
      ) imagesBySystem.${nodeSystem hostname}
    );

  modulesFor =
    hostname:
    [
      {
        networking.hostName = hostname;
        nixpkgs.hostPlatform = nodeSystem hostname;
        nixpkgs.config.allowUnfree = true;
        # comin's own module (below) reads its package (services.comin.package)
        # off pkgs.comin - comin's flake never puts that there itself (its
        # own nixosModules.default is just the module; pkgs.comin is its
        # overlays.default, applied here, next to importing the module).
        # Lazy either way: nothing forces building it unless autoUpgrade.mode
        # = "continuous" turns services.comin.enable on.
        nixpkgs.overlays = [ inputs.comin.overlays.default ];
      }
      # The explicit merge-order bands (lib/helpers/order.nix), for every
      # writer of an order-sensitive `lines` option
      # (networking.firewall.extraInputRules, a systemd service's
      # preStart): a config option, not the `nixlab` module argument, since
      # VM tests give extra nodes theirs only as _module.args, which a
      # module reached through `imports` can't use for a function argument
      # (specialArgsFor below); `config` doesn't have that restriction.
      {
        options.nixlab.order = lib.mkOption {
          type = lib.types.attrsOf lib.types.int;
          internal = true;
          readOnly = true;
          default = nixlabLib.order;
        };
      }
      ../../modules/nixos/base/node.nix
      # The top-level configuration (top, above), for the modules it
      # collected (next): they read the lab from this option, not from
      # specialArgs. Set from the `nixlab` argument for now - the bridge
      # (specialArgsFor's nixlab.top) - so VM tests that switch a node to
      # another lab through _module.args keep switching it whole; once no
      # feature reads specialArgs any more, they set nixlab.top instead.
      (
        { nixlab, ... }:
        {
          config.nixlab.top = nixlab.top;
        }
      )
    ]
    # Every converted feature's NixOS modules (nixlab.modules.nixos).
    ++ lib.attrValues top.config.nixlab.modules.nixos
    ++ [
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
    # The catalog's apps on Kubernetes as NixOS images, for k3s to import at
    # boot: those this node can run, built for its platform (imagesFor).
    ++ [
      (
        let
          images = imagesFor hostname;
        in
        {
          services.k3s.images = lib.mkIf (kube && images != [ ]) images;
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
  # The shared library as this lab has it (its catalog with your entries,
  # your pins over nixlab's).
  inherit nixlabLib;
  # The catalog's apps, evaluated once (the tools' app data: apps-data.nix).
  inherit catalogApps;
  # Every vars.nix mistake, as the build lists them (for the tests: each
  # says how to fix it).
  inherit errors;
  # The typed settings, as the modules get them (userVars).
  vars = allVars;
  # The typed options, for docs/options/.
  varsOptions = varsEval.options;
  # A node's modules and special arguments, e.g. to boot it in a NixOS VM test.
  inherit modulesFor specialArgsFor;
  # The top-level evaluation, given this lab (modules/top-level.nix).
  inherit top;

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
