# Bash functions for the VM tests' scripts that check a whole render against
# the API server (apply-render.nix, validate.nix), with wait-crds.nix's
# wait_api and wait_established:
#   wait_ready: until the API server's /readyz answers (up to 5 minutes).
#   kube <kubectl arguments>: kubectl, tried again (up to 5 times) when the
#     API server drops the connection, as k3s may while it's still starting
#     ("http2: server sent GOAWAY"): its output on stdout, or on stderr when
#     it fails.
#   job_as_new <Job file>: a server-side dry run of the Job as a new object
#     (a renamed copy). A Job's template can't change in place ("field is
#     immutable"); Argo CD runs charts' Jobs as hooks, deleting and
#     recreating them, and finished ones go after their TTL. So a Job the
#     cluster already runs differently is checked the way it'll be applied.
''
  ${import ../../modules/k8s/backends/gitops/wait-crds.nix}
  wait_ready() {
    for _ in $(seq 150); do
      kubectl get --raw /readyz >/dev/null 2>&1 && return 0
      sleep 2
    done
    kubectl get --raw /readyz >/dev/null
  }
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
  job_as_new() {
    sed -E '0,/^  name: /s/^  name: (.*)$/  name: \1-check/' "$1" | kube create --dry-run=server -f - >/dev/null
  }
''
