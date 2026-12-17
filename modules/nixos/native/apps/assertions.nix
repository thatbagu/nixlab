# What's wrong with the native apps (modules/k8s/native-apps.nix), on
# every node: its build would otherwise go ahead with, say, no firewall
# rule for the gateway, or a NAS mount from nowhere.
#
# A plain value (not a NixOS module/import): default.nix calls this and
# merges the result itself, so the whole native-apps module still occupies
# one slot in the module system's import graph, as it did before the split
# (list/lines options such as networking.firewall.extraInputRules, which
# other modules also define, concatenate in that graph's order, not in
# textual order: splitting via `imports` would reshuffle it).
args@{ lib, nixidyEnv, ... }:

let
  shared = import ./common.nix args;
  inherit (shared) mine withEnv unitKnown;
in
lib.mkMerge [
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
  (lib.mkIf (mine != [ ]) {
    assertions = map (a: {
      assertion = unitKnown a;
      message = "nixlab.app ${a.name}: env and secretEnv go to the app's systemd service, but its nixos module has none named ${a.name}, nor one with its state (${lib.concatStringsSep ", " a.state}): name the app like its service, or set them in the module (systemd.services.<name>.environment)";
    }) withEnv;
  })
]
