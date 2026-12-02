# Waiting for CRDs to be established, as a bash function for scripts that
# apply them (the engines' bootstraps, the VM tests' apply-render):
#   wait_established <seconds> <kubectl wait arguments: -f <file> ...>
# `kubectl wait --for=condition=Established` fails at once, without
# waiting (".status.conditions accessor error: <nil> is of the type
# <nil>"), on a CRD the API server hasn't given a status yet, right after
# it's applied: try again until every one is established, for about
# <seconds> in all, then fail with kubectl's last error.
''
  wait_established() {
    local timeout=$1 out
    shift
    local deadline=$((SECONDS + timeout))
    until out=$(kubectl wait --for=condition=Established --timeout=20s "$@" 2>&1); do
      if ((SECONDS >= deadline)); then
        printf '%s\n' "$out" >&2
        echo "The CRDs aren't established after ''${timeout}s." >&2
        return 1
      fi
      echo "Waiting for the CRDs to be established..."
      sleep 2
    done
  }
''
