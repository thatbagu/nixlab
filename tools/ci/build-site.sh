# Builds the website into <outdir>: the landing pages (docs/site/) at its
# root and the docs (mdBook) under docs/, plus llms.txt, llms-full.txt and a
# clean .md copy of every docs page (tools/ci/llms-txt.py). Used by
# .github/workflows/docs.yml, which deploys it, and by ci.yml's lint job,
# which checks its links and anchors.
#
#   tools/ci/build-site.sh <outdir> <version> [main-checkout]
#
# <version> (a release tag, e.g. v0.37.0) replaces @VERSION@ in the pages.
# [main-checkout] (default: this checkout itself): a checkout of main,
# for the About page's "last commit" fact, below - docs.yml builds from a
# release tag checked out next to main, not main itself.
# The docs used to be at the site's root: every docs page also gets a small
# page at its old address that sends you on to docs/ (anchor included), so
# old links keep working.
set -eu

out=${1:?usage: tools/ci/build-site.sh <outdir> <version> [main-checkout]}
version=${2:?usage: tools/ci/build-site.sh <outdir> <version> [main-checkout]}
mainCheckout=${3:-.}
mkdir -p "$out"
out=$(cd "$out" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
# build_retry, shared with the weekly update tool and ci.yml's checks job:
# the catalog's icons (below) are a fixed-output fetch from a third-party
# CDN, which 503s now and then.
# shellcheck source=../ops/build-retry.sh disable=SC1091 # not run with -x
. "$here/../ops/build-retry.sh"

# mdbook-mermaid install writes mermaid.js and its init, which draws in the
# book's theme. mdBook 0.5+ lists each page's sections in the sidebar as
# folding entries (with fold.enable in book.toml).
nix shell --inputs-from . nixpkgs#mdbook-mermaid -c mdbook-mermaid install docs >/dev/null
nix shell --inputs-from . nixpkgs#mdbook nixpkgs#mdbook-mermaid -c mdbook build docs -d "$out/docs"

# book.toml's src = "." makes mdBook copy every non-Markdown file under
# docs/ into the output too, landing pages included: drop that duplicate,
# the real copy (from wherever this checkout has them) goes to the root
# below.
rm -rf "$out/docs/site"

# llms.txt (https://llmstxt.org) + llms-full.txt, from docs/SUMMARY.md
# (tools/ci/llms-txt.py: no hand-kept list of pages), and every docs page as
# its own clean markdown next to its built HTML, so llms.txt's links (and an
# agent reading one directly) land on markdown, not HTML.
python3 "$here/llms-txt.py" docs "$out" https://nixlab.sh
( cd docs && find . -name '*.md' -print0 ) | while IFS= read -r -d '' f; do
  mkdir -p "$out/docs/$(dirname "$f")"
  cp "docs/$f" "$out/docs/$f"
done

# Releases from before the website have no site/ at all: the docs alone,
# with the root sending you to them. The landing pages moved from site/ to
# docs/site/; an older release's checkout still has them at the old site/.
if [ -d docs/site ]; then
  cp -r docs/site/. "$out/"
elif [ -d site ]; then
  cp -r site/. "$out/"
else
  printf '<!doctype html><meta http-equiv="refresh" content="0; url=docs/">\n' > "$out/index.html"
fi
find "$out" -name '*.html' -exec sed -i "s|@VERSION@|$version|g" {} +

# The Apps page, from the catalog: the flake's catalog-site output (its
# entries as JSON, their icons) and tools/ci/apps-page.py. A release from
# before it has no such output: the page then sends you to the docs' catalog.
# build_retry (above): fetching every icon is this build's only network
# access, retried on a server error (the icon CDN's own 503s, lib/pins.nix's
# mirrors and curl retries aside).
if [ -f "$out/apps.html" ]; then
  if [ "$(nix eval --json .#packages.x86_64-linux --apply 'p: p ? catalog-site')" = true ]; then
    catalog=$(build_retry .#packages.x86_64-linux.catalog-site)
    python3 "$here/apps-page.py" "$catalog/catalog.json" > "$out/apps.part"
    sed -i -e "/<!-- apps -->/{r $out/apps.part" -e 'd}' "$out/apps.html"
    rm "$out/apps.part"
    mkdir -p "$out/apps"
    [ ! -d "$catalog/icons" ] || cp -r "$catalog/icons" "$out/apps/"
    chmod -R u+w "$out/apps"
  else
    printf '<!doctype html><meta http-equiv="refresh" content="0; url=docs/catalog.html">\n' > "$out/apps.html"
  fi
fi

# The About page's roadmap, from docs/roadmap.md (tools/ci/roadmap-section.py).
# Without one (an older release), the section is left out.
if [ -f "$out/about.html" ]; then
  if [ -f docs/roadmap.md ]; then
    python3 "$here/roadmap-section.py" docs/roadmap.md > "$out/roadmap.part"
    sed -i -e "/<!-- roadmap -->/{r $out/roadmap.part" -e 'd}' "$out/about.html"
    rm "$out/roadmap.part"
  else
    sed -i '/<!-- roadmap:start/,/<!-- roadmap:end -->/d' "$out/about.html"
  fi

  # The About page's scale facts: computed from git (and so from whatever
  # history this checkout has - a shallow one, as ci.yml's lint job builds
  # with, falls back to "some", never a hand-kept number). @VERSION@ (the
  # latest release) is already substituted above.
  releaseDate=$(git log -1 --format=%ad --date=short 2>/dev/null) || releaseDate="some time"
  lastCommitDate=$(git -C "$mainCheckout" log -1 --format=%ad --date=short 2>/dev/null) || lastCommitDate="some time"
  releasesCount=$(git tag -l 'v*' 2>/dev/null | wc -l | tr -d ' ') || releasesCount="some"
  [ "$releasesCount" != 0 ] || releasesCount="some"
  contributorsCount=$(git shortlog -sne HEAD 2>/dev/null | wc -l | tr -d ' ') || contributorsCount="some"
  [ "$contributorsCount" != 0 ] || contributorsCount="some"
  sed -i \
    -e "s|@RELEASE_DATE@|$releaseDate|g" \
    -e "s|@LAST_COMMIT_DATE@|$lastCommitDate|g" \
    -e "s|@RELEASES_COUNT@|$releasesCount|g" \
    -e "s|@CONTRIBUTORS_COUNT@|$contributorsCount|g" \
    "$out/about.html"
fi

# The old addresses: one page per docs page, where nothing else is.
(
  cd "$out/docs"
  find . -name '*.html' | while read -r page; do
    page=${page#./}
    # Not over a landing page, and not the docs' 404 page (GitHub Pages
    # would show it for every missing address, its links broken).
    [ -e "$out/$page" ] || [ "$page" = 404.html ] && continue
    dir=$(dirname "$page")
    mkdir -p "$out/$dir"
    # From the old page's folder back up to the root, then into docs/.
    up=
    [ "$dir" = . ] || up=$(printf '%s' "$dir" | sed -E 's#[^/]+#..#g')/
    to="${up}docs/$page"
    printf '<!doctype html><meta charset="utf-8"><title>Moved</title>\n<link rel="canonical" href="%s">\n<meta http-equiv="refresh" content="0; url=%s">\n<script>location.replace("%s" + location.hash)</script>\n<p>The docs moved: <a href="%s">%s</a>.</p>\n' \
      "$to" "$to" "$to" "$to" "$to" > "$out/$page"
  done
)
