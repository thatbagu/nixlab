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
  previousVersion = "v0.38.2";
  previous = builtins.fetchTarball {
    url = "https://github.com/nixlab-sh/nixlab/archive/refs/tags/${previousVersion}.tar.gz";
    sha256 = "01b41w9scmpl957cv56spmjd0ck9cbrli1nlpjqwjfzjcnhanqdc";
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
  # extraCatalog, ...) it would refuse. ${previousVersion} doesn't know
  # the DNS aspect's rename (dns.enable/dns.node/dns.address), the
  # gateway aspect's (gateway.address) or the VPN's (vpn.address, this
  # release: docs/architecture-direction.md): its own `dns` only has
  # provider/dnssec, its own `gateway` only has `node`, and its own `vpn`
  # has no `address` (strict submodules, refusing an unknown field
  # outright, not just an unknown top-level setting they could warn about
  # and ignore), so `replace` drops today's baseVars.dns, .gateway and
  # .vpn wholesale (back to their defaults: provider/dnssec, node, and
  # enable/node/subnet/groups, unchanged either way) and `overrides` gives
  # them back pihole.enable/piholeIp, nginxIp and wireguardIp, for the
  # same values. gateway.implementation isn't overridden either side: both
  # default to "traefik".
  before =
    (previousMkNixlab (
      builtins.intersectAttrs (builtins.functionArgs previousMkNixlab) (testLabArgs {
        overrides = {
          pihole.enable = true;
          piholeIp = "192.168.1.250";
          nginxIp = "192.168.1.193";
          wireguardIp = "192.168.1.194";
        };
        replace = {
          dns = { };
          gateway = { };
          vpn = { };
        };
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
