# The test labs: a small fake homelab (two nodes, two VPN users, example
# secrets) and variants of it, each made with the same mkNixlab your real
# config uses (the template's vars.nix has only placeholders); the setups the
# VM tests start from; and helpers for reading a lab. tests/default.nix hands
# every name this returns to the test files that ask for it.
#
# Split by area (each file below is a function of the base fixtures and
# helpers it needs): base.nix (shared fixtures), cluster.nix (node
# topology), network.nix (pod network, exposure, gateway, auth), storage.nix,
# gitops.nix (Argo CD/Flux, monitoring), catalog.nix, native.nix (native
# apps) and settings.nix (everything else, typed vars.nix and docs pages).
{
  pkgs,
  mkNixlab,
  mkFlake,
  mkTools,
  testLib,
}:

let
  inherit (pkgs) lib;

  base = import ./base.nix {
    inherit
      pkgs
      mkNixlab
      mkTools
      testLib
      ;
  };
  inherit (base)
    nixlabDeps
    templateVars
    templateSecretsData
    tools
    testImages
    mkNode
    baseVars
    testSecrets
    testLabArgs
    mkTestLab
    renders
    refused
    hostRefused
    mkVmLab
    kubeTwin
    twins
    coreInputs
    coreParity
    vmNode
    soloMaster
    whoamiApp
    authApps
    nativeApp
    whoamiNative
    allLayersOff
    gatewayVmApp
    s3AppBackups
    ;

  cluster = import ./cluster.nix {
    inherit
      mkNode
      soloMaster
      gatewayVmApp
      allLayersOff
      ;
  };
  inherit (cluster)
    singleNode
    renamedNodes
    haNode
    haOverrides
    multinodeOverrides
    singleVm
    ;

  network = import ./network.nix {
    inherit
      lib
      allLayersOff
      whoamiApp
      nativeApp
      authApps
      testImages
      gatewayVmApp
      baseVars
      ;
  };
  inherit (network)
    ssoVmOverrides
    ssoAutheliaVmOverrides
    ssoKanidmVmOverrides
    gatewayVmOverrides
    exposureApps
    statusPageVm
    authVm
    ;

  storage = import ./storage.nix { inherit allLayersOff s3AppBackups testImages; };
  inherit (storage) longhornVmOverrides appBackupsVm;

  gitops = import ./gitops.nix { inherit allLayersOff gatewayVmApp; };
  inherit (gitops) allChannels bootstrapVm;

  catalog = import ./catalog.nix {
    inherit
      lib
      kubeTwin
      mkTestLab
      soloMaster
      ;
  };
  inherit (catalog) catalogTwin catalogKube;

  native = import ./native.nix {
    inherit
      lib
      testImages
      nativeApp
      whoamiNative
      whoamiApp
      soloMaster
      s3AppBackups
      mkTestLab
      tools
      allLayersOff
      ;
  };
  inherit (native) nativeSingle nativeAppVm nativeNextcloudLab;

  # Configuration variants: each must render and its master must evaluate.
  variants =
    cluster.variants
    // network.variants
    // storage.variants
    // gitops.variants
    // catalog.variants
    // native.variants
    // settings.variants;
  labs = builtins.mapAttrs (_: mkTestLab) variants;

  settings = import ./settings.nix {
    inherit
      pkgs
      lib
      nixlabDeps
      baseVars
      mkNode
      mkTestLab
      allLayersOff
      tools
      labs
      ;
  };
  inherit (settings)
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
    ;
in
{
  inherit
    templateVars
    templateSecretsData
    tools
    baseVars
    testImages
    mkNode
    whoamiApp
    authApps
    s3AppBackups
    typeVars
    typedVarsWith
    typedVars
    testSecrets
    testLabArgs
    mkTestLab
    renders
    refused
    hostRefused
    mkVmLab
    kubeTwin
    twins
    catalogTwin
    catalogKube
    coreInputs
    coreParity
    vmNode
    soloMaster
    singleNode
    nativeSingle
    nativeApp
    whoamiNative
    renamedNodes
    allLayersOff
    ssoVmOverrides
    ssoAutheliaVmOverrides
    ssoKanidmVmOverrides
    gatewayVmOverrides
    gatewayVmApp
    exposureApps
    statusPageVm
    authVm
    nativeAppVm
    singleVm
    haNode
    haOverrides
    multinodeOverrides
    longhornVmOverrides
    bootstrapVm
    appBackupsVm
    allChannels
    variants
    labs
    nativeNextcloudLab
    tunnelLab
    apps
    hasApp
    master
    catalogPage
    platformServicesPage
    interfacesPage
    cliReferencePage
    chartImagesOf
    object
    promtoolRules
    foreignLabArgs
    foreignLab
    secretsScriptOf
    secretsScript
    derivedOf
    k8sVars
    ;
}
