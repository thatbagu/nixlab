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
  k,
  mkTestLab,
  mkVmLab,
  mkVmTest,
  vmNode,
  inputs,
  allLayersOff,
  testLabArgs,
}:

let
  inherit (pkgs) lib;
  previousVersion = "v0.41.0";
  previous = builtins.fetchTarball {
    url = "https://github.com/nixlab-sh/nixlab/archive/refs/tags/${previousVersion}.tar.gz";
    sha256 = "12alqadygvr14q3j9kp8083pcabjsqgk744mmmnpd5hivklc745z";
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
  # Settings renames since the architecture rewrite started giving each
  # feature its own aspect folder (docs/architecture-direction.md): each
  # introduced a strict submodule refusing the old top-level setting
  # outright (not just an unknown one it could warn about and ignore), so
  # a previous release still on the old name would refuse today's
  # baseVars.<aspect> wholesale. `introducedIn` is the first release whose
  # own vars.nix already has the new name (`git tag --contains <the
  # rename's commit>`, oldest); only while ${previousVersion} predates
  # that release does its build still need the setting reset to its
  # defaults (`replace`) and the old name given back with today's value
  # (`giveback`) - once the previous release catches up, its entry here
  # stops doing anything on its own, with no edit needed.
  renames = [
    {
      introducedIn = "v0.40.0"; # dns.enable/dns.node/dns.address (#537)
      replace.dns = { };
      giveback = {
        pihole.enable = true;
        piholeIp = "192.168.1.250";
      };
    }
    {
      # gateway.implementation isn't given back either side: both default
      # to "traefik".
      introducedIn = "v0.40.0"; # gateway.address (#544)
      replace.gateway = { };
      giveback.nginxIp = "192.168.1.193";
    }
    {
      introducedIn = "v0.40.0"; # vpn.address (#558)
      replace.vpn = { };
      giveback.wireguardIp = "192.168.1.194";
    }
  ];
  stillOnOldName =
    rename:
    lib.versionOlder (lib.removePrefix "v" previousVersion) (lib.removePrefix "v" rename.introducedIn);
  activeRenames = builtins.filter stillOnOldName renames;
  before =
    (previousMkNixlab (
      builtins.intersectAttrs (builtins.functionArgs previousMkNixlab) (testLabArgs {
        overrides = lib.foldl' lib.recursiveUpdate { } (map (r: r.giveback) activeRenames);
        replace = lib.foldl' lib.recursiveUpdate { } (map (r: r.replace) activeRenames);
      })
    )).nixidyEnv.environmentPackage;
  after = (mkTestLab { }).nixidyEnv.environmentPackage;

  # The cluster itself: k3s and nothing else.
  cluster = mkVmLab {
    overrides = allLayersOff;
  };
  # The render applied to the cluster (apply-render.nix).
  apply = import ./apply-render.nix { inherit pkgs; };
in
mkVmTest {
  name = "nixlab-upgrade";
  lab = cluster;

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
