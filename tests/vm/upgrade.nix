# NixOS VM test of upgrading from the previous release: its whole render is
# applied to a cluster for real, then the current render over it, the API
# server judging (server-side dry run, CRDs for real, like Argo CD applies
# them). Catches what only breaks on upgrade: a field that can't change on an
# existing object (a selector, a StatefulSet's volume templates, a Job's
# template), a CRD version still stored but no longer served.
#
# Webhook configurations are left out: their services don't run here.
{
  pkgs,
  mkTestLab,
  mkVmLab,
  testLib,
  vmNode,
  inputs,
  allLayersOff,
  testLabArgs,
}:

let
  previousVersion = "v0.35.0";
  previous = builtins.fetchTarball {
    url = "https://github.com/thatbagu/nixlab/archive/refs/tags/${previousVersion}.tar.gz";
    sha256 = "123sm96x9scnzqlgrrq8yiahy34fg3ldi91g29x6i7asnh2912cr";
  };
  # The previous release's code, with today's inputs (what changes between
  # releases is nixlab's own render; inputs have their own update checks).
  # mk-nixlab is in lib/build/ since the release after v0.32.0, in lib/
  # from v0.32.0 (before: system/): whichever the previous release has.
  previousMkNixlab =
    let
      build = "${previous}/lib/build/mk-nixlab.nix";
    in
    import (if builtins.pathExists build then build else "${previous}/lib/mk-nixlab.nix") {
      inherit inputs;
    };
  # Only the arguments that release takes: newer ones (secretsDir,
  # extraCatalog, ...) it would refuse.
  before =
    (previousMkNixlab (
      builtins.intersectAttrs (builtins.functionArgs previousMkNixlab) (testLabArgs { })
    )).nixidyEnv.environmentPackage;
  after = (mkTestLab { }).nixidyEnv.environmentPackage;

  # The cluster itself: k3s and nothing else.
  cluster = mkVmLab {
    overrides = allLayersOff;
  };
  k = "k3s kubectl";
  # The render applied to the cluster (apply-render.nix).
  apply = import ./apply-render.nix { inherit pkgs; };
in
testLib.mkVmTest {
  name = "nixlab-upgrade";
  nodeName = "tmaster";
  specialArgs = cluster.specialArgsFor "tmaster";

  node = {
    imports = [
      (vmNode cluster "tmaster" {
        memory = 3072;
        cores = 2;
        diskSize = 4096;
        persist = 8192;
        images = [ ];
      })
    ];
  };

  subtests = [
    {
      name = "k3s comes up";
      steps = [
        { waitForUnit = "k3s.service"; }
        { waitUntil = "${k} get nodes | grep -w Ready"; }
      ];
    }
    {
      name = "the previous release's render (${previousVersion}), applied for real";
      steps = [
        {
          succeed = "KUBECONFIG=/etc/rancher/k3s/k3s.yaml ${apply}/bin/apply-render ${before} yes";
          timeout = 900;
        }
      ];
    }
    {
      name = "the current render applies over it";
      steps = [
        {
          succeed = "KUBECONFIG=/etc/rancher/k3s/k3s.yaml ${apply}/bin/apply-render ${after} no";
          timeout = 900;
        }
      ];
    }
  ];
}
