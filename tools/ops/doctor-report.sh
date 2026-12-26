# nixlab doctor --report (tools/ops/doctor.nix): everything in one
# paste-able bundle for a bug report -- your version, vars.nix (secrets
# redacted), nixlab status, nixlab doctor, and each node's platform and
# recent failing logs, over the same SSH relay nixlab status and nixlab
# logs use. Read-only: nothing is sent anywhere. The leak guard
# (template/.githooks/pre-commit) is the one place that knows what a
# secret in plain text looks like: used here twice (redacting vars.nix by
# line, then refusing to print the whole bundle if anything still looks
# like one), never written a second time.

leak_lines() {
  # <file>: the line numbers in it that look like a secret in plain text
  # (never their content), one per line as "N: why it was flagged".
  bash "@LEAK_GUARD@" --lines "$1"
}

redact_vars() {
  # <file>: its content, with every secret-ish attribute's value replaced.
  # A key named sops/secret/password/token or key (anywhere in its name,
  # case-insensitively -- the name alone is never a secret), or a value the
  # leak guard flags on its own line.
  local f=$1 flagged line n=0 rest key
  flagged=" $(leak_lines "$f" | cut -d: -f1 | tr '\n' ' ')" || true
  while IFS= read -r line; do
    n=$((n + 1))
    case "$flagged" in
      *" $n "*)
        echo "<redacted: line $n, the leak guard flagged it>"
        continue
        ;;
    esac
    if [[ "$line" =~ ^([[:space:]]*[A-Za-z0-9_.-]+[[:space:]]*=[[:space:]]*) ]]; then
      rest=${BASH_REMATCH[1]}
      key=$(tr '[:upper:]' '[:lower:]' <<<"$rest")
      case "$key" in
        *sops* | *secret* | *password* | *token* | *key*)
          printf '%s<redacted>;\n' "$rest"
          continue
          ;;
      esac
    fi
    printf '%s\n' "$line"
  done <"$f"
}

heading() { printf '\n## %s\n\n' "$*"; }

# print_blocks <text> <BEGIN> <NONE>: <text> is the node's or master's
# answer, line by line: a "<NONE>" line on its own ("UNITS-NONE",
# "PODS-NONE"), or one "<BEGIN> <name>" ... "<BEGIN>-END" block per failing
# unit or pod, fenced as its own log excerpt.
print_blocks() {
  local text=$1 begin=$2 none=$3 line name="" open=0
  while IFS= read -r line; do
    if [[ "$line" == "$none" ]]; then
      echo "  none"
    elif [[ "$line" == "$begin "* ]]; then
      name=${line#"$begin "}
      echo
      echo "#### $name"
      echo '```'
      open=1
    elif [[ "$line" == "$begin-END" ]]; then
      echo '```'
      open=0
    elif [[ $open == 1 ]]; then
      printf '%s\n' "$line"
    fi
  done <<<"$text"
}

# Run on each node over SSH ($on, from cluster.shell): its arch, whether
# it's a VM or bare metal, its NixOS version, and the last ~100 lines of
# each failing systemd unit's journal (never a unit that isn't failing).
remote_native=$(
  cat <<'NATIVE'
printf 'ARCH %s\n' "$(uname -m)"
printf 'VIRT %s\n' "$(systemd-detect-virt 2>/dev/null || echo none)"
printf 'NIXOS %s\n' "$(nixos-version 2>/dev/null || echo ?)"
units=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}')
if [ -z "$units" ]; then
  printf 'UNITS-NONE\n'
else
  # shellcheck disable=SC2086 # unit names, space-separated on purpose
  for u in $units; do
    printf 'UNIT %s\n' "$u"
    sudo journalctl -u "$u" -n 100 --no-pager 2>/dev/null
    printf 'UNIT-END\n'
  done
fi
NATIVE
)

# From the first master that answers: every pod that isn't Running or
# Completed, and the last ~100 lines of each of its containers (nixlab
# status' own filter, reused as-is). @KUBECONFIG@: substituted below, in
# the Nix file's plain text, not by this heredoc (it's quoted: nothing in
# it expands here, only once it runs on the master).
remote_pods=$(
  cat <<'PODS'
export KUBECONFIG=@KUBECONFIG@
pods=$(kubectl get pods -A --no-headers 2>/dev/null | awk '!/Running|Completed/ {print $1"/"$2}')
if [ -z "$pods" ]; then
  printf 'PODS-NONE\n'
else
  printf '%s\n' "$pods" | while IFS= read -r p; do
    ns=$(cut -d/ -f1 <<<"$p")
    name=$(cut -d/ -f2 <<<"$p")
    printf 'POD %s\n' "$p"
    kubectl -n "$ns" logs "$name" --all-containers --tail=100 2>/dev/null
    printf 'POD-END\n'
  done
fi
PODS
)

