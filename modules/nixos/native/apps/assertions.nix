# What's wrong with the native apps (modules/k8s/native-apps.nix), on
# every node: its build would otherwise go ahead with, say, no firewall
# rule for the gateway, or a NAS mount from nowhere.
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  shared = import ./common.nix {
    inherit
      lib
      nixlab
      config
      pkgs
      hostname
      nixidyEnv
      userVars
      derived
      secretsDir
      ;
  };
  inherit (shared) mine withEnv unitKnown;
in
{
  imports = [
    {
      assertions = [
        {
          assertion = (nixidyEnv.config.nixlab.chartClaimErrors or [ ]) == [ ];
          message = "nixlab: please fix your chart apps' volumes:\n${
            lib.concatMapStrings (e: "  - ${e}\n") (nixidyEnv.config.nixlab.chartClaimErrors or [ ])
          }";
        }
        {
          assertion = nixidyEnv.config.nixlab.nativeAppErrors == [ ];
          message = "nixlab: please fix your native apps:\n${
            lib.concatMapStrings (e: "  - ${e}\n") nixidyEnv.config.nixlab.nativeAppErrors
          }";
        }
      ];
    }
  ];

  config = lib.mkIf (mine != [ ]) {
    assertions = map (a: {
      assertion = unitKnown a;
      message = "nixlab.app ${a.name}: env and secretEnv go to the app's systemd service, but its nixos module has none named ${a.name}, nor one with its state (${lib.concatStringsSep ", " a.state}): name the app like its service, or set them in the module (systemd.services.<name>.environment)";
    }) withEnv;
  };
}
