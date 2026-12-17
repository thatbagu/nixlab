# What nixlab remove-node and nixlab promote share: finding a node's entry in
# vars.nix, and asking the cluster (from a master, over SSH: sshHelpers'
# kube) about a node and Longhorn. Bash, after sshHelpers. NIXLAB_POLL: how
# long to wait between two looks (10 s; the tests: 0), NIXLAB_LONGHORN_TIMEOUT:
# how long Longhorn gets to move or rebuild replicas (3600 s).
{
  shell = ''
    poll=''${NIXLAB_POLL:-10}
    longhorn_timeout=''${NIXLAB_LONGHORN_TIMEOUT:-3600}

    # entry_range <file> <key>: "<first line> <last line>" of nodes.<key>'s
    # entry in vars.nix (on one line or several), nothing when it can't
    # tell (no `nodes = {` of its own line, no such entry).
    entry_range() {
      awk -v key="$2" '
        function count(s,  o, c) { o = gsub(/[{]/, "{", s); c = gsub(/[}]/, "}", s); return o - c }
        !inside && /^[[:space:]]*nodes[[:space:]]*=[[:space:]]*[{][[:space:]]*(#.*)?$/ { inside = 1; depth = 1; next }
        inside {
          line = $0; sub(/#.*/, "", line)
          if (!start && depth == 1 && line ~ ("^[[:space:]]*\"?" key "\"?[[:space:]]*=")) start = NR
          depth += count(line)
          if (start && depth == 1) { print start, NR; exit }
          if (depth <= 0) exit
        }
      ' "$1"
    }

    # node_ready <master> <hostname>: True or False (its Ready condition),
    # nothing when the cluster has no such node; non-zero when the cluster
    # can't be asked.
    node_ready() {
      kube "$1" "get node $2 --ignore-not-found -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}'"
    }

    # etcd_on <master> <arguments>: etcdctl on a master, as k3s' etcd client
    # (its certificates), at the local member. The nodes have it with
    # several masters (modules/nixos/cluster/k3s.nix); a master deployed
    # before that runs it from nixpkgs.
    # shellcheck disable=SC2016 # expanded on the master
    etcd_on() {
      on "$1" 'd=/var/lib/rancher/k3s/server/tls/etcd; e=etcdctl; command -v etcdctl >/dev/null || e="nix --extra-experimental-features nix-command --extra-experimental-features flakes shell nixpkgs#etcd -c etcdctl"; sudo ETCDCTL_API=3 $e --endpoints=https://127.0.0.1:2379 --cacert=$d/server-ca.crt --cert=$d/server-client.crt --key=$d/server-client.key '"$2"
    }
    # etcd_members <master>: one member per line, "<id>,<status>,<name>,...".
    etcd_members() { etcd_on "$1" "member list -w simple" | tr -d ' '; }
    # etcd_member_of <hostname> < members: its member's id (k3s names a
    # member <hostname>-<suffix>).
    etcd_member_of() { awk -F, -v h="$1" '$3 == h || index($3, h "-") == 1 && substr($3, length(h) + 2) ~ /^[0-9a-f]+$/ { print $1; exit }'; }

    # longhorn_on <master> <hostname>: how many Longhorn replicas are on it.
    # shellcheck disable=SC2329 # called only when Longhorn is on
    longhorn_on() {
      kube "$1" "-n longhorn-system get replicas.longhorn.io -o json" \
        | jq --arg n "$2" '[.items[] | select(.spec.nodeID == $n)] | length'
    }

    # longhorn_unsafe <master> <hostname>: the volumes with a replica on it
    # and no healthy one anywhere else (their data would go with it).
    # shellcheck disable=SC2329 # called only when Longhorn is on
    longhorn_unsafe() {
      kube "$1" "-n longhorn-system get replicas.longhorn.io -o json" | jq -r --arg n "$2" '
        [.items[] | {v: .spec.volumeName, node: .spec.nodeID, ok: ((.spec.failedAt // "") == "")}]
        | group_by(.v)[]
        | select(any(.node == $n) and (map(select(.node != $n and .ok)) | length) == 0)
        | .[0].v'
    }

    # longhorn_wait_healthy <master>: until every attached Longhorn volume is
    # healthy (its replicas rebuilt), or the timeout: non-zero then.
    # shellcheck disable=SC2329 # called only when Longhorn is on
    longhorn_wait_healthy() {
      local deadline=$((SECONDS + longhorn_timeout)) bad
      while :; do
        bad=$(kube "$1" "-n longhorn-system get volumes.longhorn.io -o json" \
          | jq -r '.items[] | select(.status.state == "attached" and .status.robustness != "healthy") | .metadata.name') || bad="(Longhorn didn't answer)"
        [[ -n $bad ]] || return 0
        if ((SECONDS >= deadline)); then
          echo "Longhorn volumes still not healthy after ''${longhorn_timeout}s: $(tr '\n' ' ' <<<"$bad")" >&2
          return 1
        fi
        sleep "$poll"
      done
    }
  '';
}
