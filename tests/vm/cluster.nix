# NixOS VM test: boots the real master configuration (the same modules
# `colmena apply` deploys) and checks, on its own k3s:
# - the cluster's Secrets come encrypted through the render: KSOPS (as Argo
#   CD's repo server runs it) decrypts them with the age key the master
#   placed, and no decrypted value leaks (not in the render or an annotation)
# - argocd-bootstrap installs a working Argo CD and the parent app, once,
#   then goes on to Longhorn's first sync (which can't finish without git)
# - every rendered object is accepted by the API server
# - an app made with nixlab.webApp runs and answers HTTP
#
# The VM has no internet, so container images are fetched by Nix (pinned in
# images.nix) and preloaded into k3s.
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
}:

let
  images = import ./images.nix { inherit pkgs; };

  lab = mkVmLab {
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "whoami";
          # By tag: images preloaded into k3s keep their tag, not the registry digest.
          image = "docker.io/traefik/whoami:v1.11.0";
          port = 80;
          host = null;
        }
      )
    ];
  };
  env = lab.nixidyEnv.environmentPackage;
  applySecrets = import ./apply-secrets.nix { inherit pkgs; };

  validate = import ./validate.nix { inherit pkgs; };
  k = "k3s kubectl";
in
testLib.mkVmTest {
  name = "nixlab-cluster";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";

  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 4;
        diskSize = 8192;
        persist = 16384;
        images = builtins.attrValues images.vm-cluster;
      })
    ];

    # argocd-bootstrap applies the render itself: by tag, like the images.
    modules.k8s.stripImageDigests = true;
    environment.systemPackages = [
      pkgs.curl
      pkgs.sops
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
      name = "the cluster's Secrets come encrypted through the render, decrypted by KSOPS";
      steps = [
        {
          desc = "the master placed the age key where Argo CD's KSOPS reads it";
          waitForUnit = "nixlab-age-key.service";
        }
        { succeed = "${k} -n argocd get secret sops-age"; }
        # Argo CD would sync this from git (unreachable here): build it as
        # its repo server does.
        { succeed = "${applySecrets}/bin/apply-secrets ${env}/nixlab-secrets"; }
        { succeed = "${k} -n pihole-system get secret pihole-admin"; }
        { succeed = "${k} -n wireguard-system get secret wireguard-secrets"; }
        {
          desc = "the value is the decrypted one from tests/vm/secrets/k8s";
          succeed = "[ \"$(${k} -n pihole-system get secret pihole-admin -o jsonpath='{.data.password}' | base64 -d)\" = test-pihole ]";
        }
      ];
    }
    {
      name = "no decrypted value leaks";
      steps = [
        # Every value of the test Secrets (fake, test-only), decrypted, except
        # ones that are also names in their readable parts.
        {
          succeed = "for f in $(find -L ${env}/nixlab-secrets/secrets -name '*.yaml'); do ${pkgs.yq-go}/bin/yq 'del(.stringData) | del(.data) | del(.sops)' $f; done > /tmp/names";
        }
        {
          succeed = "for f in $(find -L ${env}/nixlab-secrets/secrets -name '*.yaml'); do SOPS_AGE_KEY_FILE=/persist/etc/sops-nix/keys.txt sops -d --output-type json $f | ${pkgs.jq}/bin/jq -r '.stringData[]? | strings | select(length >= 6)'; done | sort -u | while read -r v; do grep -qF -- \"$v\" /tmp/names || printf '%s\\n' \"$v\"; done > /tmp/values";
        }
        { succeed = "[ \"$(wc -l < /tmp/values)\" -gt 5 ]"; }
        {
          desc = "not in the render (it carries only ciphertext)";
          succeed = "! grep -rqFf /tmp/values ${env}/";
        }
        {
          desc = "no copy of the data in a last-applied annotation";
          succeed = "[ -z \"$(${k} -n pihole-system get secret pihole-admin -o jsonpath='{.metadata.annotations.kubectl\\.kubernetes\\.io/last-applied-configuration}')\" ]";
        }
      ];
    }
    {
      name = "argocd-bootstrap installs Argo CD and the parent app";
      steps = [
        # (The unit itself stays busy: it then waits for Longhorn's first
        # sync, which can't happen without the git repository.)
        {
          desc = "it gets as far as Longhorn's first sync";
          waitUntil = "journalctl -u argocd-bootstrap.service | grep -c 'Syncing Longhorn for the first time' >/dev/null";
          timeout = 600;
        }
        {
          waitUntil = "${k} -n argocd rollout status deploy/argocd-server --timeout=10s";
          timeout = 600;
        }
        {
          waitUntil = "${k} -n argocd rollout status deploy/argocd-repo-server --timeout=10s";
          timeout = 600;
        }
        {
          waitUntil = "${k} -n argocd rollout status statefulset/argocd-application-controller --timeout=10s";
          timeout = 600;
        }
        { succeed = "${k} -n argocd get application apps"; }
        {
          desc = "Argo CD reconciles it (the placeholder repo is unreachable here; any reconcile proves Argo works)";
          waitUntil = "test -n \"$(${k} -n argocd get application apps -o jsonpath='{.status.reconciledAt}')\"";
        }
      ];
    }
    {
      name = "bootstrap installs Argo CD only once, and finishes Longhorn's first sync";
      steps = [
        { succeed = "systemctl restart --no-block argocd-bootstrap.service"; }
        {
          desc = "run again: Longhorn never synced, so it goes back to that, without reinstalling Argo CD";
          waitUntil = "journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -p InvocationID --value argocd-bootstrap.service) | grep -c 'Syncing Longhorn for the first time' >/dev/null";
          timeout = 120;
        }
        {
          succeed = "! journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -p InvocationID --value argocd-bootstrap.service) | grep -q 'Installing Argo CD'";
        }
      ];
    }
    {
      name = "every rendered object is accepted by the API server";
      steps = [ { succeed = "KUBECONFIG=/etc/rancher/k3s/k3s.yaml ${validate}/bin/validate ${env}"; } ];
    }
    {
      name = "a nixlab.webApp app runs and answers HTTP";
      steps = [
        { succeed = "for f in ${env}/whoami/*.yaml; do ${k} apply -f $f; done"; }
        { waitUntil = "${k} -n whoami rollout status deploy/whoami --timeout=10s"; }
        {
          waitUntil = "curl -sf http://$(${k} -n whoami get svc whoami -o jsonpath='{.spec.clusterIP}')/ | grep -c 'Hostname: whoami' >/dev/null";
          timeout = 120;
        }
      ];
    }
  ];
}
