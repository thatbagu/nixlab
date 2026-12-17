{
  lib,
  pkgs,
  derived,
  engine,
  hasSecrets,
  hasClusterKey,
  sopsKeyFile,
  secretFiles,
  ...
}:

with lib;
{
  sops.secrets.cluster_age_key = mkIf (hasClusterKey && hasSecrets) { };
  warnings =
    optional (derived.layers.gitops && hasSecrets && !hasClusterKey)
      "nixlab: the cluster decrypts its Secrets with the nodes' age key (secrets.yaml has no cluster_age_key), so anyone who can read the Secret sops-age in ${engine.sopsKey.namespace}, or who takes over the GitOps controller, can also decrypt secrets.yaml: the disk passphrase, the k3s token, the cluster SSH key, every WireGuard private key. Give the cluster its own key: nixlab secrets split-key, then commit and push (docs/secrets.md, \"The cluster's key\").";

  # The cluster's age key into the cluster, for the GitOps controller to
  # decrypt the Secrets with (platform/core/secrets.nix): Argo CD's KSOPS
  # reads it as keys.txt, Flux as a *.agekey entry. Only the key: the
  # Secrets themselves come through git. Runs at every boot; idempotent.
  systemd.services.nixlab-age-key = mkIf (derived.layers.gitops && hasSecrets) {
    description = "Place the SOPS age key in the cluster (for decrypting Secrets)";
    after = [ "k3s.service" ];
    wants = [ "k3s.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.kubectl ];
    environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = 30;
    };
    script =
      let
        inherit (engine.sopsKey) namespace entry;
        ns = namespace;
      in
      ''
        set -o pipefail
        until kubectl get --raw /readyz >/dev/null 2>&1; do
          echo "Waiting for the Kubernetes API..."
          sleep 5
        done
        kubectl get namespace ${ns} >/dev/null 2>&1 || kubectl create namespace ${ns}
        kubectl -n ${ns} create secret generic sops-age \
          --from-file=${entry}=${sopsKeyFile} --dry-run=client -o yaml \
          | kubectl apply --server-side --field-manager=nixlab-age-key --force-conflicts -f - >/dev/null
        echo "age key in place"
      '';
  };

  # Without GitOps: the master decrypts the Secrets with the cluster's key and
  # applies them (again whenever they change), once their namespaces exist
  # (k3s creates them from the auto-deploy directory).
  systemd.services.nixlab-k8s-secrets = mkIf (!derived.layers.gitops && hasSecrets) {
    description = "Decrypt and apply the Kubernetes Secrets";
    after = [ "k3s.service" ];
    wants = [ "k3s.service" ];
    wantedBy = [ "multi-user.target" ];
    restartTriggers = [ secretFiles ];
    path = with pkgs; [
      kubectl
      sops
      yq-go
    ];
    environment = {
      KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      SOPS_AGE_KEY_FILE = sopsKeyFile;
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = 30;
    };
    script = ''
      set -o pipefail
      until kubectl get --raw /readyz >/dev/null 2>&1; do
        echo "Waiting for the Kubernetes API..."
        sleep 5
      done
      for f in ${secretFiles}/*/*.yaml; do
        ns=$(basename "$(dirname "$f")")
        for _ in $(seq 120); do kubectl get namespace "$ns" >/dev/null 2>&1 && break; sleep 5; done
        # (Plaintext only in the tests.) Nothing decrypted touches a disk.
        if yq -e '.sops' "$f" >/dev/null 2>&1; then sops -d "$f"; else cat "$f"; fi \
          | kubectl apply --server-side --field-manager=nixlab-secrets --force-conflicts -f - >/dev/null
        echo "applied $ns/$(basename "$f" .yaml)"
      done
    '';
  };
}
