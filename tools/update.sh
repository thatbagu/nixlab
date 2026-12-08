# The update tool's logic (see update.nix). update.nix sets digestDirs and
# chartsDir, defines vm_images, affected_tests and snapshot, and puts
# build_retry (build-retry.sh) in front.
digestDirs=(@digestDirs@)
chartsDir=@chartsDir@
# The Gateway API release (version, hash; the nixlab repo only, else empty)
# and the CRDs file generated from it.
gatewayPin=@gatewayPin@
gatewayCrds=${gatewayPin%.nix}-crds.yaml
gatewayRepo=https://github.com/kubernetes-sigs/gateway-api
# The renders whose charts' images pins/chart-images.nix pins (the nixlab repo
# only, else none), and that file.
chartImageRenders=(@chartImageRenders@)
chartImagesFile=pins/chart-images.nix
# A failure inside $(...) fails it (affected_tests, the version lookups):
# otherwise a broken evaluation would just print nothing.
shopt -s inherit_errexit

summary=$(mktemp)
note() { echo "$*" | tee -a "$summary" >&2; }
# A pinned image: registry/name:tag@sha256:<digest>
# The directories of digestDirs that exist.
digestPaths() { local d; for d in "${digestDirs[@]}"; do [[ -d $d ]] && printf '%s\n' "$d"; done; return 0; }
pinnedImages() {
  local dirs; mapfile -t dirs < <(digestPaths)
  ((${#dirs[@]})) || return 0
  grep -rhoE '[a-z0-9.-]+\.[a-z]+/[a-z0-9./_-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}' "${dirs[@]}" | sort -u
}
chartFiles() { [[ -d $chartsDir ]] && find "$chartsDir" -mindepth 3 -maxdepth 3 -name default.nix | sort; }
chartJson() { nix eval --json -f "$1"; }
major() { local v=${1#v}; echo "${v%%.*}"; }

# Newest version in the same major version (mode same) or overall (any), from
# a list on stdin; pre-releases never count. Prints nothing if none is newer.
pick_version() {
  local current=$1 mode=$2 best
  best=$( { grep -vE -- '-' || true; } \
    | { if [[ $mode == same ]]; then awk -v m="$(major "$current")" '{ v=$0; sub(/^v/, "", v); split(v, p, "."); if (p[1] == m) print }'; else cat; fi; } \
    | { cat; echo "$current"; } | sort -V | tail -1)
  [[ "$best" != "$current" ]] && [[ $mode == same || "$(major "$best")" != "$(major "$current")" ]] && echo "$best"
  return 0
}
# Newest tag with the same shape as the current one (v1.2.3, 17.11-alpine,
# 13.3.0-distroless: the same number of parts, same prefix and suffix), from
# a list on stdin.
newer_tag() {
  local current=$1 pattern best
  pattern=$(sed -E -e 's/[.+]/\\&/g' -e 's/[0-9]+/[0-9]+/g' <<<"$current")
  best=$( { grep -xE "$pattern" || true; } | { cat; echo "$current"; } | sort -V | tail -1)
  [[ "$best" != "$current" ]] && echo "$best"
  return 0
}
chartVersions() { curl -fsSL "${1%/}/index.yaml" | yq -r ".entries[\"$2\"][].version"; }
# pin_chart <file> <chart> <repo> <version>: the chart's file at that
# version, with its hash (the chart pulled and unpacked, then nix hash path).
# A chart that can't be downloaded fails it, its file untouched.
pin_chart() {
  local tmp hash
  tmp=$(mktemp -d)
  if ! helm pull "$2" --repo "$3" --version "$4" --destination "$tmp" --untar >&2 \
    || ! hash=$(nix hash path --type sha256 --sri "$tmp/$2") || [[ $hash != sha256-* ]]; then
    rm -rf "$tmp"
    echo "couldn't download chart $2 $4" >&2
    return 1
  fi
  rm -rf "$tmp"
  sed -i -E -e 's|^([[:space:]]*)version[[:space:]]*=[[:space:]]*"[^"]*"|\1version = "'"$4"'"|' \
    -e 's|^([[:space:]]*)chartHash[[:space:]]*=[[:space:]]*"[^"]*"|\1chartHash = "'"$hash"'"|' "$1"
}
gatewayVersion() { nix eval --raw -f "$gatewayPin" version; }
# The Gateway API's releases (x.y.z, from its tags).
gatewayVersions() { git ls-remote --tags --refs "$gatewayRepo" | sed -nE 's|.*refs/tags/v([0-9]+\.[0-9]+\.[0-9]+)$|\1|p'; }
# pin_gateway_api <version>: that release in gatewayPin (its hash) and its
# CRDs (only those, not the admission policy) in gatewayCrds. A release that
# can't be downloaded fails it, both files untouched.
pin_gateway_api() {
  local tmp hash
  tmp=$(mktemp -d)
  if ! curl -fsSL "$gatewayRepo/releases/download/v$1/standard-install.yaml" -o "$tmp/install.yaml" \
    || ! hash=$(nix hash file --type sha256 --sri "$tmp/install.yaml") || [[ $hash != sha256-* ]] \
    || ! yq 'select(.kind == "CustomResourceDefinition")' "$tmp/install.yaml" > "$tmp/crds.yaml"; then
    rm -rf "$tmp"
    echo "couldn't download the Gateway API $1" >&2
    return 1
  fi
  cat "$tmp/crds.yaml" > "$gatewayCrds"
  rm -rf "$tmp"
  sed -i -E -e 's|^([[:space:]]*)version[[:space:]]*=[[:space:]]*"[^"]*"|\1version = "'"$1"'"|' \
    -e 's|^([[:space:]]*)hash[[:space:]]*=[[:space:]]*"[^"]*"|\1hash = "'"$hash"'"|' "$gatewayPin"
}

# --- the charts' images -----------------------------------------------------

# pins/chart-images.nix (the nixlab repo only): every image the platform's
# charts render without a digest, as they render it, and its digest. The
# images come from the renders in chartImageRenders (each render check's
# chartImages: tests/labs.nix chartImagesOf), the digests from the registries
# (crane; an image without a registry is Docker Hub's). Mode new (a chart
# changed): only the images not pinned yet are looked up, the others keep
# theirs. Mode all: every digest again (a tag may point to a new build).
# Images no render has any more are dropped, and those that run by tag
# (pins/chart-images-unpinned.nix) are never there.
chart_images() {
  local mode=${1:-new} r image digest old wanted next pinned
  ((${#chartImageRenders[@]})) || return 0
  echo "==> Pinning the charts' images ($chartImagesFile)" >&2
  wanted=$(mktemp) next=$(mktemp)
  for r in "${chartImageRenders[@]}"; do
    nix eval --json ".#checks.x86_64-linux.$r.chartImages" | jq -r '.[]' >>"$wanted" \
      || { echo "couldn't read the chart images of $r" >&2; return 1; }
  done
  pinned=$(nix eval --json -f "$chartImagesFile") || { echo "couldn't read $chartImagesFile" >&2; return 1; }
  while IFS= read -r image; do
    old=$(jq -r --arg i "$image" '.[$i] // empty' <<<"$pinned")
    digest=$old
    if [[ $mode == all || -z $old ]]; then
      if digest=$(crane digest "$image" 2>/dev/null) && [[ $digest == sha256:* ]]; then
        if [[ -z $old ]]; then
          note "chart image $image: pinned"
        elif [[ $digest != "$old" ]]; then
          note "chart image $image: new digest"
        fi
      else
        # Out of reach: the digest it had, if any (the chart-images check
        # names an image left without one).
        digest=$old
        echo "warning: couldn't read the digest of $image${old:+ (kept its pin)}" >&2
      fi
    fi
    if [[ -n $digest ]]; then printf '%s %s\n' "$image" "$digest" >>"$next"; fi
  done < <(LC_ALL=C sort -u "$wanted")
  write_chart_images <"$next"
  rm -f "$wanted" "$next"
}
# "image digest" lines on stdin: pins/chart-images.nix, sorted.
write_chart_images() {
  {
    echo "# Generated by \`nix run .#update -- chart-images\`: don't edit by hand."
    echo "# The Helm charts' own images (pins/charts/), as the charts render them, and"
    echo "# each one's digest: every render runs them by digest (lib/images.nix"
    echo "# pinChartImages), not by tag alone. The update tool rewrites this file when"
    echo "# a chart changes (fixup, a chart's update) and when a tag points to a new"
    echo "# build (the chart-images update)."
    echo "{"
    LC_ALL=C sort -u | awk 'NF == 2 { printf "  \"%s\" = \"%s\";\n", $1, $2 }'
    echo "}"
  } >"$chartImagesFile"
  nixfmt "$chartImagesFile"
}
# Whether a pinned chart image's tag now points to another build.
chart_images_moved() {
  [[ -f $chartImagesFile ]] && ((${#chartImageRenders[@]})) || return 1
  local image pinned current
  while IFS=$'\t' read -r image pinned; do
    if current=$(crane digest "$image" 2>/dev/null) && [[ $current == sha256:* && $current != "$pinned" ]]; then
      return 0
    fi
  done < <(nix eval --json -f "$chartImagesFile" | jq -r 'to_entries[] | [.key, .value] | @tsv')
  return 1
}

# --- list -------------------------------------------------------------------

unit() { jq -nc --arg id "$1" --arg title "$2" --argjson automerge "$3" '{$id, $title, $automerge}'; }

list_units() {
  local name type owner repo ref locked want
  # Flake inputs (only the ones of this flake, not their own inputs). ("-":
  # not there; tab-separated fields can't be empty.)
  while IFS=$'\t' read -r name type locked owner repo ref; do
    if [[ $type == github ]]; then
      # A tag resolves to its commit (the ^{} line) when it's annotated.
      # GitHub out of reach: no update for it (not the end of the list).
      want=$( { git ls-remote "https://github.com/$owner/$repo" "$ref" "$ref^{}" 2>/dev/null || true; } | sort -k2 | awk 'END { print $1 }')
      [[ -n "$want" && "$want" != "$locked" ]] || continue
    fi
    unit "input:$name" "$name" true
  done < <(jq -r '.nodes as $nodes | $nodes[.root].inputs | to_entries[] | select(.value | type == "string")
    | $nodes[.value] as $n | [.key, $n.original.type, $n.locked.rev // "-", $n.original.owner // "-", $n.original.repo // "-", $n.original.ref // "HEAD"] | @tsv' flake.lock)

  # Helm charts.
  local f json chart version versions next
  while IFS= read -r f; do
    json=$(chartJson "$f")
    [[ "$(jq -r '.freeze // false' <<<"$json")" == true ]] && continue
    chart=$(jq -r .chart <<<"$json") version=$(jq -r .version <<<"$json")
    rel=${f#"$chartsDir"/}; rel=${rel%/default.nix}
    if ! versions=$(chartVersions "$(jq -r .repo <<<"$json")" "$chart"); then
      echo "warning: couldn't read $rel's chart repository" >&2; continue
    fi
    next=$(pick_version "$version" same <<<"$versions")
    if [[ -n "$next" ]]; then unit "chart:$rel" "chart $rel $version → $next" true; fi
    next=$(pick_version "$version" any <<<"$versions")
    if [[ -n "$next" ]]; then unit "chart-major:$rel" "chart $rel $version → $next (major)" false; fi
  done < <(chartFiles)

  # Pinned images.
  local ref image pinned current tag tags
  while IFS= read -r ref; do
    image=${ref%@*} pinned=${ref#*@} tag=${image##*:}
    if current=$(crane digest "$image" 2>/dev/null) && [[ "$current" != "$pinned" ]]; then
      unit "image:$image" "image $image (new digest)" true
    fi
    if tags=$(crane ls "${image%:*}" 2>/dev/null); then
      next=$(newer_tag "$tag" <<<"$tags")
      if [[ -n "$next" ]]; then unit "image-tag:$image" "image ${image%:*} $tag → $next" false; fi
    fi
  done < <(pinnedImages)

  # The Gateway API (its CRDs): a newer release in the same major version.
  if [[ -n $gatewayPin ]]; then
    version=$(gatewayVersion)
    if versions=$(gatewayVersions 2>/dev/null); then
      next=$(pick_version "$version" same <<<"$versions")
      if [[ -n "$next" ]]; then unit gateway-api:crds "Gateway API CRDs $version → $next" false; fi
    fi
  fi

  # The charts' images (pins/chart-images.nix): a tag that points to a new
  # build.
  if chart_images_moved; then unit chart-images "the charts' images (new digests)" true; fi
}

# --- apply ------------------------------------------------------------------

# Sets title, body (markdown) and kind for the outputs. Every step checks its
# own failure (the caller may run it where errexit doesn't apply), and a pin is
# written only once everything it needs is known.
apply_unit() {
  local id=$1 what=${1#*:}
  kind=${1%%:*}
  case $kind in
    input)
      local node old new url
      node=$(jq -r --arg n "$what" '.nodes[.root].inputs[$n]' flake.lock)
      old=$(jq -r --arg n "$node" '.nodes[$n].locked.rev // .nodes[$n].locked.narHash' flake.lock)
      local out
      out=$(nix flake update "$what" 2>&1) || { echo "$out" >&2; echo "$what: couldn't update the input" >&2; return 1; }
      grep -E "Updated input|•" <<<"$out" >&2 || true
      new=$(jq -r --arg n "$node" '.nodes[$n].locked.rev // .nodes[$n].locked.narHash' flake.lock)
      title="$what: update"
      body="Flake input \`$what\`: \`${old:0:12}\` → \`${new:0:12}\`."
      if [[ "$(jq -r --arg n "$node" '.nodes[$n].original.type' flake.lock)" == github ]]; then
        url="https://github.com/$(jq -r --arg n "$node" '.nodes[$n].original | "\(.owner)/\(.repo)"' flake.lock)"
        body+=$'\n\n'"Changes: $url/compare/$old...$new"
      fi
      ;;
    chart | chart-major)
      local f="$chartsDir/$what/default.nix" json chart repo version next
      json=$(chartJson "$f") || { echo "$what: couldn't read $f" >&2; return 1; }
      chart=$(jq -r .chart <<<"$json") repo=$(jq -r .repo <<<"$json") version=$(jq -r .version <<<"$json")
      next=$(chartVersions "$repo" "$chart" | pick_version "$version" "$([[ $kind == chart ]] && echo same || echo any)") \
        || { echo "$what: couldn't read the chart repository $repo" >&2; return 1; }
      [[ -n "$next" ]] || { echo "$what: already up to date" >&2; return 0; }
      pin_chart "$f" "$chart" "$repo" "$next" || { echo "$what: not updated" >&2; return 1; }
      note "chart $what: $version → $next"
      title="$what chart: $version → $next"
      body="Helm chart \`$chart\` ($repo): \`$version\` → \`$next\`."
      body+=$'\n\n'"Release notes: https://artifacthub.io/packages/search?ts_query_web=$chart"
      if [[ $kind == chart-major ]]; then
        body+=$'\n\n'"**A new major version**: read the release notes for breaking changes and migrations before merging."
      fi
      ;;
    image | image-tag)
      local image=$what ref pinned current name tag next
      ref=$(pinnedImages | grep -F "$image@" | head -1) || true
      [[ -n "$ref" ]] || { echo "$image isn't pinned anywhere" >&2; return 1; }
      pinned=${ref#*@} name=${image%:*} tag=${image##*:}
      if [[ $kind == image ]]; then
        current=$(crane digest "$image") && [[ $current == sha256:* ]] \
          || { echo "$image: couldn't read its digest" >&2; return 1; }
        [[ "$current" != "$pinned" ]] || { echo "$image: already up to date" >&2; return 0; }
        mapfile -t dirs < <(digestPaths); grep -rlF "$ref" "${dirs[@]}" | xargs sed -i "s|$ref|$image@$current|g"
        note "image $image: new digest"
        title="$image: new digest"
        body="Image \`$image\`: the tag now points to a new build (usually security fixes)."
      else
        next=$(crane ls "$name" | newer_tag "$tag") || { echo "$name: couldn't list its tags" >&2; return 1; }
        [[ -n "$next" ]] || { echo "$image: no newer tag" >&2; return 0; }
        current=$(crane digest "$name:$next") && [[ $current == sha256:* ]] \
          || { echo "$name:$next: couldn't read its digest" >&2; return 1; }
        mapfile -t dirs < <(digestPaths); grep -rlF "$ref" "${dirs[@]}" | xargs sed -i "s|$ref|$name:$next@$current|g"
        note "image $name: $tag → $next"
        title="$name: $tag → $next"
        body="Image \`$name\`: \`$tag\` → \`$next\`. A new version: check its release notes."
        if [[ "$(major "$tag")" != "$(major "$next")" ]]; then
          body+=$'\n\n'"**A new major version** (for a database, that can mean a data migration)."
        fi
      fi
      ;;
    gateway-api)
      local version next
      [[ -n $gatewayPin ]] || { echo "the Gateway API isn't pinned here" >&2; return 1; }
      version=$(gatewayVersion) || { echo "couldn't read $gatewayPin" >&2; return 1; }
      next=$(gatewayVersions | pick_version "$version" same) || { echo "couldn't list the Gateway API's releases" >&2; return 1; }
      [[ -n "$next" ]] || { echo "Gateway API: already up to date" >&2; return 0; }
      pin_gateway_api "$next" || { echo "Gateway API: not updated" >&2; return 1; }
      note "Gateway API CRDs: $version → $next"
      title="Gateway API CRDs: $version → $next"
      body="Gateway API CRDs (standard channel): \`$version\` → \`$next\`. The gateway (Traefik or Cilium) must support it: check its release notes."
      body+=$'\n\n'"Release notes: $gatewayRepo/releases/tag/v$next"
      ;;
    chart-images)
      ((${#chartImageRenders[@]})) || { echo "the charts' images aren't pinned here" >&2; return 1; }
      chart_images all || { echo "the charts' images: not updated" >&2; return 1; }
      title="the charts' images: new digests"
      body="The Helm charts' own images (\`$chartImagesFile\`): their tags now point to new builds (usually security fixes)."
      ;;
    *) echo "unknown unit: $id" >&2; return 1 ;;
  esac
}

# --- the VM tests an image bump affects --------------------------------------

# The pinned images (the nixlab repo's) and the VM tests' preloaded ones: a
# group per VM test, named after it.
imageFiles=(pins/images.nix "$chartImagesFile" pins/test-images.nix)
vmImagesFile=pins/vm-images.json

# A pin file's images, "<ref> <pin>" a line: images.nix and test-images.nix
# map names to refs, chart-images.nix maps refs to digests.
imageLines() {
  nix eval --json -f "$1" \
    | jq -r 'to_entries[] | select(.value | type == "string")
        | if (.value | startswith("sha256:")) then "\(.key) \(.value)" else "\(.value) \(.value)" end'
}

# The images whose pin changed since commit $1 (added, removed or a new tag or
# digest), one ref a line.
changedImages() {
  local base=$1 f dir
  dir=$(mktemp -d)
  for f in "${imageFiles[@]}"; do
    : > "$dir/old"; : > "$dir/new"
    if git cat-file -e "$base:$f" 2>/dev/null; then
      git show "$base:$f" > "$dir/old.nix"
      imageLines "$dir/old.nix" | sort -u > "$dir/old"
    fi
    if [[ -f $f ]]; then imageLines "$f" | sort -u > "$dir/new"; fi
    comm -3 "$dir/old" "$dir/new" | sed -E 's/^[[:space:]]+//; s/ .*//'
  done | sort -u
  rm -rf "$dir"
}

# An image as vm_images (update.nix) names it, "<name> <tag>": no digest, a
# registry (Docker Hub's official images under docker.io/library/), and the
# tag "latest" if it has none.
imageKey() {
  local ref=${1%@*} name tag
  ref=$(sed -E '/^[^/]+\.[a-z]+\//! s|^|docker.io/|; s|^docker\.io/([^/]+)(:[^/]*)?$|docker.io/library/\1\2|' <<<"$ref")
  if [[ ${ref##*/} == *:* ]]; then name=${ref%:*} tag=${ref##*:}; else name=$ref tag=latest; fi
  echo "$name $tag"
}

# The VM tests that preload an image whose pin changed since commit $1 (by
# name and tag, before or after the change): a bump marks them even where no
# render changes the way affected_tests compares them.
image_tests() {
  local base=$1 ref keys
  keys=$(changedImages "$base" | while IFS= read -r ref; do imageKey "$ref"; done \
    | jq -Rsc '[split("\n")[] | select(. != "") | split(" ") | {n: .[0], t: .[1]}]')
  [[ $keys != "[]" ]] || return 0
  { git show "$base:$vmImagesFile" 2>/dev/null || true; cat "$vmImagesFile" 2>/dev/null || true; } \
    | jq -r --argjson k "$keys" \
      'to_entries[] | select(any(.value[]; . as $i | any($k[]; .n == $i.imageName and .t == $i.finalImageTag))) | .key' \
    | sort -u
}

# --- test (CI) --------------------------------------------------------------

# The checks `apply` named: the quick ones together, then each VM test and
# node build on its own (several at once starve a runner).
run_tests() {
  local t
  local -a quick=() vms=()
  # Nothing to test is an error, never a pass: the list comes from apply, and
  # an empty one means it couldn't tell.
  [[ -n "${1// /}" ]] || { echo "update test: no checks given (apply couldn't tell which to run)" >&2; return 1; }
  for t in $1; do
    case $t in
      vm-*) vms+=(".#checks.x86_64-linux.$t") ;;
      node:*) vms+=(".#nixosConfigurations.${t#node:}.config.system.build.toplevel") ;;
      *) quick+=(".#checks.x86_64-linux.$t") ;;
    esac
  done
  # In batches: evaluating every check in one process exhausts a runner's
  # memory.
  local i
  for ((i = 0; i < ${#quick[@]}; i += 20)); do build_retry "${quick[@]:i:20}"; done
  for t in "${vms[@]}"; do build_retry "$t"; done
}

# --- land (CI) --------------------------------------------------------------

# Onto the current branch; conflicts in vm-images.json and chart-images.nix
# don't count (both are regenerated after landing everything).
cherry_pick() {
  local sha=$1 conflicts
  if ! git cherry-pick --no-commit "$sha" >/dev/null 2>&1; then
    conflicts=$(git diff --name-only --diff-filter=U)
    if [[ -n $conflicts ]] && ! grep -vxE 'pins/(vm-images\.json|chart-images\.nix)' <<<"$conflicts" >/dev/null; then
      # shellcheck disable=SC2086 # file names without spaces
      git checkout --ours -- $conflicts && git add $conflicts
    else
      git reset -q --hard HEAD
      return 1
    fi
  fi
  git diff --cached --quiet || git commit -q -C "$sha"
}

# Every unit's result (results/*.json from the CI jobs): the ones that passed
# and may merge by themselves go onto main, one commit each; the others become
# (or update) their own pull request.
land() {
  local dir=$1 r id title slug status automerge branch reason prbody
  local -a landed=() branches=() prs=() conflicts=() errors=()
  shopt -s nullglob
  local files=("$dir"/*.json)
  [[ ${#files[@]} -gt 0 ]] || { echo "No results." >&2; return 0; }
  # Onto the newest main (the run takes a while).
  git fetch -q origin main && git checkout -q -B main origin/main
  while IFS= read -r r; do
    id=$(jq -r .id <<<"$r") title=$(jq -r .title <<<"$r") slug=$(jq -r .slug <<<"$r")
    status=$(jq -r .status <<<"$r") automerge=$(jq -r .automerge <<<"$r")
    branch="update/$slug"
    case $status in
      none) continue ;;
      error) errors+=("$id"); continue ;;
    esac
    if [[ $status == pass && $automerge == true ]]; then
      git fetch -q origin "$branch"
      if cherry_pick FETCH_HEAD; then landed+=("$title"); branches+=("$branch"); else conflicts+=("$title"); fi
      continue
    fi
    if [[ $status == pass ]]; then reason="Tests passed. **Not merged automatically**: a new version is your decision."
    else reason="**Tests failed**, so it wasn't merged. See the run for the logs."; fi
    prbody="$reason"$'

'"$(jq -r .body <<<"$r")"$'

'"Tested in ${RUN_URL:-the weekly update run}. Every week this branch is rebuilt on the current main."
    gh pr create --base main --head "$branch" --title "$title" --body "$prbody" >/dev/null 2>&1       || gh pr edit "$branch" --title "$title" --body "$prbody" >/dev/null
    prs+=("$title")
  done < <(jq -sc 'sort_by(.id)[]' "${files[@]}")

  if [[ ${#landed[@]} -gt 0 ]]; then
    chart_images new
    vm_images
    git add -A
    git diff --cached --quiet || git commit -q -m "chore: the charts' and the VM tests' images"
    git push -q origin HEAD:main
    for branch in "${branches[@]}"; do
      gh pr close "$branch" --delete-branch >/dev/null 2>&1 || git push -q origin --delete "$branch" || true
    done
    # Pushes with the workflow's own token don't start other workflows.
    if [[ -f .github/workflows/k8s-render.yml ]]; then gh workflow run k8s-render.yml --ref main; fi
    gh workflow run ci.yml --ref main
  fi

  {
    echo "## Updates"
    echo
    [[ ${#landed[@]} == 0 ]] || { echo "**Merged** (tests passed):"; printf -- '- %s
' "${landed[@]}"; echo; }
    [[ ${#prs[@]} == 0 ]] || { echo "**Pull requests** (failed tests, or a new version to review):"; printf -- '- %s
' "${prs[@]}"; echo; }
    [[ ${#conflicts[@]} == 0 ]] || { echo "**Conflicted** with another update, retried next week:"; printf -- '- %s
' "${conflicts[@]}"; echo; }
    [[ ${#errors[@]} == 0 ]] || { echo "**Couldn't be prepared** (see their jobs):"; printf -- '- %s
' "${errors[@]}"; echo; }
  } | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
  [[ ${#errors[@]} == 0 ]]
}

output() {
  [[ -n "${GITHUB_OUTPUT:-}" ]] || return 0
  local d="EOF_$RANDOM$RANDOM"
  { echo "$1<<$d"; echo "$2"; echo "$d"; } >> "$GITHUB_OUTPUT"
}

# After Renovate (or a hand edit) changed pins: each changed chart's hash
# (Renovate can't compute it), and in the nixlab repo the changed charts'
# images (pins/chart-images.nix) and the VM tests' images.
fixup() {
  local f json chart repo version charts=0
  while IFS= read -r f; do
    [[ $f == */default.nix && -f $f ]] || continue
    json=$(chartJson "$f")
    chart=$(jq -r .chart <<<"$json") repo=$(jq -r .repo <<<"$json") version=$(jq -r .version <<<"$json")
    pin_chart "$f" "$chart" "$repo" "$version"
    note "chart $chart $version: hash updated"
    charts=1
  done < <([[ -d $chartsDir ]] && git diff --name-only HEAD -- "$chartsDir")
  # A new nixlab release in flake.nix (Renovate changes the tag): its entry
  # in flake.lock follows.
  if [[ -f flake.nix ]] && ! git diff --quiet HEAD -- flake.nix && grep -qE 'nixlab\.url[[:space:]]*=[[:space:]]*"github:thatbagu/nixlab/v' flake.nix; then
    nix flake update nixlab >&2
    note "nixlab: flake.lock follows the release in flake.nix"
  fi
  # The Gateway API's release (or its CRDs) changed by hand: its hash and
  # CRDs follow the version.
  if [[ -n $gatewayPin ]] && ! git diff --quiet HEAD -- "$gatewayPin" "$gatewayCrds"; then
    pin_gateway_api "$(gatewayVersion)"
    note "Gateway API $(gatewayVersion): hash and CRDs updated"
  fi
  if ((charts)); then chart_images new; fi
  vm_images
}

main() {
  case "${1:-all}" in
    list)
      list_units | jq -sc .
      ;;
    apply)
      [[ -n "${2:-}" ]] || { echo "usage: update apply <unit id>  (see: update list)" >&2; exit 2; }
      local kind="" title="" body="" r path tests
      declare -gA before=() after=()
      # shellcheck disable=SC2034 # read by affected_tests (in the nixlab repo)
      while read -r r path; do before[$r]=$path; done < <(snapshot)
      apply_unit "$2"
      git add -A
      if git diff --cached --quiet; then
        echo "Nothing to update for $2." >&2
        output changed false
        exit 0
      fi
      # A chart's new version: its images, by digest.
      if [[ $kind == chart || $kind == chart-major ]]; then chart_images new; fi
      vm_images
      git add -A
      # shellcheck disable=SC2034 # read by affected_tests (in the nixlab repo)
      while read -r r path; do after[$r]=$path; done < <(snapshot)
      output changed true
      output title "$title"
      output body "$body"
      # Its own step: a failure here fails apply (and so the unit), rather than
      # an empty list that tests nothing.
      tests=$(affected_tests "$kind" | sort -u | tr '\n' ' ')
      [[ -n "${tests// /}" ]] || { echo "Couldn't tell which checks to run for $2." >&2; exit 1; }
      output tests "$tests"
      echo "$title" >&2
      ;;
    all)
      local id kind title body
      while IFS= read -r id; do
        apply_unit "$id" || echo "warning: $id failed, skipped" >&2
      done < <(list_units | jq -r 'select(.automerge) | .id')
      git add -A
      if git diff --cached --quiet; then echo "Everything is up to date." >&2; exit 0; fi
      if ! git diff --cached --quiet HEAD -- "$chartsDir"; then chart_images new; fi
      vm_images
      git add -A
      echo; echo "Changed:"; sed 's/^/  /' "$summary"
      echo; echo "Not applied (your decision; see: update list):"
      list_units | jq -r 'select(.automerge | not) | "  " + .title'
      ;;
    vm-images)
      vm_images
      ;;
    chart-images)
      ((${#chartImageRenders[@]})) || { echo "chart-images: only in nixlab's repository (its charts' images)" >&2; exit 2; }
      chart_images all
      ;;
    fixup) fixup ;;
    test) run_tests "${2:-}" ;;
    land) land "${2:?usage: update land <results dir>}" ;;
    # For the tests (tests/unit/tools-sandbox.nix).
    _pick-version) pick_version "$2" "$3" ;;
    _newer-tag) newer_tag "$2" ;;
    _cherry-pick) cherry_pick "$2" ;;
    _pin-gateway-api) pin_gateway_api "$2" ;;
    _write-chart-images) write_chart_images ;;
    _image-tests) image_tests "${2:-HEAD}" ;;
    *) echo "usage: update [list | apply <unit id> | test <checks> | land <results dir> | vm-images | chart-images | fixup]" >&2; exit 2 ;;
  esac
}
