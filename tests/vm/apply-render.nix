# Runs inside the upgrade VM test (upgrade.nix): a whole render applied to
# the cluster, for real or as a server-side dry run, the API server judging.
# k3s may still be starting: it waits for the API server's /readyz, waits
# out CRDs without a status yet, and tries an apply again when the API
# server drops the connection, a bounded number of times (kube-helpers.nix).
# Usage: apply-render <rendered env dir> <for real: yes|no>
# (kubectl: a fake one in its sandbox test, tests/unit/vm-helpers.nix.)
{
  pkgs,
  kubectl ? pkgs.kubectl,
}:

pkgs.writeShellApplication {
  name = "apply-render";
  runtimeInputs = [
    kubectl
  ]
  ++ (with pkgs; [
    coreutils
    findutils
    gnugrep
    gnused
    gawk
  ]);
  text = ''
    # apply-render <env> <for real: yes|no>
    ENV=$1 real=$2
    ${import ./kube-helpers.nix}
    # The API server ready first.
    wait_ready
    mapfile -t crds < <(find -L "$ENV" -name 'CustomResourceDefinition-*.yaml' | sort)
    # CRDs for real either way (Argo CD applies them first).
    for f in "''${crds[@]}"; do kube apply --server-side --force-conflicts -f "$f" >/dev/null || { echo "CRD ''${f#"$ENV"/} rejected" >&2; exit 1; }; done
    wait_established 120 "''${crds[@]/#/-f}" >/dev/null
    mapfile -t namespaces < <(grep -RhoE '^  namespace: [a-z0-9-]+' "$ENV" | awk '{print $2}' | sort -u)
    ns_file=$(mktemp)
    for ns in "''${namespaces[@]}"; do
      kubectl create namespace "$ns" --dry-run=client -o yaml >"$ns_file"
      kube apply -f "$ns_file" >/dev/null
    done
    dry=(); [[ $real == yes ]] || dry=(--dry-run=server)
    errors=0 count=0
    while IFS= read -r f; do
      count=$((count + 1))
      if ! out=$(kube apply "''${dry[@]}" --server-side --force-conflicts -f "$f" 2>&1); then
        # A changed Job: checked as a new object (kube-helpers.nix).
        if [[ $(basename "$f") == Job-* && $out == *"field is immutable"* ]] && job_as_new "$f"; then
          continue
        fi
        echo "''${f#"$ENV"/}: $out" >&2
        errors=$((errors + 1))
      fi
    # (Not KSOPS' Kustomize files or encrypted Secrets: they aren't
    # objects as they are, see validate.nix.)
    done < <(find -L "$ENV" -name '*.yaml' ! -name 'CustomResourceDefinition-*' ! -name '*WebhookConfiguration-*' ! -name kustomization.yaml ! -name ksops.yaml | sort \
      | while IFS= read -r f; do grep -q '^sops:' "$f" || echo "$f"; done)
    echo "''${#crds[@]} CRDs, $count objects, $errors rejected"
    [[ $errors -eq 0 ]]
  '';
}
