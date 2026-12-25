# Proves a "pure move" refactor changes no build output: every flake
# check's drvPath, evaluated (never built) at two refs and compared. Used
# by .github/workflows/drv-proof.yml, which checks out each ref into its
# own worktree and calls this twice plus once to compare; no flock or
# systemd-run wrapper here (CI runners aren't shared, unlike the machine
# this was first run on by hand).
set -u

usage() {
  cat >&2 <<'EOF'
tools/ci/drv-proof.sh list <flakeref> <outfile> [allowlist-outfile]
  Writes "<check>\t<drvPath|ERROR>" (one per line) to <outfile> for every
  check of <flakeref>#checks.x86_64-linux, evaluated in chunks of 8 with
  builtins.tryEval per check (so one check's eval error doesn't fail its
  chunk-mates: it's recorded as ERROR instead). Eval only; nothing is
  built. With [allowlist-outfile], also writes one check name per line
  there for every check whose own wholeTree flag (set by tests/lib.nix's
  markWholeTree) is true, read off the very same forced evaluation this
  already does to get each check's drvPath (checking an already-forced
  check's own attribute costs nothing extra) — no second pass over the
  checks is made.
tools/ci/drv-proof.sh compare <base.txt> <head.txt> [allowlisted-check ...]
  Compares two lists written by `list`. Fails (exit 1) if any check's
  drvPath differs and isn't allowlisted, exists on only one side, or
  errors on one side but not the other. Prints counts and the differing
  checks; also appends a summary to $GITHUB_STEP_SUMMARY if it's set.
tools/ci/drv-proof.sh allowlist <flakeref> <outfile>
  Standalone equivalent of `list`'s [allowlist-outfile] (for ad-hoc runs
  that don't also need the drvPath list): writes one check name per line
  (empty file if none), every check of <flakeref>#checks.x86_64-linux
  whose own wholeTree flag (tests/lib.nix's markWholeTree, on a check
  that reads the whole repository tree, e.g. lib.cleanSource of the root)
  is true. These are the ones `compare` allowlists by default: a
  pure-move refactor legitimately changes their drvPath, since the
  tree's own hash changes even though none of them behaves differently.
  Forces every check once, the same as `list` (never a second time, and
  never in one unchunked pass — that forced every check's full NixOS-VM
  evaluation with no memory freed between checks, which is what hung for
  24h, not the per-check eval itself being slow).
tools/ci/drv-proof.sh follow-leaves <base.drv> <head.drv> <max-depth> <max-bytes>
  Used by .github/workflows/drv-proof.yml's explain job. A check that
  wraps another derivation's path as plain text (e.g. a systemd unit's
  env var holding a nixos-system .drv path) makes nix-diff stop at "The
  environments do not match" without following it, since a path inside a
  string isn't an input derivation nix-diff can walk. This re-runs
  nix-diff itself, scans its (word-oriented) output for ←base.drv←→head.drv→
  pairs embedded in text, and recurses into each pair found, up to
  <max-depth> hops, capping each nix-diff call's output at <max-bytes>.
  Prints one "<base.drv>\t<head.drv>\n" line per distinct leaf pair
  reached (a pair with no further embedded pair, or at the depth cap).
EOF
}

# Word-oriented nix-diff wraps a removed value in ←…← and an added one in
# →…→ with nothing between them when the two differ as a single word (a
# whole store path has no internal word boundary nix-diff's word-mode
# splits on), so a differing pair of embedded .drv paths always renders as
# "←oldpath←→newpath→" verbatim. That's what this pattern follows.
EMBEDDED_PAIR_RE='←(/nix/store/[0-9a-df-np-sv-z]{32}-[^←]*\.drv)←→(/nix/store/[0-9a-df-np-sv-z]{32}-[^→]*\.drv)→'

