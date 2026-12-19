# Everything `nix flake check` tests, in Nix. This file only puts it together:
#   labs/      the test labs (a fake homelab and its variants) and their helpers
#   lib.nix    tests as data (VM and sandbox tests), and expect/is for assertions
#   unit/      every check that doesn't boot a VM, one file per area
#   vm/        the NixOS VM tests (vm/default.nix registers them)
#   generate/  tests derived from definitions, and the index of what tests
#              what (lib.testIndex; index.nix: the hand-written checks')
# A test file is a function of the names it needs, from labs/, lib.nix and
# the flake (pkgs, lib, mkTestLab, labs, expect, is, callTest, ...), and
# returns checks by name. A file added to unit/ is picked up by itself.
# Returns { checks; index; coverage; unmapped; } (flake.nix: checks, and
# lib.testIndex, lib.testCoverage, lib.testIndexUnmapped).
{
  inputs,
  pkgs,
  mkNixlab,
  mkFlake,
  mkTools,
}:

let
  inherit (pkgs) lib;
  testLib = import ./lib.nix { inherit pkgs; };
  testLabs = import ./labs {
    inherit
      pkgs
      mkNixlab
      mkFlake
      mkTools
      testLib
      ;
  };
  inherit (testLabs) labs master;

  # What a test file can ask for by name.
  scope = testLabs // {
    inherit
      inputs
      pkgs
      lib
      mkNixlab
      mkFlake
      mkTools
      testLib
      ;
    inherit (testLib) expect is;
    inherit callTest;
  };
  # A test file, given the names it asks for from scope, and args (which
  # take precedence: what differs between two tests from one file).
  callTest =
    file: args:
    import file (builtins.intersectAttrs (builtins.functionArgs (import file)) scope // args);
  unitTests = lib.mapAttrsToList (file: _: callTest ./unit/${file} { }) (
    lib.filterAttrs (file: type: type == "regular" && lib.hasSuffix ".nix" file) (
      builtins.readDir ./unit
    )
  );

  # Every variant renders, with no Ingress (nginx is gone), no Bitnami
  # image (no longer maintained), and no Job that stays forever: each Job
  # (a CronJob's too) has ttlSecondsAfterFinished, but a chart's Helm hooks
  # (their GitOps engine deletes or keeps them on purpose:
  # gitops/flux/app.nix) and an app's takeover (kept once done, so it isn't
  # run again while the app has its volumes: modules/apps/handover/app.nix). Nor a CronJob whose run can stall forever: each
  # has activeDeadlineSeconds (with concurrencyPolicy Forbid, one hung run
  # would hold every later one). One check per variant, so no process
  # holds every render at once.
  renders = lib.mapAttrs' (
    name: lab:
    lib.nameValuePair "render-${name}" (
      pkgs.runCommand "render-${name}"
        {
          r = lab.nixidyEnv.environmentPackage;
          nativeBuildInputs = [ pkgs.yq-go ];
        }
        ''
          if grep -RlE '^kind: Ingress$' "$r"; then echo "Ingress in the files above"; exit 1; fi
          if grep -Rl bitnami "$r"; then echo "Bitnami in the files above"; exit 1; fi
          forever=$(find -L "$r" -name '*.yaml' -exec yq ea --no-doc '
            select(
              (.kind == "Job" and .metadata.annotations["helm.sh/hook"] == null and .metadata.labels["nixlab.dev/handover"] != "take-over" and .spec.ttlSecondsAfterFinished == null)
              or (.kind == "CronJob" and .spec.jobTemplate.spec.ttlSecondsAfterFinished == null)
            ) | .kind + " " + .metadata.namespace + "/" + .metadata.name' {} +)
          if [ -n "$forever" ]; then printf '%s\n' "$forever" "Jobs without ttlSecondsAfterFinished (above)"; exit 1; fi
          stalling=$(find -L "$r" -name '*.yaml' -exec yq ea --no-doc '
            select(.kind == "CronJob" and .metadata.annotations["helm.sh/hook"] == null and .spec.jobTemplate.spec.activeDeadlineSeconds == null)
            | .kind + " " + .metadata.namespace + "/" + .metadata.name' {} +)
          if [ -n "$stalling" ]; then printf '%s\n' "$stalling" "CronJobs without activeDeadlineSeconds (above)"; exit 1; fi
          ln -s "$r" $out
        ''
    )
  ) labs;

  # Every variant's master evaluates (forcing the whole configuration without
  # building it); the default master and worker build completely (host-*,
  # so the default lab has no eval- check).
  evals = lib.mapAttrs' (
    name: lab:
    lib.nameValuePair "eval-${name}"
      # Evaluation only: without its string context, the derivation path doesn't
      # make this check depend on (and so build) the whole system.
      (
        pkgs.writeText "eval-${name}" (
          builtins.unsafeDiscardStringContext (master lab).system.build.toplevel.drvPath
        )
      )
  ) (removeAttrs labs [ "default" ]);
  hosts = {
    host-master = labs.default.nixosConfigurations.tmaster.config.system.build.toplevel;
    host-worker = labs.default.nixosConfigurations.tworker.config.system.build.toplevel;
  };

  # Merges the files' checks; two checks of the same name are an error, not
  # one silently replacing the other.
  merge = lib.foldl' (
    all: checks:
    let
      twice = builtins.attrNames (builtins.intersectAttrs all checks);
    in
    if twice == [ ] then all // checks else throw "checks defined twice: ${toString twice}"
  ) { };
  handWritten = merge (
    [
      renders
      evals
      hosts
    ]
    ++ unitTests
    ++ [ (callTest ./vm { }) ]
  );
  generated = import ./generate {
    inherit
      lib
      labs
      pkgs
      testLib
      ;
    inherit (testLabs)
      mkTestLab
      baseVars
      derivedOf
      mkVmLab
      vmNode
      allLayersOff
      ;
    handWritten = builtins.attrNames handWritten;
  };
in
{
  checks = merge [
    handWritten
    generated.checks
  ];
  inherit (generated) index coverage unmapped;
}
