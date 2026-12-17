# Proves a "pure move" refactor changes no build output: every flake
# check's drvPath, evaluated (never built) at two refs and compared. Used
# by .github/workflows/drv-proof.yml, which checks out each ref into its
# own worktree and calls this twice plus once to compare; no flock or
# systemd-run wrapper here (CI runners aren't shared, unlike the machine
# this was first run on by hand).
set -u

usage() {
  cat >&2 <<'EOF'
tools/ci/drv-proof.sh list <flakeref> <outfile>
  Writes "<check>\t<drvPath|ERROR>" (one per line) for every check of
  <flakeref>#checks.x86_64-linux, evaluated in chunks of 8 with
  builtins.tryEval per check (so one check's eval error doesn't fail its
  chunk-mates: it's recorded as ERROR instead). Eval only; nothing is built.
tools/ci/drv-proof.sh compare <base.txt> <head.txt> [allowlisted-check ...]
  Compares two lists written by `list`. Fails (exit 1) if any check's
  drvPath differs and isn't allowlisted, exists on only one side, or
  errors on one side but not the other. Prints counts and the differing
  checks; also appends a summary to $GITHUB_STEP_SUMMARY if it's set.
EOF
}

# "<check>\t<drvPath|ERROR>" for <names...> of <ref>#checks.x86_64-linux.
eval_chunk() {
  local ref=$1
  shift
  local names="[ $(printf '"%s" ' "$@")]"
  local expr='c: builtins.concatStringsSep "" (map (n: let r = builtins.tryEval (builtins.getAttr n c).drvPath; in n + "\t" + (if r.success then r.value else "ERROR") + "\n") NAMES)'
  nix eval --raw "$ref#checks.x86_64-linux" --apply "${expr/NAMES/$names}"
}

cmd_list() {
  local ref=$1 out=$2
  : > "$out"
  local names
  mapfile -t names < <(nix eval --json "$ref#checks.x86_64-linux" --apply builtins.attrNames | jq -r '.[]')
  local i=0 n=${#names[@]} res c
  while [ "$i" -lt "$n" ]; do
    local chunk=("${names[@]:$i:8}")
    echo "$(date +%T) chunk $i/$n" >&2
    # eval_chunk's nix eval ends every record with "\n", but $() strips
    # trailing newlines: without the explicit \n below, the last record of
    # a chunk (or of a retried single check) would run straight into the
    # next one with no separator, corrupting both lines into one and
    # making `compare` blame the wrong check for a mismatch that's really
    # its neighbor's.
    if res=$(eval_chunk "$ref" "${chunk[@]}"); then
      printf '%s\n' "$res" >> "$out"
    else
      for c in "${chunk[@]}"; do
        res=$(eval_chunk "$ref" "$c") && printf '%s\n' "$res" >> "$out" || printf '%s\tERROR\n' "$c" >> "$out"
      done
    fi
    i=$((i + 8))
  done
  echo "done $n checks" >&2
}

cmd_compare() {
  local base=$1 head=$2
  shift 2
  local -A allow=()
  local a
  for a in "$@"; do
    allow["$a"]=1
  done
  local -A b=() h=()
  local name val
  while IFS=$'\t' read -r name val; do
    [ -n "$name" ] && b["$name"]=$val
  done < "$base"
  while IFS=$'\t' read -r name val; do
    [ -n "$name" ] && h["$name"]=$val
  done < "$head"

  local -a only_base=() only_head=() differ=() allowed_differ=() errors=()
  for name in "${!b[@]}"; do
    [[ -v h[$name] ]] || only_base+=("$name")
  done
  for name in "${!h[@]}"; do
    [[ -v b[$name] ]] || only_head+=("$name")
  done
  for name in "${!b[@]}"; do
    [[ -v h[$name] ]] || continue
    [ "${b[$name]}" = "${h[$name]}" ] && continue
    if [ "${b[$name]}" = ERROR ] || [ "${h[$name]}" = ERROR ]; then
      errors+=("$name")
    elif [ -n "${allow[$name]:-}" ]; then
      allowed_differ+=("$name")
    else
      differ+=("$name")
    fi
  done
  mapfile -t only_base < <(printf '%s\n' "${only_base[@]:-}" | sed '/^$/d' | sort)
  mapfile -t only_head < <(printf '%s\n' "${only_head[@]:-}" | sed '/^$/d' | sort)
  mapfile -t differ < <(printf '%s\n' "${differ[@]:-}" | sed '/^$/d' | sort)
  mapfile -t allowed_differ < <(printf '%s\n' "${allowed_differ[@]:-}" | sed '/^$/d' | sort)
  mapfile -t errors < <(printf '%s\n' "${errors[@]:-}" | sed '/^$/d' | sort)

  local common=$(( ${#b[@]} - ${#only_base[@]} ))
  echo "base ${#b[@]} head ${#h[@]} common $common"
  echo "differ (unexplained): ${differ[*]:-}"
  echo "differ (allowlisted): ${allowed_differ[*]:-}"
  echo "errors on one side only: ${errors[*]:-}"
  echo "only in base: ${only_base[*]:-}"
  echo "only in head: ${only_head[*]:-}"

  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "### drv-proof"
      echo
      echo "| | count |"
      echo "|---|---|"
      echo "| checks in base | ${#b[@]} |"
      echo "| checks in head | ${#h[@]} |"
      echo "| common | $common |"
      echo "| differ, unexplained | ${#differ[@]} |"
      echo "| differ, allowlisted | ${#allowed_differ[@]} |"
      echo "| errored on one side only | ${#errors[@]} |"
      echo "| only in base | ${#only_base[@]} |"
      echo "| only in head | ${#only_head[@]} |"
      echo
      [ ${#differ[@]} -eq 0 ] || echo "**Unexplained differences:** ${differ[*]}"
      [ ${#allowed_differ[@]} -eq 0 ] || echo "Allowlisted differences (expected; they copy source): ${allowed_differ[*]}"
      [ ${#errors[@]} -eq 0 ] || echo "**Errored on only one side:** ${errors[*]}"
      [ ${#only_base[@]} -eq 0 ] || echo "**Only in base:** ${only_base[*]}"
      [ ${#only_head[@]} -eq 0 ] || echo "**Only in head:** ${only_head[*]}"
    } >> "$GITHUB_STEP_SUMMARY"
  fi

  [ ${#differ[@]} -eq 0 ] && [ ${#errors[@]} -eq 0 ] && [ ${#only_base[@]} -eq 0 ] && [ ${#only_head[@]} -eq 0 ]
}

main() {
  case "${1:-}" in
    list)
      shift
      cmd_list "$@"
      ;;
    compare)
      shift
      cmd_compare "$@"
      ;;
    -h | --help | "")
      usage
      exit 0
      ;;
    *)
      echo "drv-proof: unknown command $1 (list, compare)" >&2
      exit 2
      ;;
  esac
}

main "$@"