cmd_follow_leaves() {
  local base=$1 head=$2 max_depth=$3 max_bytes=$4
  local -a queue=("$base|$head|0")
  local -A seen=()
  local -a leaves=()
  local i=0
  # Grows the queue in place (classic BFS-over-an-array trick); capped so
  # a pathological fan-out can't make this run away.
  while [ "$i" -lt "${#queue[@]}" ] && [ "$i" -lt 60 ]; do
    local item=${queue[$i]}
    i=$((i + 1))
    local b=${item%%|*} rest=${item#*|}
    local h=${rest%%|*} d=${rest#*|}
    [ -n "${seen[$b|$h]:-}" ] && continue
    seen[$b|$h]=1
    if [ "$d" -ge "$max_depth" ] || [ "${#queue[@]}" -ge 60 ]; then
      leaves+=("$b|$h")
      continue
    fi
    local out
    out=$(nix run --inputs-from . nixpkgs#nix-diff -- "$b" "$h" 2>&1 | head -c "$max_bytes")
    local -a pairs=()
    mapfile -t pairs < <(printf '%s' "$out" | grep -oE "$EMBEDDED_PAIR_RE" | sort -u)
    if [ "${#pairs[@]}" -eq 0 ]; then
      leaves+=("$b|$h")
      continue
    fi
    local p nb nh
    for p in "${pairs[@]}"; do
      nb=$(printf '%s' "$p" | sed -E 's/^←(.*)←→.*→$/\1/')
      nh=$(printf '%s' "$p" | sed -E 's/^←.*←→(.*)→$/\1/')
      queue+=("$nb|$nh|$((d + 1))")
    done
  done
  printf '%s\n' "${leaves[@]}" | sort -u | while IFS='|' read -r lb lh; do
    [ -n "$lb" ] && printf '%s\t%s\n' "$lb" "$lh"
  done
}

# "<check>\t<drvPath|ERROR>\t<0|1>" for <names...> of <ref>#checks.x86_64-linux;
# the third field is the check's own wholeTree flag (tests/lib.nix's
# markWholeTree), read off the same forced check attrset `v` that
# produces drvPath — `or false` swallows a failure forcing `v` itself
# (already cached as ERROR by the tryEval above) the same way it swallows
# a plain missing attribute, so this never re-forces or re-throws.
eval_chunk() {
  local ref=$1
  shift
  local names="[ $(printf '"%s" ' "$@")]"
  local expr='c: builtins.concatStringsSep "" (map (n: let v = builtins.getAttr n c; r = builtins.tryEval v.drvPath; in n + "\t" + (if r.success then r.value else "ERROR") + "\t" + (if v.wholeTree or false then "1" else "0") + "\n") NAMES)'
  nix eval --raw "$ref#checks.x86_64-linux" --apply "${expr/NAMES/$names}"
}

# Splits one eval_chunk record (or a whole chunk's worth of them) into
# $out's two-column "<check>\t<drvPath|ERROR>" format, and, when $allowout
# is non-empty, also appends every wholeTree-flagged check's name to it —
# straight off the forcing `list` already did, never a second pass.
record_chunk() {
  local res=$1 out=$2 allowout=$3
  local name val flag
  while IFS=$'\t' read -r name val flag; do
    [ -n "$name" ] || continue
    printf '%s\t%s\n' "$name" "$val" >> "$out"
    [ -n "$allowout" ] && [ "$flag" = 1 ] && printf '%s\n' "$name" >> "$allowout"
  done <<< "$res"
}

cmd_list() {
  local ref=$1 out=$2 allowout=${3:-}
  : > "$out"
  [ -n "$allowout" ] && : > "$allowout"
  local names
  mapfile -t names < <(nix eval --json "$ref#checks.x86_64-linux" --apply builtins.attrNames | jq -r '.[]')
  local i=0 n=${#names[@]} res c
  while [ "$i" -lt "$n" ]; do
    local chunk=("${names[@]:$i:8}")
    echo "$(date +%T) chunk $i/$n" >&2
    if res=$(eval_chunk "$ref" "${chunk[@]}"); then
      record_chunk "$res" "$out" "$allowout"
    else
      for c in "${chunk[@]}"; do
        if res=$(eval_chunk "$ref" "$c"); then
          record_chunk "$res" "$out" "$allowout"
        else
          printf '%s\tERROR\n' "$c" >> "$out"
        fi
      done
    fi
    i=$((i + 8))
  done
  echo "done $n checks" >&2
}

cmd_allowlist() {
  local ref=$1 out=$2
  cmd_list "$ref" /dev/null "$out"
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
      [ ${#only_head[@]} -eq 0 ] || echo "Only in head (new checks, fine): ${only_head[*]}"
    } >> "$GITHUB_STEP_SUMMARY"
  fi

  # A check only in head is a new one (a pure move may add tests: #542,
  # #548 each added a self-containment check); only in base means one
  # disappeared, which a pure move must not do.
  [ ${#differ[@]} -eq 0 ] && [ ${#errors[@]} -eq 0 ] && [ ${#only_base[@]} -eq 0 ]
}

main() {
  case "${1:-}" in
    list)
      shift
      cmd_list "$@"
      ;;
    allowlist)
      shift
      cmd_allowlist "$@"
      ;;
    compare)
      shift
      cmd_compare "$@"
      ;;
    follow-leaves)
      shift
      cmd_follow_leaves "$@"
      ;;
    -h | --help | "")
      usage
      exit 0
      ;;
    *)
      echo "drv-proof: unknown command $1 (list, allowlist, compare, follow-leaves)" >&2
      exit 2
      ;;
  esac
}

main "$@"
