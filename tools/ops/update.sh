# The update tool's logic (see update.nix). update.nix sets library,
# pinsFormat and chartImagesCheck, defines vm_images, regenerate_docs,
# affected_tests and snapshot, and puts build_retry (build-retry.sh) in
# front.
#
# What's pinned lives in pins/default.nix (the decisions: Renovate and this
# tool change them) and pins/lock.json (what follows: hashes, the VM tests'
# images; written here only). pins/default.nix is read by evaluating it and
# written back whole in its one layout (lib/pins.nix format), never edited
# in place.
library="@library@"
pinsFile=pins/default.nix
lockFile=pins/lock.json
# A Nix file that formats pins (JSON, a release's url with "@version@" for
# its version) as pins/default.nix: lib/pins.nix format.
pinsFormat="@pinsFormat@"
# The check whose passthru.chartImages has every image nixlab's charts
# render without a digest, each with its chart (the nixlab repo only).
chartImagesCheck="@chartImagesCheck@"
# A Nix file that, given pins (pins/default.nix's path), says which
# definition owns which pin (owners: lib/update-units.nix ownerOf) and
# writes Renovate's groups from it (block, between markers): one update per
# app, the same in both.
pinOwners="@pinOwners@"
renovateConfig=renovate.json5
# Before pins/: a homelab repo's charts, one file each, and the images its
# apps pin inline (both still read; `fix` moves the charts into pins/).
legacyCharts=charts
legacyImageDirs=(apps)
# A failure inside $(...) fails it (affected_tests, the version lookups):
# otherwise a broken evaluation would just print nothing.
shopt -s inherit_errexit

