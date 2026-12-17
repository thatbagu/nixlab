# The check tool's logic (see check.nix): what tests what (lib.testIndex,
# lib.testCoverage, lib.testIndexUnmapped; tests/generate), read from the
# outside.
#
# affected: maps a change's files (git diff's name-only list) and its
# changed pins (pins/default.nix, pins/lock.json) onto the definitions
# lib.testIndex says they affect (lib/affected.nix), and their checks.
# coverage: lib.testCoverage as a table.
affectedTool="@affectedTool@"

usage() {
  cat >&2 <<'EOF'
nixlab-check affected [<base-ref>] [--build] [--json]
  Which definitions (lib.testIndex) a change affects, against <base-ref>
  (default origin/main): by the files it changed (a definition's sources)
  and the pins it changed (pins/default.nix, pins/lock.json). Prints each
  affected definition's cheap checks and VM tests, and the checks no
  definition claims (lib.testIndexUnmapped: affected by anything).
  --build: build the affected definitions' cheap checks (never vm-*,
  never testIndexUnmapped), one at a time.
  --json: the same, as JSON, instead of the table.
nixlab-check coverage [--json]
  lib.testCoverage as a table: definitions with no checks and no
  tests.skip reason come first. Non-zero exit if there are any.
EOF
}

# The changed files, against <base-ref>: what's different in the working
# tree (committed since it diverged, and not yet committed) from it.
changed_files() {
  git diff --name-only "$1" -- . | jq -R -s 'split("\n") | map(select(length > 0))'
}

