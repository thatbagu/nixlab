# Runs inside the VM tests: every rendered object must be accepted by the API
# server (server-side dry run; CRDs and namespaces are created for real first).
# The encrypted Secrets and KSOPS' Kustomize files aren't objects as they are:
# they're checked by decrypting them (apply-secrets.nix).
# On a slow runner it waits for the API server, waits out CRDs without a
# status yet, tries again when the connection drops, and checks a Job the
# cluster already runs differently as a new object (kube-helpers.nix).
# Usage: validate <rendered env dir>
# (kubectl: a fake one in its sandbox test, tests/unit/vm-helpers.nix.)
{
  pkgs,
  kubectl ? pkgs.kubectl,
}:

pkgs.writeShellApplication {
  name = "validate";
  runtimeInputs = [
    kubectl
  ]
  ++ (with pkgs; [
    coreutils
    gawk
    findutils
    gnugrep
    gnused
  ]);
  text = ''
    ENV=$1
    ${import ./kube-helpers.nix}
    wait_ready
    mapfile -t crds < <(find -L "$ENV" -name 'CustomResourceDefinition-*.yaml' | sort)
    for f in "''${crds[@]}"; do kube apply --server-side --force-conflicts -f "$f" >/dev/null || { echo "CRD ''${f#"$ENV"/} rejected" >&2; exit 1; }; done
    wait_established 300 "''${crds[@]/#/-f}"
    mapfile -t namespaces < <(grep -RhoE '^  namespace: [a-z0-9-]+' "$ENV" | awk '{print $2}' | sort -u)
    ns_file=$(mktemp)
    for ns in "''${namespaces[@]}"; do
      kubectl create namespace "$ns" --dry-run=client -o yaml >"$ns_file"
      kube apply -f "$ns_file" >/dev/null
    done
    errors=0 count=0
    while IFS= read -r f; do
      count=$((count + 1))
      if ! out=$(kube apply --dry-run=server --server-side --force-conflicts -f "$f" 2>&1); then
        # The platform's admission webhooks aren't running here.
        if grep -qE 'failed calling webhook|no endpoints available for service' <<<"$out"; then continue; fi
        # A Job the bootstrap ran (by tag) and that's still there, before its TTL.
        if [[ $(basename "$f") == Job-* && $out == *"field is immutable"* ]] && job_as_new "$f"; then continue; fi
        # (stderr: the VM test shows it when the step fails)
        echo "''${f#"$ENV"/}: $out" >&2
        errors=$((errors + 1))
      fi
    done < <(find -L "$ENV" -name '*.yaml' ! -name 'CustomResourceDefinition-*' ! -name kustomization.yaml ! -name ksops.yaml | sort \
      | while IFS= read -r f; do grep -q '^sops:' "$f" || echo "$f"; done)
    echo "''${#crds[@]} CRDs, $count objects, $errors rejected"
    [[ $errors -eq 0 ]]
  '';
}
