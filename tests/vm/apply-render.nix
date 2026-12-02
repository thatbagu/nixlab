# Runs inside the upgrade VM test (upgrade.nix): a whole render applied to
# the cluster, for real or as a server-side dry run, the API server judging.
# k3s may still be starting: it waits for the API server's /readyz, waits
# out CRDs without a status yet (wait-crds.nix), and tries an apply again
# when the API server drops the connection (a bounded number of times).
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
    ${import ../../modules/k8s/backends/gitops/wait-crds.nix}
    # kubectl, tried again (up to 5 times) when the API server drops the
    # connection, as k3s may while it's still starting ("http2: server
    # sent GOAWAY"): its output on stdout, or on stderr when it fails.
    kube() {
      local try out
      for try in 1 2 3 4 5; do
        if out=$(kubectl "$@" 2>&1); then
          printf '%s\n' "$out"
          return 0
        fi
        grep -qiE 'GOAWAY|connection refused|connection reset|unexpected EOF|http2: client connection lost|TLS handshake timeout|i/o timeout|ServiceUnavailable|the server is currently unable' <<<"$out" || break
        echo "kubectl $1: the API server dropped the connection (try $try): $out" >&2
        sleep $((try * 3))
      done
      printf '%s\n' "$out" >&2
      return 1
    }
    # The API server ready first (up to 5 minutes).
    for _ in $(seq 150); do
      kubectl get --raw /readyz >/dev/null 2>&1 && break
      sleep 2
    done
    kubectl get --raw /readyz >/dev/null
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
        # A Job's template can't change in place; Argo CD runs charts' Jobs
        # as hooks, deleting and recreating them. So a changed Job is checked
        # the way it'll be applied: as a new object (a renamed copy).
        if [[ $(basename "$f") == Job-* && $out == *"field is immutable"* ]] \
          && sed -E '0,/^  name: /s/^  name: (.*)$/  name: \1-upgrade-check/' "$f" | kubectl create --dry-run=server -f - >/dev/null 2>&1; then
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