# pins/default.nix and pins/lock.json at <ref> ("WORKTREE": the working
# tree as it is now), merged per section (lock.json's hash and anything
# else layered over default.nix's own decision).
# Its releases' `url` is a function (the version to the download URL):
# dropped before converting to JSON, since only a release's name is read.
defaultNixApply='p: p // { releases = builtins.mapAttrs (_: r: builtins.removeAttrs r [ "url" ]) (p.releases or { }); }'
pins_at() {
  local ref=$1 d='{}' l='{}' tmp
  if [[ $ref == WORKTREE ]]; then
    [[ -f pins/default.nix ]] && {
      d=$(nix eval --json -f pins/default.nix --apply "$defaultNixApply") || d='{}'
    }
    [[ -f pins/lock.json ]] && l=$(cat pins/lock.json)
  else
    tmp=$(mktemp)
    if git show "$ref:pins/default.nix" >"$tmp" 2>/dev/null; then
      d=$(nix eval --json -f "$tmp" --apply "$defaultNixApply") || d='{}'
    fi
    rm -f "$tmp"
    l=$(git show "$ref:pins/lock.json" 2>/dev/null || echo '{}')
  fi
  jq -n --argjson d "$d" --argjson l "$l" '
    reduce (["images", "charts", "releases"][]) as $s
      ({}; .[$s] = (($d[$s] // {}) * ($l[$s] // {})))
  '
}

# The pin names that changed between <base-ref> and the working tree, by
# section (added, removed or a different value either side).
changed_pins() {
  local old new
  old=$(pins_at "$1")
  new=$(pins_at WORKTREE)
  jq -n --argjson old "$old" --argjson new "$new" '
    def names(x): x | keys;
    reduce (["images", "charts", "releases"][]) as $s
      ({};
        .[$s] = (
          (names($old[$s] // {})) + (names($new[$s] // {}))
          | unique
          | map(select(($old[$s][.] // null) != ($new[$s][.] // null)))
        )
      )
  '
}

# The affected definitions (lib/affected.nix), given the index, the
# changed files and the changed pins, each already JSON (as files: `nix
# eval -f` doesn't apply a file's function to --argstr/--arg the way
# nix-instantiate does, so $affectedTool is imported and called by hand).
affected_defs() {
  local indexFile filesFile pinsFile out
  indexFile=$(mktemp)
  filesFile=$(mktemp)
  pinsFile=$(mktemp)
  printf '%s' "$1" >"$indexFile"
  printf '%s' "$2" >"$filesFile"
  printf '%s' "$3" >"$pinsFile"
  if out=$(
    nix eval --json --impure --expr \
      "import $affectedTool { indexJson = builtins.readFile $indexFile; filesJson = builtins.readFile $filesFile; pinsJson = builtins.readFile $pinsFile; }"
  ); then
    rm -f "$indexFile" "$filesFile" "$pinsFile"
    echo "$out"
  else
    rm -f "$indexFile" "$filesFile" "$pinsFile"
    return 1
  fi
}

print_affected() {
  local out=$1 base=$2 n u
  n=$(jq '.affected | length' <<<"$out")
  if [[ $n == 0 ]]; then
    echo "No definition is affected by the change against $base."
  else
    echo "Affected by the change against $base:"
    jq -r '
      .affected | to_entries[] |
      "\(.key)\n  checks: \(.value.checks | join(" "))\n  vm: \(.value.vmChecks | join(" "))"
    ' <<<"$out"
  fi
  u=$(jq -r '.unmapped | join(" ")' <<<"$out")
  [[ -z $u ]] || echo "Affected by anything (no definition claims them): $u"
}

# The cheap (never vm-* or host-*) checks of the affected definitions,
# built one at a time. Not lib.testIndexUnmapped (printed for information:
# it's every check no definition claims, so building it isn't specific to
# this change).
build_cheap() {
  local checks c
  checks=$(
    jq -r '
      [.affected[].checks[]]
      | map(select(test("^(vm-|host-)") | not))
      | unique | sort | .[]
    ' <<<"$1"
  )
  if [[ -z $checks ]]; then
    echo "Nothing cheap to build." >&2
    return 0
  fi
  while IFS= read -r c; do
    [[ -n $c ]] || continue
    echo "==> building $c" >&2
    nix build -L --no-link ".#checks.x86_64-linux.$c" || return 1
  done <<<"$checks"
}

cmd_affected() {
  local base=origin/main build=false json=false arg
  for arg in "$@"; do
    case "$arg" in
      --build) build=true ;;
      --json) json=true ;;
      -h | --help)
        usage
        exit 0
        ;;
      -*)
        echo "affected: unknown option $arg" >&2
        exit 2
        ;;
      *) base=$arg ;;
    esac
  done
  local index unmapped files pins defs out
  index=$(nix eval --json .#lib.testIndex) || exit 1
  unmapped=$(nix eval --json .#lib.testIndexUnmapped) || exit 1
  files=$(changed_files "$base") || exit 1
  pins=$(changed_pins "$base") || exit 1
  defs=$(affected_defs "$index" "$files" "$pins") || exit 1
  out=$(jq -n --argjson defs "$defs" --argjson index "$index" --argjson unmapped "$unmapped" '
    {
      affected: (reduce $defs[] as $d
        ({}; .[$d] = { checks: $index[$d].checks, vmChecks: $index[$d].vmChecks })),
      unmapped: $unmapped,
    }
  ')
  if [[ $json == true ]]; then
    echo "$out"
  else
    print_affected "$out" "$base"
  fi
  if [[ $build == true ]]; then
    build_cheap "$out" || exit 1
  fi
}

cmd_coverage() {
  local json=false arg
  for arg in "$@"; do
    case "$arg" in
      --json) json=true ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        echo "coverage: unknown argument $arg" >&2
        exit 2
        ;;
    esac
  done
  local coverage
  coverage=$(nix eval --json .#lib.testCoverage) || exit 1
  if [[ $json == true ]]; then
    echo "$coverage"
  else
    {
      printf 'definition\tchecks\tskip\n'
      jq -r '
        to_entries
        | sort_by(if (.value.checks == 0 and .value.skip == null) then 0 else 1 end, .key)
        | .[]
        | "\(.key)\t\(.value.checks)\t\(.value.skip // "-")"
      ' <<<"$coverage"
    } | column -t -s "$(printf '\t')"
  fi
  jq -e '[.[] | select(.checks == 0 and .skip == null)] | length == 0' >/dev/null <<<"$coverage"
}

main() {
  case "${1:-}" in
    affected)
      shift
      cmd_affected "$@"
      ;;
    coverage)
      shift
      cmd_coverage "$@"
      ;;
    -h | --help | "")
      usage
      exit 0
      ;;
    *)
      echo "check: unknown command $1 (affected, coverage)" >&2
      exit 2
      ;;
  esac
}

main "$@"
