# Generic settings (the ones that don't need a dedicated area), typed
# vars.nix helpers, and the generated docs/reference pages.
{
  pkgs,
  lib,
  nixlabDeps,
  baseVars,
  mkNode,
  mkTestLab,
  allLayersOff,
  tools,
  labs,
}:

let
  # The tunnel to a VPS (a rathole client on the master).
  tunnelLab = mkTestLab {
    overrides.tunnel = {
      enable = true;
      server = "vps.example.com:2333";
    };
  };

  # The deployed apps (not nixidy's own app-of-apps entries).
  apps = env: lib.subtractLists [ "apps" "__bootstrap" ] (lib.attrNames env.config.applications);
  hasApp = env: name: lib.elem name (apps env);
  master = lab: lab.nixosConfigurations.tmaster.config;
  # docs/catalog.md, generated from catalog/ (catalog/_page.nix): its
  # "Built In" table, like lib/build/catalog-site.nix's own core entries,
  # needs the platform services too (lib/cluster/platform-services.nix: a
  # plain attrset, no args).
  catalogPage = pkgs.writeText "catalog.md" (
    import ../../catalog/_page.nix {
      inherit pkgs lib;
      inherit (nixlabDeps) handover interfaces;
      platformServices = import ../../lib/cluster/platform-services.nix;
    }
  );
  # docs/platform-services.md, generated from the platform services' own
  # docs fields (modules/k8s/platform/_page.nix).
  platformServicesPage =
    let
      nixlab = import ../../lib {
        inherit lib;
        inherit (nixlabDeps) handover interfaces;
      };
      pinOwners = import ../../lib/pin-owners.nix { inherit lib; };
      pinIndex = pinOwners.definitions {
        decisions = import ../../pins/default.nix;
        catalogDirs = [ ../../catalog ];
      };
    in
    pkgs.writeText "platform-services.md" (
      import ../../modules/k8s/platform/_page.nix {
        inherit lib pinIndex;
        inherit (nixlab.platformServices) services;
        inherit (nixlab) strings;
        platformDocs = labs.default.nixidyEnv.config.docs.services;
        inherit (labs.default.vars._nixlab.derived) namespaces;
      }
    );
  # docs/interfaces.md, generated from the interfaces' own docs fields
  # (modules/core/_page.nix), through nixlab.interfaces.
  interfacesPage =
    let
      nixlab = import ../../lib {
        inherit lib;
        inherit (nixlabDeps) handover interfaces;
      };
    in
    pkgs.writeText "interfaces.md" (
      import ../../modules/core/_page.nix {
        inherit lib;
        inherit (nixlab) interfaces strings;
      }
    );
  cliReferencePage =
    let
      nodeLab = mkTestLab {
        overrides.backups = {
          enable = true;
          target = "s3://b@us-east-1/x";
          apps.enable = true;
        };
      };
      nodeCli = lib.findFirst (
        p: (p.name or "") == "nixlab"
      ) null nodeLab.nixosConfigurations.tmaster.config.environment.systemPackages;
    in
    pkgs.writeText "cli.md" (
      (import ../../tools/cli.nix { inherit pkgs; }).referencePage {
        workstation = tools.nixlab.commands;
        node = nodeCli.commands;
      }
    );
  # A check running promtool's unit tests (promtool/lib.nix).
  promtoolRules = (import ../promtool/lib.nix).check pkgs;
  # The images a lab's Helm charts render without a digest, as they render
  # them (before pin-chart-images: modules/k8s/nixidy.nix), each with the
  # chart that renders it ("<repo>/<chart>"; the first by name when several
  # do): what pins/default.nix pins as the charts' images (`nix run .#fix`
  # reads it from the renders' checks, as chartImages). Not those that run
  # by tag (byDigest = false).
  chartImagesOf =
    lab:
    let
      inherit (import ../../lib/images.nix { inherit lib; }) objectImages runsByTag;
      inherit (lab.nixidyEnv) config;
      # Each chart by its derivation name: its name in charts.<repo>.<chart>.
      chartNames = lib.listToAttrs (
        lib.concatLists (
          lib.mapAttrsToList (
            repo:
            lib.mapAttrsToList (
              chart: drv: {
                inherit (drv) name;
                value = "${repo}/${chart}";
              }
            )
          ) config.nixidy.charts
        )
      );
      pairs = lib.concatMap (
        r:
        map
          (image: {
            inherit image;
            chart = chartNames.${r.chart.name} or r.chart.name;
          })
          (lib.filter (i: !lib.hasInfix "@sha256:" i && !runsByTag i) (lib.concatMap objectImages r.objects))
      ) (lib.concatMap (app: lib.attrValues app.helm.releases) (lib.attrValues config.applications));
    in
    lib.foldl' (
      acc: p:
      if acc ? ${p.image} && acc.${p.image} <= p.chart then acc else acc // { ${p.image} = p.chart; }
    ) { } pairs;
  # A rendered object of an app, by kind and name (null if there's none).
  object =
    lab: app: kind: name:
    lib.findFirst (
      o: o.kind == kind && o.metadata.name == name
    ) null lab.nixidyEnv.config.applications.${app}.objects;

  # An app that declares its own namespace (e.g. for Pod Security labels), and
  # extraSecrets into it and into a namespace nobody declares.
  foreignLabArgs = {
    extraAppModules = [
      {
        applications.myapp = {
          namespace = "myapp";
          resources.namespaces.myapp.metadata.labels."pod-security.kubernetes.io/enforce" = "baseline";
        };
      }
    ];
    extraSecrets = [
      {
        namespace = "myapp";
        secretName = "myapp-credentials";
        secretKey = "api-key";
        sopsSecretName = "myapp_api_key";
      }
      {
        namespace = "other";
        secretName = "other-credentials";
        secretKey = "api-key";
        sopsSecretName = "myapp_api_key";
      }
    ];
  };
  foreignLab = mkTestLab foreignLabArgs;

  # Every Kubernetes Secret delivered, as text: "<ns>/<name>" with its keys,
  # their values' names and its literal values ("KEY: \"value\""), for
  # checking what a setup delivers (platform/core/secrets.nix).
  secretsScriptOf =
    env:
    lib.concatMapStrings (
      s:
      "${s.namespace}/${s.secretName} (${s.file}): ${
        lib.concatStringsSep " " (s.keys ++ lib.attrValues s.legacy)
      }\n"
      + lib.concatStrings (lib.mapAttrsToList (k: v: "  ${k}: ${builtins.toJSON v}\n") s.literals)
    ) env.config.nixlab.secrets.declared;
  secretsScript = lab: secretsScriptOf lab.nixidyEnv;
  # vars.nix through its typed options (modules/vars: { vars,
  # extraVarsModules }, its catalog nixlab's with extraCatalog): .vars,
  # .check and .warnings.
  typeVars =
    {
      extraCatalog ? null,
      ...
    }@args:
    import ../../modules/vars {
      inherit lib;
      # options.nix's aspect enums (dns.provider, sso.provider,
      # gitops.engine, network.stack) read nixlab.core directly (not
      # nixlab.interfaces): the same object mkNixlab gives
      # (lib/build/mk-nixlab.nix).
      nixlab =
        (import ../../lib {
          inherit lib extraCatalog;
          inherit (nixlabDeps) handover interfaces;
        })
        // {
          inherit (nixlabDeps) core;
        };
    } (removeAttrs args [ "extraCatalog" ]);
  # vars.nix as typed settings, the way mkNixlab hands them to the modules
  # (userVars); typedVarsWith: with your catalog entries (extraCatalog).
  typedVarsWith = extraCatalog: vars: (typeVars { inherit vars extraCatalog; }).vars;
  typedVars = typedVarsWith null;
  # A whole vars.nix -> internal settings, the way the modules see them;
  # k8sVars: baseVars with these overrides.
  derivedOf = vars: (typedVars vars)._nixlab.derived;
  k8sVars = overrides: derivedOf (lib.recursiveUpdate baseVars overrides);

  variants = {
    default = { };
    no-cloudflare.overrides = {
      cloudflare.enable = false;
      domain = "home.arpa";
    };
    # Every layer off: k3s on NixOS and nothing else.
    minimal.overrides = allLayersOff;
    # Just the platform: no built-in apps.
    core-only.overrides.backups.enable = true;
    continuous = {
      overrides = {
        autoUpgrade = {
          mode = "continuous";
          pollSeconds = 30;
        };
        monitoring.enable = true;
      };
    };
    power.overrides = {
      ups = {
        enable = true;
        node = "tmaster";
      };
      nodes.tmaster.address = "192.168.1.10";
      nodes.tworker.wakeOnLan = {
        interface = "enp1s0";
        mac = "aa:bb:cc:dd:ee:ff";
      };
    };
    tailscale.overrides.tailscale = {
      enable = true;
      loginServer = "https://headscale.example.org";
    };
    # The template's layout: a node's key differs from its hostname. Settings
    # naming it (nas.node, ups.node, Tailscale's default routers) use the key.
    renamed-node = {
      overrides = {
        tailscale.enable = true;
        nas = {
          enable = true;
          node = "tmaster";
          pool = {
            layout = "single";
            disks = [ "/dev/sdb" ];
          };
        };
        ups = {
          enable = true;
          node = "tmaster";
        };
      };
      replace.nodes.tmaster = mkNode "mybox" true { address = "192.168.1.10"; };
    };
  };
in
{
  inherit
    tunnelLab
    apps
    hasApp
    master
    catalogPage
    platformServicesPage
    interfacesPage
    cliReferencePage
    promtoolRules
    chartImagesOf
    object
    foreignLabArgs
    foreignLab
    secretsScriptOf
    secretsScript
    typeVars
    typedVarsWith
    typedVars
    derivedOf
    k8sVars
    variants
    ;
}
