# NixOS VM test of the bare minimum: every layer off (no Argo CD, MetalLB,
# ingress, cert-manager, Longhorn, Pi-hole, VPN), just k3s on NixOS. An app
# made with nixlab.webApp is deployed by k3s itself, from its auto-deploy
# directory, and must answer over HTTP.
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
  allLayersOff,
}:

let
  images = import ./images.nix { inherit pkgs; };
  lab = mkVmLab {
    overrides = allLayersOff;
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "whoami";
          image = "docker.io/traefik/whoami:v1.11.0";
          port = 80;
          host = null;
        }
      )
    ];
  };
  k = "k3s kubectl";
in
testLib.mkVmTest {
  name = "nixlab-minimal";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";

  node = {
    imports = [
      (vmNode lab "tmaster" {
        cores = 2;
        diskSize = 4096;
        persist = 8192;
        images = builtins.attrValues images.vm-minimal;
      })
    ];
    environment.systemPackages = [ pkgs.curl ];
  };

  subtests = [
    {
      name = "k3s comes up with its own load balancer and storage";
      steps = [
        { waitForUnit = "k3s.service"; }
        { waitUntil = "${k} get nodes | grep -w Ready"; }
        {
          desc = "k3s' local-path storage runs (Longhorn is off)";
          waitUntil = "${k} -n kube-system rollout status deploy/local-path-provisioner --timeout=10s";
        }
        {
          desc = "the kubelet stops pods gracefully on shutdown (its live config)";
          succeed = "${k} get --raw /api/v1/nodes/tmaster/proxy/configz | grep -c '\"shutdownGracePeriod\":\"1m0s\"' >/dev/null";
        }
      ];
    }
    {
      name = "k3s deploys the app from its auto-deploy directory (no Argo CD)";
      steps = [
        { succeed = "test -e /var/lib/rancher/k3s/server/manifests/nixlab-whoami.yaml"; }
        {
          waitUntil = "${k} -n whoami rollout status deploy/whoami --timeout=10s";
          timeout = 600;
        }
        {
          waitUntil = "curl -sf http://$(${k} -n whoami get svc whoami -o jsonpath='{.spec.clusterIP}')/ | grep -c 'Hostname: whoami' >/dev/null";
          timeout = 120;
        }
        # Once k3s has applied its auto-deploy directory (the app runs): each
        # namespace on its own, as kubectl fails if any one is missing.
        {
          desc = "nothing of the platform is installed";
          succeed = ''
            for ns in argocd longhorn-system metallb-system pihole-system wireguard-system; do
              if out=$(${k} get namespace $ns 2>&1); then echo "$ns exists"; exit 1; fi
              grep -c NotFound <<<"$out" >/dev/null || exit 1
            done
          '';
        }
      ];
    }
  ];

  onFailure = [
    "ls -la /var/lib/rancher/k3s/server/manifests/"
    "${k} get pods -A -o wide"
    "${k} -n kube-system get addons"
    "journalctl -u k3s --no-pager | grep -i 'nixlab-whoami' | tail -20"
  ];
}