bundle=$(mktemp)
trap 'rm -f "$bundle"' EXIT

{
  echo "# nixlab support bundle"
  echo
  echo "Generated $(date -u +%Y-%m-%dT%H:%M:%SZ) by nixlab doctor --report. Read-only: nothing here was sent anywhere."

  heading "Version"
  nixlabRef="?"
  nixlabRev="?"
  nixpkgsRev="?"
  nixpkgsDate="?"
  if [[ -f flake.lock ]]; then
    nixlabRef=$(jq -r '.nodes.nixlab.original.ref // .nodes.nixlab.original.rev // "?"' flake.lock 2>/dev/null) || nixlabRef="?"
    nixlabRev=$(jq -r '.nodes.nixlab.locked.rev // "?"' flake.lock 2>/dev/null) || nixlabRev="?"
    nixpkgsRev=$(jq -r '.nodes.nixpkgs.locked.rev // "?"' flake.lock 2>/dev/null) || nixpkgsRev="?"
    nixpkgsTs=$(jq -r '.nodes.nixpkgs.locked.lastModified // empty' flake.lock 2>/dev/null) || nixpkgsTs=""
    if [[ -n "$nixpkgsTs" ]]; then nixpkgsDate=$(date -u -d "@$nixpkgsTs" +%F 2>/dev/null) || nixpkgsDate="?"; fi
  else
    echo "- (no flake.lock here yet: run any nix command once, e.g. nixlab render)"
  fi
  echo "- nixlab: $nixlabRef ($nixlabRev)"
  echo "- nixpkgs: $nixpkgsRev ($nixpkgsDate)"
  echo "- platform: @PLATFORM@"

  heading "vars.nix (secrets redacted)"
  echo '```nix'
  if [[ -f @VARS_PATH@ ]]; then
    redact_vars @VARS_PATH@
  else
    echo "(no @VARS_PATH@ in this repository)"
  fi
  echo '```'

  heading "nixlab status"
  echo '```'
  nixlab-status 2>&1 || true
  echo '```'

  heading "nixlab doctor"
  echo '```'
  "$0" 2>&1 || true
  echo '```'

  heading "Nodes"
  unreachable=()
  for pair in @NODE_PAIRS@; do
    hostname=${pair%%|*}
    addr=${pair#*|}
    echo
    echo "### $hostname ($addr)"
    if remote=$(on "$addr" "$remote_native" 2>/dev/null); then
      while IFS= read -r line; do
        case "$line" in
          "ARCH "*) echo "- CPU: ${line#ARCH }" ;;
          "VIRT "*) echo "- virtualized: ${line#VIRT }" ;;
          "NIXOS "*) echo "- NixOS: ${line#NIXOS }" ;;
        esac
      done <<<"$remote"
      echo
      echo "Failing systemd units:"
      print_blocks "$remote" UNIT UNITS-NONE
    else
      unreachable+=("$hostname")
      echo
      echo "not reachable over SSH"
    fi
  done
  if [[ ${#unreachable[@]} -gt 0 ]]; then
    heading "Unreachable nodes"
    printf -- '- %s\n' "${unreachable[@]}"
    echo
    echo "The rest of this report is only from the nodes that answered."
  else
    echo
    echo "All nodes answered over SSH."
  fi

  if [[ -n "@KUBERNETES@" ]]; then
    heading "Kubernetes: failing or crash-looping pods"
    if master=$(first_master 2>/dev/null); then
      if remote=$(on "$master" "$remote_pods" 2>/dev/null); then
        print_blocks "$remote" POD PODS-NONE
      else
        echo "the first master that answered over SSH ($master) didn't answer kubectl"
      fi
    else
      echo "no master answered over SSH: couldn't reach the cluster"
    fi
  fi
} >"$bundle"

lines=$(leak_lines "$bundle") || true
if [[ -n "$lines" ]]; then
  echo "nixlab: refusing to print the report -- the leak guard flagged it (never its content, only where):" >&2
  while IFS= read -r l; do printf '  line %s\n' "$l" >&2; done <<<"$lines"
  echo "Check those lines yourself, remove or encrypt what's there, and run nixlab doctor --report again." >&2
  exit 1
fi

if [[ -n "$out" ]]; then
  [[ "$out" == /* ]] || out="$NIXLAB_CALLER_DIR/$out"
  cp "$bundle" "$out"
  echo "Saved the report to $out." >&2
else
  cat "$bundle"
fi