summary=$(mktemp)
note() { echo "$*" | tee -a "$summary" >&2; }
major() { local v=${1#v}; v=${v%%[^0-9]*}; echo "$v"; }

# --- pins/default.nix and pins/lock.json -------------------------------------

# pins/default.nix as JSON (a release's url for the version "@version@"),
# {} when there's none yet.
pins_json() {
  [[ -f $pinsFile ]] || { echo '{}'; return 0; }
  nix eval --json -f "$pinsFile" --apply \
    'p: p // { releases = builtins.mapAttrs (_: r: r // { url = r.url "@version@"; }) (p.releases or { }); }'
}
# JSON on stdin: pins/default.nix in its one layout.
write_pins() {
  local json text
  json=$(mktemp)
  cat >"$json"
  mkdir -p "$(dirname "$pinsFile")"
  text=$(nix eval --raw --impure --expr "import $pinsFormat { json = builtins.readFile $json; }") \
    && [[ -n $text ]] || { rm -f "$json"; echo "couldn't write $pinsFile" >&2; return 1; }
  rm -f "$json"
  nixfmt <<<"$text" >"$pinsFile"
}
# jq on pins/default.nix: pins_edit <jq args...>
pins_edit() {
  local json
  json=$(pins_json) || { echo "couldn't read $pinsFile" >&2; return 1; }
  jq "$@" <<<"$json" | write_pins
}
lock_json() { if [[ -f $lockFile ]]; then cat "$lockFile"; else echo '{}'; fi; }
# jq on pins/lock.json: lock_edit <jq args...>
lock_edit() {
  local next
  next=$(lock_json | jq -S "$@") || { echo "couldn't write $lockFile" >&2; return 1; }
  mkdir -p "$(dirname "$lockFile")"
  printf '%s\n' "$next" >"$lockFile"
}

# The pinned images that updates follow: pins/default.nix's own (not the
# charts' own images, which follow their chart, nor the VM tests'
# fixtures), "name ref major" lines (major: "false" when the pin says its
# major version is data, images.<name>.major = false, lib/pins.nix: a
# database a newer major can't read the old one's files without a
# migration, never bumped that way); and, from before pins/, the ones a
# homelab repo's apps pin inline ("- ref true").
pinnedImages() {
  pins_json | jq -r '.images // {} | to_entries[]
    | (.value | type) as $t
    | select($t == "string" or ($t == "object" and ((.value.from // null) == null)))
    | [.key,
       (if $t == "string" then .value else .value.ref end),
       (if $t == "object" and .value.major == false then "false" else "true" end)]
    | select(.[1] | test("@sha256:[0-9a-f]{64}$")) | join(" ")'
  local d dirs=()
  for d in "${legacyImageDirs[@]}"; do [[ -d $d ]] && dirs+=("$d"); done
  ((${#dirs[@]})) || return 0
  { grep -rhoE '[a-z0-9.-]+\.[a-z]+/[a-z0-9./_-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}' "${dirs[@]}" || true; } \
    | sort -u | sed -E 's/^/- /; s/$/ true/'
}
warn_inline_images() {
  local inline
  inline=$(pinnedImages | awk '$1 == "-" { print $2 }')
  [[ -z $inline ]] || echo "warning: images pinned in apps/ (they still update, but belong in pins/default.nix: images.<name> = \"<ref>\", read as nixlab.images.<name>):"$'\n'"$inline" >&2
}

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
# a list on stdin: the newest of any (mode any, the default), the newest in
# the same major version (same), or the newest when that's a new major
# version (major; else nothing).
newer_tag() {
  local current=$1 mode=${2:-any} pattern best
  pattern=$(sed -E -e 's/[.+]/\\&/g' -e 's/[0-9]+/[0-9]+/g' <<<"$current")
  best=$( { grep -xE "$pattern" || true; } \
    | { if [[ $mode == same ]]; then while IFS= read -r t; do [[ "$(major "$t")" != "$(major "$current")" ]] || echo "$t"; done; else cat; fi; } \
    | { cat; echo "$current"; } | sort -V | tail -1)
  [[ "$best" != "$current" ]] || return 0
  [[ $mode != major || "$(major "$best")" != "$(major "$current")" ]] && echo "$best"
  return 0
}
# A chart repository's versions; none for an OCI one (no index.yaml:
# versions aren't listed, only pulled by a known one).
chartVersions() { [[ $1 == oci://* ]] || curl -fsSL "${1%/}/index.yaml" | yq -r ".entries[\"$2\"][].version"; }
# chart_hash <chart> <repo> <version>: the chart's hash (pulled and
# unpacked, then nix hash path). A chart that can't be downloaded fails it.
# An OCI repository (oci://...) has no --repo of its own: the chart is part
# of its reference (as lib/pins.nix's downloadHelmChart pulls it).
chart_hash() {
  local tmp hash
  tmp=$(mktemp -d)
  if [[ $2 == oci://* ]]; then
    if ! helm pull "$2/$1" --version "$3" --destination "$tmp" --untar >&2; then
      rm -rf "$tmp"
      echo "couldn't download chart $1 $3" >&2
      return 1
    fi
  elif ! helm pull "$1" --repo "$2" --version "$3" --destination "$tmp" --untar >&2; then
    rm -rf "$tmp"
    echo "couldn't download chart $1 $3" >&2
    return 1
  fi
  if ! hash=$(nix hash path --type sha256 --sri "$tmp/$1") || [[ $hash != sha256-* ]]; then
    rm -rf "$tmp"
    echo "couldn't download chart $1 $3" >&2
    return 1
  fi
  rm -rf "$tmp"
  echo "$hash"
}
# The pinned charts: "name chart repo version" lines (no freeze = true).
chartPins() {
  pins_json | jq -r '.charts // {} | to_entries[] | select(.value.freeze != true)
    | [.key, (.value.chart // (.key | split("/") | last)), .value.repo, .value.version] | @tsv'
}
# A release's versions (x.y.z, from the v<x.y.z> tags of its repository).
releaseVersions() { git ls-remote --tags --refs "$1" | sed -nE 's|.*refs/tags/v([0-9]+\.[0-9]+\.[0-9]+)$|\1|p'; }
# release_hash <url>: the release file's hash. A release that can't be
# downloaded fails it. The file itself is never written: whatever pins it
# (the Gateway API's install, in nixlab) fetches it by this hash at
# evaluation, a fixed-output fetch.
release_hash() {
  local tmp hash
  tmp=$(mktemp -d)
  if ! curl -fsSL "$1" -o "$tmp/file" \
    || ! hash=$(nix hash file --type sha256 --sri "$tmp/file") || [[ $hash != sha256-* ]]; then
    rm -rf "$tmp"
    echo "couldn't download $1" >&2
    return 1
  fi
  rm -rf "$tmp"
  echo "$hash"
}

# pins/lock.json's charts and releases for pins/default.nix: an entry kept
# while its chart or release is the same, a new hash for one that changed,
# and none for one that's gone. Each hash is known before anything's
# written; one that can't be downloaded fails it, its entry as it was (the
# others written).
# shellcheck disable=SC2016 # jq programs (pins_edit, lock_edit)
lock_pins() {
  local pins lock name chart repo version url hash failed=0 next
  pins=$(pins_json) || { echo "couldn't read $pinsFile" >&2; return 1; }
  lock=$(lock_json)
  next='{"charts":{},"releases":{}}'
  # keep <charts|releases> <name>: next with the lock's entry, if any.
  keep() { jq -c --arg k "$1" --arg n "$2" --argjson l "$lock" 'if $l[$k][$n] then .[$k][$n] = $l[$k][$n] else . end' <<<"$next"; }
  while IFS=$'\t' read -r name chart repo version; do
    [[ -n $name ]] || continue
    hash=$(jq -r --arg n "$name" --arg c "$chart" --arg r "$repo" --arg v "$version" \
      '.charts[$n] // {} | select(.chart == $c and .repo == $r and .version == $v) | .hash' <<<"$lock")
    if [[ -z $hash ]]; then
      if hash=$(chart_hash "$chart" "$repo" "$version"); then note "chart $name $version: hash"; else failed=1; next=$(keep charts "$name"); continue; fi
    fi
    next=$(jq -c --arg n "$name" --arg c "$chart" --arg r "$repo" --arg v "$version" --arg h "$hash" \
      '.charts[$n] = { chart: $c, hash: $h, repo: $r, version: $v }' <<<"$next")
  done < <(jq -r '.charts // {} | to_entries[]
    | [.key, (.value.chart // (.key | split("/") | last)), .value.repo, .value.version] | @tsv' <<<"$pins")
  while IFS=$'\t' read -r name version url; do
    [[ -n $name ]] || continue
    hash=$(jq -r --arg n "$name" --arg v "$version" --arg u "$url" \
      '.releases[$n] // {} | select(.version == $v and .url == $u) | .hash' <<<"$lock")
    if [[ -z $hash ]]; then
      if hash=$(release_hash "$url"); then note "release $name $version: hash"; else failed=1; next=$(keep releases "$name"); continue; fi
    fi
    next=$(jq -c --arg n "$name" --arg v "$version" --arg u "$url" --arg h "$hash" \
      '.releases[$n] = { hash: $h, url: $u, version: $v }' <<<"$next")
  done < <(jq -r '.releases // {} | to_entries[] | .value.version as $v
    | [.key, $v, (.value.url | gsub("@version@"; $v))] | @tsv' <<<"$pins")
  lock_edit --argjson n "$next" '.charts = $n.charts | .releases = $n.releases
    | if .charts == {} then del(.charts) else . end | if .releases == {} then del(.releases) else . end'
  return "$failed"
}

# The nixlab repo only: pins/default.nix icons.names and pins/lock.json
# icons.hashes, from every icon a catalog entry's meta.icon names
# (packages.catalog-site.usedIcons, lib/build/catalog-site.nix): the entry's
# own data, so a new one needs no edit here, only its pinned repository
# (icons.repo) and commit (icons.commit) in pins/default.nix. A hash is kept
# while the pinned commit is the same, fetched once otherwise; an icon no
# entry uses any more is dropped.
# shellcheck disable=SC2016 # jq programs (pins_edit, lock_edit)
icon_pins() {
  [[ $library == true ]] || return 0
  local used commit repo pins lock current name url hash failed=0 names='[]' hashes='{}'
  used=$(nix eval --json .#packages.x86_64-linux.catalog-site.usedIcons | jq -r 'sort[] | select(. != "")') \
    || { echo "couldn't read the catalog's used icons" >&2; return 1; }
  pins=$(pins_json) || { echo "couldn't read $pinsFile" >&2; return 1; }
  commit=$(jq -r '.icons.commit // empty' <<<"$pins")
  repo=$(jq -r '.icons.repo // empty' <<<"$pins")
  if [[ -z $used ]]; then
    [[ -n $commit ]] || return 0
  elif [[ -z $commit || -z $repo ]]; then
    echo "pins/default.nix: icons.repo and icons.commit need setting (used: $used)" >&2
    return 1
  fi
  echo "==> Pinning the catalog's icons ($pinsFile)" >&2
  lock=$(lock_json)
  current=false
  [[ -n $commit && "$(jq -r '.icons.commit // empty' <<<"$lock")" == "$commit" ]] && current=true
  while IFS= read -r name; do
    [[ -n $name ]] || continue
    names=$(jq -c --arg n "$name" '. + [$n]' <<<"$names")
    hash=""
    [[ $current == true ]] && hash=$(jq -r --arg n "$name" '.icons.hashes[$n] // empty' <<<"$lock")
    if [[ -z $hash ]]; then
      url="https://raw.githubusercontent.com/$repo/$commit/svg/$name.svg"
      if hash=$(release_hash "$url"); then note "icon $name: hash"; else failed=1; continue; fi
    fi
    hashes=$(jq -c --arg n "$name" --arg h "$hash" '.[$n] = $h' <<<"$hashes")
  done <<<"$used"
  pins_edit --argjson n "$names" '.icons.names = $n' || failed=1
  lock_edit --arg c "$commit" --argjson h "$hashes" '.icons = { commit: $c, hashes: $h }' || failed=1
  return "$failed"
}

# --- versions: each catalog entry's two sides on one release -----------------

# A fixed-output derivation's hash, from its build with a placeholder one
# (lib.fakeHash, what lib/catalog.nix gives until the lock has it): nix
# says the real one ("got: sha256-...").
fod_hash() {
  local out hash
  if out=$(nix build --no-link "$1" 2>&1); then
    echo "$1: built without a hash mismatch (it doesn't use a placeholder hash)" >&2
    return 1
  fi
  hash=$(grep -oE 'got: +sha256-[A-Za-z0-9+/=]+' <<<"$out" | head -1 | awk '{ print $2 }')
  [[ -n $hash ]] || { echo "$out" >&2; echo "$1: couldn't work out its hash" >&2; return 1; }
  echo "$hash"
}

# An image follower's hashes (follow_versions): each of its sources' src,
# and npmDeps or cargoDeps when it has them, into pins/lock.json, in order
# (its dependencies are fetched from its source: that one first).
# shellcheck disable=SC2016 # jq programs (lock_edit)
source_hashes() {
  local attr=$1 app=$2 sources=$3 s kind hash
  while IFS=$'\t' read -r s kind; do
    hash=$(fod_hash "$attr.native.\"$app\".sources.\"$s\".$kind" </dev/null) || return 1
    lock_edit --arg a "$app" --arg s "$s" --arg k "$kind" --arg h "$hash" '.native[$a].sources[$s][$k] = $h' || return 1
  done < <(jq -r 'to_entries[] | .key as $s | .value
    | (["src"] + (if .npm then ["npmDeps"] else [] end) + (if .cargo then ["cargoDeps"] else [] end))[]
    | [$s, .] | @tsv' <<<"$sources")
}

# Each catalog entry's native package and image on one release (its
# `version`, lib/catalog.nix; the plan from the flake's
# legacyPackages.x86_64-linux.nixlabVersions, lib/build/versions.nix):
#   follows = "nixpkgs": the image's tag set to nixpkgs' package version
#     (pins/default.nix, with its digest), when they differ;
#   follows = "image": the native package's hashes at the image's version
#     computed again (pins/lock.json native.<app>: each source's src,
#     npmDeps, cargoDeps; native.<app>.nuget.<source>: its .NET
#     dependencies, from its package's fetch-deps), when the lock has none
#     for that version.
# No nixlabVersions (a flake without it): nothing to do.
# shellcheck disable=SC2016 # jq programs (pins_edit, lock_edit)
follow_versions() {
  local attr=".#legacyPackages.x86_64-linux.nixlabVersions" has plan failed=0
  local app image repo tag want version digest s file out sources
  has=$(nix eval --json .#legacyPackages.x86_64-linux --apply 'p: p ? nixlabVersions' 2>/dev/null) || has=false
  [[ $has == true ]] || return 0
  echo "==> The catalog's versions (each app's native package and image on one release)" >&2
  plan=$(nix eval --json "$attr.plan") || { echo "couldn't read the catalog's versions" >&2; return 1; }
  # follows = "nixpkgs": the image's tag.
  while IFS=$'\t' read -r app image repo tag want; do
    [[ -n $app ]] || continue
    if ! digest=$(crane digest "$repo:$want" </dev/null) || [[ $digest != sha256:* ]]; then
      echo "$app: nixpkgs has $want, but its image $repo:$want isn't published (yet): left at $tag" >&2
      failed=1
      continue
    fi
    pins_edit --arg n "$image" --arg r "$repo:$want@$digest" \
      '.images[$n] |= (if type == "object" then .ref = $r else $r end)' || { failed=1; continue; }
    note "$app: image follows nixpkgs: $tag → $want"
  done < <(jq -r 'to_entries[] | select(.value.follows == "nixpkgs" and .value.update)
    | [.key, .value.image, .value.repo, .value.tag, .value.wantTag] | @tsv' <<<"$plan")
  # follows = "image": the native package's hashes at the image's version.
  while IFS=$'\t' read -r app version; do
    [[ -n $app ]] || continue
    echo "$app $version: its native package's hashes" >&2
    # From nothing: each hash a placeholder until it's written below.
    lock_edit --arg a "$app" --arg v "$version" '.native[$a] = { sources: {}, version: $v }' || { failed=1; continue; }
    sources=$(jq -c --arg a "$app" '.[$a].sources' <<<"$plan")
    if ! source_hashes "$attr" "$app" "$sources" </dev/null; then
      echo "$app: its hashes couldn't be computed" >&2
      failed=1
      continue
    fi
    # Its .NET dependencies (after the hashes: fetch-deps builds what its
    # package needs, its sources among them), into pins/lock.json
    # native.<app>.nuget.<source> (every lock in one file: no pins/nuget/).
    s=$(jq -r 'to_entries[] | select(.value.nuget) | .key' <<<"$sources" | head -1)
    if [[ -n $s ]]; then
      file=$(mktemp)
      if ! out=$(nix build --no-link --print-out-paths "$attr.native.\"$app\".package.fetch-deps" </dev/null) \
        || ! "$out" "$file" </dev/null >&2; then
        echo "$app: its .NET dependencies couldn't be fetched" >&2
        rm -f "$file"
        failed=1
        continue
      fi
      lock_edit --arg a "$app" --arg s "$s" --slurpfile f "$file" '.native[$a].nuget[$s] = $f[0]' \
        || { rm -f "$file"; failed=1; continue; }
      rm -f "$file"
    fi
    note "$app: native package follows its image: $version (its hashes)"
  done < <(jq -r 'to_entries[] | select(.value.follows == "image" and .value.stale)
    | [.key, .value.version] | @tsv' <<<"$plan")
  # The lock's entries for apps that no longer follow their image: gone.
  lock_edit --argjson p "$plan" '
    if .native then .native |= with_entries(select(.key as $a | $p[$a].follows == "image")) else . end
    | if .native == {} then del(.native) else . end' || failed=1
  return "$failed"
}

# --- the charts' images (the nixlab repo) ------------------------------------

# A pinned image's name: its repository's path (the registry and "library"
# left out, repeated parts once: "metallb-speaker", "grafana"), and its tag
# too when that name is taken.
image_name() {
  local ref=$1 path
  path=${ref%@*}
  [[ ${path%%/*} == *[.:]* || ${path%%/*} == localhost ]] && path=${path#*/}
  [[ ${path##*/} == *:* ]] && path=${path%:*}
  awk -F/ '{ out = ""; prev = ""; for (i = 1; i <= NF; i++) { if ($i == "library" || $i == prev) continue; out = out (out == "" ? "" : "-") $i; prev = $i } print out }' <<<"$path"
}
image_tag() { local base=${1%@*}; if [[ ${base##*/} == *:* ]]; then echo "${base##*:}"; else echo latest; fi; }

# The charts' own images in pins/default.nix (from = "chart:<chart>"):
# every image nixlab's charts render without a digest and no other pin
# covers, with its digest. The images and their charts come from the
# chart-images check (passthru.chartImages), the digests from the
# registries (crane; an image without a registry is Docker Hub's). Mode new
# (a chart changed): only the images not pinned yet are looked up, the
# others keep theirs. Mode all: every digest again (a tag may point to a new
# build). Images no chart renders any more are dropped; those that run by
# tag (byDigest = false) stay as they are.
chart_images() {
  local mode=${1:-new} wanted pins image chart digest old name next
  [[ $library == true ]] || return 0
  echo "==> Pinning the charts' images ($pinsFile)" >&2
  wanted=$(nix eval --json ".#checks.x86_64-linux.$chartImagesCheck.chartImages") \
    || { echo "couldn't read the charts' images" >&2; return 1; }
  pins=$(pins_json) || { echo "couldn't read $pinsFile" >&2; return 1; }
  # The pins without the charts' images (but those by tag), and what the
  # charts' images had: "image digest name".
  next=$(jq -c '.images |= with_entries(select((.value | type) == "string" or (.value.from // "" | startswith("chart:") | not) or .value.byDigest == false))' <<<"$pins")
  local -A had=() hadName=() taken=()
  while IFS=$'\t' read -r name image digest; do
    had[$image]=$digest hadName[$image]=$name
  done < <(jq -r '.images // {} | to_entries[] | select((.value | type) == "object" and (.value.from // "" | startswith("chart:")) and .value.byDigest != false)
    | (.value.ref | split("@")) as $r | [.key, $r[0], ($r[1] // "")] | @tsv' <<<"$pins")
  while IFS= read -r name; do taken[$name]=1; done < <(jq -r '.images // {} | keys[]' <<<"$next")
  # Covered already: an image another pin has with its digest.
  local -A covered=()
  while IFS= read -r image; do covered[$image]=1; done < <(jq -r '.images // {} | to_entries[]
    | (if (.value | type) == "string" then .value else .value.ref end) | select(test("@sha256:")) | split("@")[0]' <<<"$next")
  local -a todo=()
  while IFS=$'\t' read -r image chart; do
    [[ -z ${covered[$image]:-} ]] || continue
    old=${had[$image]:-}
    digest=$old
    if [[ $mode == all || -z $old ]]; then
      if digest=$(crane digest "$image" 2>/dev/null) && [[ $digest == sha256:* ]]; then
        if [[ -z $old ]]; then note "chart image $image: pinned"; elif [[ $digest != "$old" ]]; then note "chart image $image: new digest"; fi
      else
        # Out of reach: the digest it had, if any (the chart-images check
        # names an image left without one).
        digest=$old
        echo "warning: couldn't read the digest of $image${old:+ (kept its pin)}" >&2
      fi
    fi
    [[ -n $digest ]] || continue
    # Its name: the one it had, else a free one.
    name=${hadName[$image]:-}
    if [[ -n $name && -z ${taken[$name]:-} ]]; then taken[$name]=1; else todo+=("$image"$'\t'"$chart"$'\t'"$digest"); continue; fi
    next=$(jq -c --arg n "$name" --arg r "$image@$digest" --arg c "chart:$chart" '.images[$n] = { from: $c, ref: $r }' <<<"$next")
  done < <(jq -r 'to_entries[] | [.key, .value] | @tsv' <<<"$wanted" | LC_ALL=C sort)
  # The new ones' names: free ones (an image's tag after a name that's taken,
  # or that two new images would share).
  local entry base count
  local -A wantedBase=()
  for entry in "${todo[@]}"; do
    IFS=$'\t' read -r image chart digest <<<"$entry"
    base=$(image_name "$image"); wantedBase[$base]=$(( ${wantedBase[$base]:-0} + 1 ))
  done
  for entry in "${todo[@]}"; do
    IFS=$'\t' read -r image chart digest <<<"$entry"
    base=$(image_name "$image") count=${wantedBase[$base]}
    name=$base
    if [[ -n ${taken[$name]:-} || $count -gt 1 ]]; then
      name="$base-$(image_tag "$image" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-//; s/-$//')"
    fi
    [[ -z ${taken[$name]:-} ]] || { echo "chart image $image: its name $name is taken" >&2; return 1; }
    taken[$name]=1
    next=$(jq -c --arg n "$name" --arg r "$image@$digest" --arg c "chart:$chart" '.images[$n] = { from: $c, ref: $r }' <<<"$next")
  done
  write_pins <<<"$next"
}
# The charts' own images pinned by digest: "name image digest" lines.
chartImagePins() {
  pins_json | jq -r '.images // {} | to_entries[] | select((.value | type) == "object" and (.value.from // "" | startswith("chart:")) and .value.byDigest != false)
    | (.value.ref | split("@")) as $r | select(($r | length) == 2) | [.key, $r[0], $r[1]] | @tsv'
}

# --- before pins/ ------------------------------------------------------------

# A homelab repo's charts/<repo>/<chart>/default.nix (one file each, before
# pins/): into pins/default.nix (charts."<repo>/<chart>") and their hashes
# into pins/lock.json, then charts/ goes.
# shellcheck disable=SC2016 # jq programs (pins_edit, lock_edit)
migrate() {
  local f rel json pins
  [[ -d $legacyCharts ]] || return 0
  pins=$(pins_json) || { echo "couldn't read $pinsFile" >&2; return 1; }
  while IFS= read -r f; do
    rel=${f#"$legacyCharts"/}; rel=${rel%/default.nix}
    json=$(nix eval --json -f "$f") || { echo "couldn't read $f" >&2; return 1; }
    pins=$(jq -c --arg n "$rel" --argjson c "$json" '.charts[$n] = ($c | del(.chartHash)
      | if .chart == ($n | split("/") | last) then del(.chart) else . end)' <<<"$pins")
    lock_edit --arg n "$rel" --argjson c "$json" '.charts[$n] = { chart: $c.chart, hash: $c.chartHash, repo: $c.repo, version: $c.version }'
    note "chart $rel: moved from $f to $pinsFile"
  done < <(find "$legacyCharts" -mindepth 3 -maxdepth 3 -name default.nix | sort)
  write_pins <<<"$pins"
  rm -rf "$legacyCharts"
}

# --- one update per app -----------------------------------------------------

# Every single change is an update's part (an "atom"): a flake input, a
# chart's version, an image's digest or tag, a release, a chart's image's
# digest. Parts are grouped into updates by the definition that owns their
# pin (lib/pin-owners.nix, lib/update-units.nix), the same groups Renovate
# makes (renovate.json5, written by fix):
#   update:<definition>   its chart in the same major version, the chart's
#                         images' and its images' new digests (merged by
#                         itself once its tests pass)
#   version:<definition>  its images' newer tags in the same major version,
#                         its releases' (never merged by itself)
#   major:<definition>    its chart's and images' new major versions (never
#                         merged by itself)
# A pin nobody owns, or several share, is an update of its own, by its
# part's id (chart:, chart-major:, image:, image-tag:, image-major:,
# release:, chart-image:); so is each flake input (input:).

# Who owns which pin: { images: { <name>: "<kind>/<name>" }, charts, releases },
# read once (load_owners).
owners='{}'
load_owners() {
  owners=$(nix eval --json -f "$pinOwners" --argstr pins "$PWD/$pinsFile" owners) \
    || { echo "couldn't tell which definition owns which pin ($pinOwners): see the error above" >&2; return 1; }
}
# unit_key <part kind> <section> <pin name> <part id>: the update the part
# belongs to.
unit_key() {
  local def
  def=$(jq -r --arg s "$2" --arg n "$3" '.[$s][$n] // empty' <<<"$owners")
  if [[ -z $def ]]; then echo "$4"; return 0; fi
  case $1 in
    chart | image | chart-image) echo "update:$def" ;;
    image-tag | release) echo "version:$def" ;;
    chart-major | image-major) echo "major:$def" ;;
    *) echo "$4" ;;
  esac
}
part() { jq -nc --arg id "$1" --arg key "$2" --arg title "$3" --argjson automerge "$4" '{$id, $key, $title, $automerge}'; }
# Parts grouped into updates (JSON lines on stdin): [{ id, title,
# automerge, parts }], by id. An owned update's title names its definition.
group_units() {
  jq -sc 'group_by(.key) | map(
      .[0].key as $k | ($k | sub("^[^:]*:"; "")) as $def
      | { id: $k, automerge: all(.automerge), parts: map(.id),
          title: (if $k == .[0].id then .[0].title else $def + ": " + (map(.title) | join("; ")) end) })
    | sort_by(.id)'
}

# The parts that have an update, as JSON lines; only those of the update (or
# the part) $1, when given, and nothing else is looked up.
parts() {
  local want=${1:-} name type owner repo ref locked rev k1 k2 k3
  wants() { [[ -z $want || $want == "$1" || $want == "$2" ]]; }
  # Flake inputs (only the ones of this flake, not their own inputs). ("-":
  # not there; tab-separated fields can't be empty.)
  while IFS=$'\t' read -r name type locked owner repo ref; do
    wants "input:$name" "input:$name" || continue
    if [[ $type == github ]]; then
      # A tag resolves to its commit (the ^{} line) when it's annotated.
      # GitHub out of reach: no update for it (not the end of the list).
      rev=$( { git ls-remote "https://github.com/$owner/$repo" "$ref" "$ref^{}" 2>/dev/null || true; } | sort -k2 | awk 'END { print $1 }')
      [[ -n "$rev" && "$rev" != "$locked" ]] || continue
    fi
    part "input:$name" "input:$name" "$name" true
  done < <(jq -r '.nodes as $nodes | $nodes[.root].inputs | to_entries[] | select(.value | type == "string")
    | $nodes[.value] as $n | [.key, $n.original.type, $n.locked.rev // "-", $n.original.owner // "-", $n.original.repo // "-", $n.original.ref // "HEAD"] | @tsv' flake.lock)

  # Helm charts.
  local chart version versions next
  while IFS=$'\t' read -r name chart repo version; do
    k1=$(unit_key chart charts "$name" "chart:$name") k2=$(unit_key chart-major charts "$name" "chart-major:$name")
    wants "chart:$name" "$k1" || wants "chart-major:$name" "$k2" || continue
    if ! versions=$(chartVersions "$repo" "$chart"); then
      echo "warning: couldn't read $name's chart repository" >&2; continue
    fi
    next=$(pick_version "$version" same <<<"$versions")
    if [[ -n "$next" ]] && wants "chart:$name" "$k1"; then part "chart:$name" "$k1" "chart $name $version → $next" true; fi
    next=$(pick_version "$version" any <<<"$versions")
    if [[ -n "$next" ]] && wants "chart-major:$name" "$k2"; then part "chart-major:$name" "$k2" "chart $name $version → $next (major)" false; fi
  done < <(chartPins)

  # Pinned images (an inline one, from before pins/, is nobody's: "-").
  local image pinned current tag tags major
  while read -r name ref major; do
    image=${ref%@*} pinned=${ref#*@} tag=${image##*:}
    k1=$(unit_key image images "$name" "image:$image")
    k2=$(unit_key image-tag images "$name" "image-tag:$image")
    k3=$(unit_key image-major images "$name" "image-major:$image")
    if wants "image:$image" "$k1" && current=$(crane digest "$image" 2>/dev/null) && [[ "$current" != "$pinned" ]]; then
      part "image:$image" "$k1" "image $image (new digest)" true
    fi
    if { wants "image-tag:$image" "$k2" || wants "image-major:$image" "$k3"; } && tags=$(crane ls "${image%:*}" 2>/dev/null); then
      next=$(newer_tag "$tag" same <<<"$tags")
      if [[ -n "$next" ]] && wants "image-tag:$image" "$k2"; then part "image-tag:$image" "$k2" "image ${image%:*} $tag → $next" false; fi
      if [[ $major != false ]]; then
        next=$(newer_tag "$tag" major <<<"$tags")
        if [[ -n "$next" ]] && wants "image-major:$image" "$k3"; then part "image-major:$image" "$k3" "image ${image%:*} $tag → $next (major)" false; fi
      fi
    fi
  done < <(pinnedImages)
  [[ -n $want ]] || warn_inline_images

  # Releases: a newer one in the same major version.
  while IFS=$'\t' read -r name version tags; do
    k1=$(unit_key release releases "$name" "release:$name")
    wants "release:$name" "$k1" || continue
    if versions=$(releaseVersions "$tags" 2>/dev/null); then
      next=$(pick_version "$version" same <<<"$versions")
      if [[ -n "$next" ]]; then part "release:$name" "$k1" "$name $version → $next" false; fi
    fi
  done < <(pins_json | jq -r '.releases // {} | to_entries[] | [.key, .value.version, .value.tags] | @tsv')

  # The charts' own images: a tag that points to a new build.
  while IFS=$'\t' read -r name image pinned; do
    k1=$(unit_key chart-image images "$name" "chart-image:$name")
    wants "chart-image:$name" "$k1" || continue
    if current=$(crane digest "$image" 2>/dev/null) && [[ $current == sha256:* && $current != "$pinned" ]]; then
      part "chart-image:$name" "$k1" "chart image $image (new digest)" true
    fi
  done < <(chartImagePins)
}

list_units() { parts | group_units; }

# --- apply ------------------------------------------------------------------

# Sets title, body (markdown) and kind for the outputs. Every step checks its
# own failure (the caller may run it where errexit doesn't apply), and a pin is
# written only once everything it needs is known.
# shellcheck disable=SC2016 # jq programs (pins_edit, lock_edit)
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
      local line chart repo version next hash
      line=$(chartPins | awk -F'\t' -v n="$what" '$1 == n') || true
      [[ -n $line ]] || { echo "$what: no such chart in $pinsFile" >&2; return 1; }
      IFS=$'\t' read -r _ chart repo version <<<"$line"
      next=$(chartVersions "$repo" "$chart" | pick_version "$version" "$([[ $kind == chart ]] && echo same || echo any)") \
        || { echo "$what: couldn't read the chart repository $repo" >&2; return 1; }
      [[ -n "$next" ]] || { echo "$what: already up to date" >&2; return 0; }
      hash=$(chart_hash "$chart" "$repo" "$next") || { echo "$what: not updated" >&2; return 1; }
      pins_edit --arg n "$what" --arg v "$next" '.charts[$n].version = $v' || return 1
      lock_edit --arg n "$what" --arg c "$chart" --arg r "$repo" --arg v "$next" --arg h "$hash" \
        '.charts[$n] = { chart: $c, hash: $h, repo: $r, version: $v }' || return 1
      note "chart $what: $version → $next"
      title="$what chart: $version → $next"
      body="Helm chart \`$chart\` ($repo): \`$version\` → \`$next\`."
      body+=$'\n\n'"Release notes: https://artifacthub.io/packages/search?ts_query_web=$chart"
      if [[ $kind == chart-major ]]; then
        body+=$'\n\n'"**A new major version**: read the release notes for breaking changes and migrations before merging."
      fi
      ;;
    image | image-tag | image-major)
      local image=$what line name ref pinMajor pinned current tag next new dirs=()
      line=$(pinnedImages | awk -v i="$image@" 'index($2, i) == 1' | head -1) || true
      [[ -n "$line" ]] || { echo "$image isn't pinned anywhere" >&2; return 1; }
      read -r name ref pinMajor <<<"$line"
      [[ $kind != image-major || $pinMajor != false ]] \
        || { echo "$image: its major version is pinned data (images.<name>.major = false): a database a newer major can't read the old one's files without a migration, done by hand" >&2; return 1; }
      pinned=${ref#*@} tag=${image##*:}
      if [[ $kind == image ]]; then
        current=$(crane digest "$image") && [[ $current == sha256:* ]] \
          || { echo "$image: couldn't read its digest" >&2; return 1; }
        [[ "$current" != "$pinned" ]] || { echo "$image: already up to date" >&2; return 0; }
        new="$image@$current"
        note "image $image: new digest"
        title="$image: new digest"
        body="Image \`$image\`: the tag now points to a new build (usually security fixes)."
      else
        next=$(crane ls "${image%:*}" | newer_tag "$tag" "$([[ $kind == image-tag ]] && echo same || echo major)") \
          || { echo "${image%:*}: couldn't list its tags" >&2; return 1; }
        [[ -n "$next" ]] || { echo "$image: no newer tag" >&2; return 0; }
        current=$(crane digest "${image%:*}:$next") && [[ $current == sha256:* ]] \
          || { echo "${image%:*}:$next: couldn't read its digest" >&2; return 1; }
        new="${image%:*}:$next@$current"
        note "image ${image%:*}: $tag → $next"
        title="${image%:*}: $tag → $next"
        body="Image \`${image%:*}\`: \`$tag\` → \`$next\`. A new version: check its release notes."
        if [[ "$(major "$tag")" != "$(major "$next")" ]]; then
          body+=$'\n\n'"**A new major version** (for a database, that can mean a data migration)."
        fi
      fi
      if [[ $name != - ]]; then
        pins_edit --arg n "$name" --arg r "$new" \
          '.images[$n] |= (if type == "object" then .ref = $r else $r end)' || return 1
      else
        # Pinned inline in apps/ (before pins/).
        local d; for d in "${legacyImageDirs[@]}"; do [[ -d $d ]] && dirs+=("$d"); done
        grep -rlF "$ref" "${dirs[@]}" | xargs sed -i "s|$ref|$new|g"
      fi
      ;;
    release)
      local version tags url next hash
      IFS=$'\t' read -r version tags < <(pins_json | jq -r --arg n "$what" '.releases[$n] // empty | [.version, .tags] | @tsv') || true
      [[ -n ${version:-} ]] || { echo "$what: no such release in $pinsFile" >&2; return 1; }
      next=$(releaseVersions "$tags" | pick_version "$version" same) || { echo "$what: couldn't list its releases" >&2; return 1; }
      [[ -n "$next" ]] || { echo "$what: already up to date" >&2; return 0; }
      url=$(pins_json | jq -r --arg n "$what" --arg v "$next" '.releases[$n].url | gsub("@version@"; $v)')
      hash=$(release_hash "$url") || { echo "$what: not updated" >&2; return 1; }
      pins_edit --arg n "$what" --arg v "$next" '.releases[$n].version = $v' || return 1
      lock_edit --arg n "$what" --arg v "$next" --arg u "$url" --arg h "$hash" '.releases[$n] = { hash: $h, url: $u, version: $v }' || return 1
      note "$what: $version → $next"
      title="$what: $version → $next"
      body="Release \`$what\`: \`$version\` → \`$next\` ($url). Whatever uses it fetches it by this hash: check the release notes for what changed."
      body+=$'\n\n'"Release notes: $tags/releases/tag/v$next"
      ;;
    chart-image)
      local line image pinned current
      line=$(chartImagePins | awk -F'\t' -v n="$what" '$1 == n') || true
      [[ -n $line ]] || { echo "$what: no such chart image in $pinsFile" >&2; return 1; }
      IFS=$'\t' read -r _ image pinned <<<"$line"
      current=$(crane digest "$image") && [[ $current == sha256:* ]] \
        || { echo "$image: couldn't read its digest" >&2; return 1; }
      [[ "$current" != "$pinned" ]] || { echo "$image: already up to date" >&2; return 0; }
      pins_edit --arg n "$what" --arg r "$image@$current" '.images[$n].ref = $r' || return 1
      note "chart image $image: new digest"
      title="$image: new digest"
      body="A chart's own image, \`$image\`: the tag now points to a new build (usually security fixes)."
      ;;
    *) echo "unknown update: $id (see: nix run .#update -- list)" >&2; return 1 ;;
  esac
}

# An update (a unit from list): each of its parts applied. Sets title, body
# and kind as apply_unit does (kind: input, or group), and charts (true when
# a chart's version changed: its images follow). A part that fails is
# skipped, named in the body; the update fails only when nothing else applied.
apply_group() {
  local id=$1 list partId failedParts=() titles=() parts_body=""
  charts=false
  if [[ $id == input:* ]]; then apply_unit "$id"; return; fi
  list=$(parts "$id" | jq -r --arg k "$id" 'select(.key == $k or .id == $k) | .id') || return 1
  while IFS= read -r partId; do
    [[ -n $partId ]] || continue
    title="" body=""
    if ! apply_unit "$partId"; then failedParts+=("$partId"); continue; fi
    [[ $kind == chart || $kind == chart-major ]] && charts=true
    [[ -z $title ]] || { titles+=("$title"); parts_body+="**$title**"$'\n\n'"$body"$'\n\n'; }
  done <<<"$list"
  kind=group title="" body=""
  if ((${#titles[@]} == 0)); then
    ((${#failedParts[@]} == 0)) || { echo "$id: not updated (${failedParts[*]} failed)" >&2; return 1; }
    return 0
  fi
  if [[ $id == update:* || $id == version:* || $id == major:* ]]; then
    title="${id#*:}: $(printf '%s; ' "${titles[@]}")" title=${title%; }
  else
    title=${titles[0]}
  fi
  ((${#title} <= 120)) || title="${title:0:117}..."
  body=$parts_body
  ((${#failedParts[@]} == 0)) || body+="Not updated (they failed, see the run): ${failedParts[*]}"
}

# --- the VM tests an update affects ------------------------------------------

# The VM test groups (pins/lock.json vmTests) whose preloaded images an
# update changed since commit $1: every digest in the lock then or now but
# not both (an image's new digest, its new tag, an image added or gone)
# marks each group that has it, before or after. A bump marks them wherever
# it is: a pin, a chart's image, a test's fixture.
# shellcheck disable=SC2016 # a jq program
image_tests() {
  local base=$1 old
  old=$(git show "$base:$lockFile" 2>/dev/null) || old='{}'
  lock_json | jq -r --argjson o "$old" '
    def pairs: [.vmTests // {} | to_entries[] | .key as $g | .value[] | {g: $g, d: (split("@")[1] // .)}];
    ($o | pairs) as $a | pairs as $b
    | ([$a[].d] | unique) as $da | ([$b[].d] | unique) as $db
    | (($da - $db) + ($db - $da)) as $changed
    | ($a + $b)[] | select(.d as $d | any($changed[]; . == $d)) | .g' | sort -u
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

# Onto the current branch; conflicts in pins/lock.json don't count (it's
# regenerated after landing everything).
cherry_pick() {
  local sha=$1 conflicts
  if ! git cherry-pick --no-commit "$sha" >/dev/null 2>&1; then
    conflicts=$(git diff --name-only --diff-filter=U)
    if [[ -n $conflicts ]] && ! grep -vxE 'pins/lock\.json' <<<"$conflicts" >/dev/null; then
      # shellcheck disable=SC2086 # file names without spaces
      git checkout --ours -- $conflicts && git add $conflicts
    else
      git reset -q --hard HEAD
      return 1
    fi
  fi
  git diff --cached --quiet || git commit -q -C "$sha"
}

# What follows from the pins once they changed: pins/lock.json's hashes, and
# in the nixlab repo the charts' images and the VM tests' images.
regenerate() {
  # A new nixpkgs (input:nixpkgs) moves the images that follow it (one it
  # can't: the checks then say so, catalog-versions).
  follow_versions || echo "warning: the catalog's versions couldn't all follow (above)" >&2
  lock_pins
  if [[ ${1:-} == charts ]]; then chart_images new; fi
  vm_images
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
    regenerate charts
    git add -A
    git diff --cached --quiet || git commit -q -m "chore: the pins' lock, the charts' and the VM tests' images"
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

# renovate.json5's update groups (one update per app, as `list` groups them),
# written between their markers in its packageRules; a config without
# packageRules gets them, one with packageRules but no markers a warning
# (where to put them). No renovate.json5 (the weekly update): nothing.
renovate_groups() {
  [[ -f $renovateConfig ]] || return 0
  local out begin end blockFile next last
  out=$(nix eval --json -f "$pinOwners" --argstr pins "$PWD/$pinsFile" renovate) \
    || { echo "couldn't work out Renovate's update groups" >&2; return 1; }
  begin=$(jq -r .markers.begin <<<"$out") end=$(jq -r .markers.end <<<"$out")
  blockFile=$(mktemp)
  jq -j .block <<<"$out" >"$blockFile"
  next=$(mktemp)
  if grep -qF -- "$begin" "$renovateConfig" && grep -qF -- "$end" "$renovateConfig"; then
    awk -v b="$begin" -v e="$end" -v f="$blockFile" '
      { t = $0; gsub(/^[ \t]+|[ \t]+$/, "", t) }
      t == e { skip = 0 }
      !skip { print }
      t == b { while ((getline l < f) > 0) print l; skip = 1 }' "$renovateConfig" >"$next"
  elif ! grep -qE '^[[:space:]]*"?packageRules"?[[:space:]]*:' "$renovateConfig"; then
    last=$(grep -n '^}' "$renovateConfig" | tail -1 | cut -d: -f1)
    [[ -n $last ]] || { rm -f "$blockFile" "$next"; echo "$renovateConfig: couldn't find its end, so its update groups aren't written" >&2; return 1; }
    { head -n $((last - 1)) "$renovateConfig"
      echo "  packageRules: ["
      echo "    $begin"
      cat "$blockFile"
      echo "    $end"
      echo "  ],"
      tail -n +"$last" "$renovateConfig"; } >"$next"
  else
    rm -f "$blockFile" "$next"
    echo "warning: $renovateConfig has packageRules of its own: put these two lines in it (first in its list), and run this again, for one update per app:"$'\n'"    $begin"$'\n'"    $end" >&2
    return 0
  fi
  rm -f "$blockFile"
  if ! cmp -s "$next" "$renovateConfig"; then cat "$next" >"$renovateConfig"; note "$renovateConfig: its update groups"; fi
  rm -f "$next"
}

# The nixlab repo only: docs/SUMMARY.md's own list of catalog apps (one
# line each, "./apps/<name>.md", its own guide nested under it when it has
# one: meta.guide), from packages.catalog-site.entries (lib/build/
# catalog-site.nix, the website's Apps page reads the same data): written
# between its markers, the same way renovate.json5's groups are
# (renovate_groups, above), so a new entry needs no edit there. Catalog
# apps only (kind = "app"): a core entry (kind = "core", a provider of a
# core service or a fixed platform service) has no docs/apps/<name>.md
# page or SUMMARY.md nav entry of its own - its "Built in" card links
# straight to choices.md or platform-services.md.
summaryFile=docs/SUMMARY.md
summaryBegin="<!-- BEGIN nixlab apps: written by \`nix run .#fix\` (one line per catalog entry, its meta.guide nested under it); don't edit -->"
summaryEnd="<!-- END nixlab apps -->"
summary_apps() {
  [[ $library == true && -f $summaryFile ]] || return 0
  local entries blockFile next
  entries=$(nix eval --json .#packages.x86_64-linux.catalog-site.entries) \
    || { echo "couldn't read the catalog's entries" >&2; return 1; }
  blockFile=$(mktemp)
  jq -r '
    map(select(.kind == "app")) | sort_by(.name)[] | (.title // .name) as $t
    | "    - [\($t)](./apps/\(.name).md)"
      + (if .guide then "\n      - [\($t) Guide](./" + (.guide | rtrimstr(".html")) + ".md)" else "" end)
  ' <<<"$entries" >"$blockFile"
  if ! grep -qF -- "$summaryBegin" "$summaryFile" || ! grep -qF -- "$summaryEnd" "$summaryFile"; then
    rm -f "$blockFile"
    echo "$summaryFile has no markers for its apps ($summaryBegin / $summaryEnd): can't write them" >&2
    return 1
  fi
  next=$(mktemp)
  awk -v b="$summaryBegin" -v e="$summaryEnd" -v f="$blockFile" '
    { t = $0; gsub(/^[ \t]+|[ \t]+$/, "", t) }
    t == e { skip = 0 }
    !skip { print }
    t == b { while ((getline l < f) > 0) print l; skip = 1 }' "$summaryFile" >"$next"
  rm -f "$blockFile"
  if ! cmp -s "$next" "$summaryFile"; then cat "$next" >"$summaryFile"; note "$summaryFile: its apps"; fi
  rm -f "$next"
}

# nix run .#fix: everything that follows from what's written by hand (or by
# Renovate), written again. Charts moved from charts/ into pins/ (before
# pins/), pins/default.nix in its layout, pins/lock.json's hashes, Renovate's
# update groups (renovate.json5, from who owns which pin); flake.lock
# following the nixlab release in flake.nix; in the nixlab repo, the charts'
# images, the catalog's used icons, the VM tests' images, the generated docs
# and docs/SUMMARY.md's own list of apps; then nixfmt over every Nix file.
# Running it twice changes nothing the second time.
fix() {
  local failed=0
  migrate || failed=1
  if [[ -f $pinsFile ]]; then
    echo "==> $pinsFile in its layout, $lockFile" >&2
    pins_json | write_pins || failed=1
    # Before the lock: an image's tag may move with nixpkgs.
    follow_versions || failed=1
    lock_pins || failed=1
  fi
  # A new nixlab release in flake.nix (Renovate changes the tag): its entry
  # in flake.lock follows.
  if [[ -f flake.nix && -f flake.lock ]] && grep -qE 'nixlab\.url[[:space:]]*=[[:space:]]*"github:nixlab-sh/nixlab/v' flake.nix; then
    local want locked
    want=$(grep -oE 'github:nixlab-sh/nixlab/v[0-9.]+' flake.nix | head -1); want=${want##*/}
    locked=$(jq -r '.nodes.nixlab.original.ref // ""' flake.lock)
    if [[ -n $want && $want != "$locked" ]]; then
      nix flake update nixlab >&2 || failed=1
      note "nixlab: flake.lock follows the release in flake.nix ($want)"
    fi
  fi
  if [[ $library == true ]]; then
    chart_images new || failed=1
    icon_pins || failed=1
    vm_images || failed=1
    regenerate_docs || failed=1
    summary_apps || failed=1
  fi
  # After the charts' images: they're in their chart's group.
  renovate_groups || failed=1
  echo "==> nixfmt" >&2
  find . -name '*.nix' -not -path './.git/*' -not -path './result*' -print0 | xargs -0 -r nixfmt || failed=1
  if ((failed)); then echo "fix: some of it failed (above)" >&2; return 1; fi
  if [[ -s $summary ]]; then echo; echo "Changed:"; sed 's/^/  /' "$summary"; fi
}

main() {
  case "${1:-all}" in
    list)
      load_owners || exit 1
      list_units
      ;;
    apply)
      [[ -n "${2:-}" ]] || { echo "usage: update apply <unit id>  (update:<kind>/<app>, version:<kind>/<app>, major:<kind>/<app>, or one pin no app owns, e.g. input:nixpkgs; see: update list)" >&2; exit 2; }
      local kind="" title="" body="" charts=false r path tests
      load_owners || exit 1
      declare -gA before=() after=()
      # shellcheck disable=SC2034 # read by affected_tests (in the nixlab repo)
      while read -r r path; do before[$r]=$path; done < <(snapshot)
      apply_group "$2" || exit 1
      git add -A
      if git diff --cached --quiet; then
        echo "Nothing to update for $2." >&2
        output changed false
        exit 0
      fi
      # A chart's new version: its images, by digest.
      regenerate "$([[ $charts == true ]] && echo charts)"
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
      local id kind title body before_pins
      load_owners || exit 1
      before_pins=$(pins_json | jq -c .charts)
      while IFS= read -r id; do
        apply_unit "$id" || echo "warning: $id failed, skipped" >&2
      done < <(parts | jq -r 'select(.automerge) | .id')
      git add -A
      if git diff --cached --quiet; then echo "Everything is up to date." >&2; exit 0; fi
      regenerate "$([[ "$(pins_json | jq -c .charts)" != "$before_pins" ]] && echo charts)"
      git add -A
      echo; echo "Changed:"; sed 's/^/  /' "$summary"
      echo; echo "Not applied (your decision; see: update list):"
      list_units | jq -r '.[] | select(.automerge | not) | "  " + .title'
      ;;
    vm-images)
      vm_images
      ;;
    chart-images)
      [[ $library == true ]] || { echo "chart-images: only in nixlab's repository (its charts' images)" >&2; exit 2; }
      chart_images all
      ;;
    # fixup: the old name (Renovate's post-upgrade task in homelab repos).
    fix | fixup) fix ;;
    test) run_tests "${2:-}" ;;
    land) land "${2:?usage: update land <results dir>}" ;;
    # For the tests (tests/unit/tools.nix, tools-sandbox.nix).
    _pick-version) pick_version "$2" "$3" ;;
    _newer-tag) newer_tag "$2" "${3:-any}" ;;
    # Parts as "kind<TAB>section<TAB>pin name<TAB>part id<TAB>title" lines on
    # stdin (automerge as list has it): the updates they make.
    _group)
      load_owners || exit 1
      local k s n i t
      while IFS=$'\t' read -r k s n i t; do
        part "$i" "$(unit_key "$k" "$s" "$n" "$i")" "$t" "$([[ $k == chart || $k == image || $k == chart-image || $k == input ]] && echo true || echo false)"
      done | group_units
      ;;
    _renovate-groups) renovate_groups ;;
    _cherry-pick) cherry_pick "$2" ;;
    _release-hash) release_hash "$2" ;;
    _write-pins) write_pins ;;
    _pins-json) pins_json ;;
    _image-name) image_name "$2" ;;
    _lock) lock_pins ;;
    _chart-images-new) chart_images new ;;
    _migrate) migrate ;;
    _image-tests) image_tests "${2:-HEAD}" ;;
    _follow-versions) follow_versions ;;
    *) echo "usage: update [list | apply <unit id> | test <checks> | land <results dir> | vm-images | chart-images | fix]"$'\n'"  unit ids: update:<kind>/<app> (its chart in the same major, digests), version:<kind>/<app> (newer tags), major:<kind>/<app> (new majors), or a pin no app owns on its own (input:<name>, chart:<name>, image:<ref>, ...)" >&2; exit 2 ;;
  esac
}
