# build_retry <nix build arguments>: nix build, retried (three attempts in
# all) only when a download failed with a server error: Helm chart
# repositories, GitHub's release downloads, image registries and the icon
# CDN (homarr-labs/dashboard-icons, a fetchurl of its own: lib/pins.nix)
# time out now and then; a fetchurl that exhausts every mirror prints
# "cannot download <name> from any mirror". What downloaded stays in the
# store, and a real failure fails on the first attempt. The results' store
# paths go to stdout, the build's log to stderr.
# Shared by nix run .#update -- test (update.nix puts it in front of
# update.sh), tools/ci/build-site.sh (the catalog's icons) and nixlab's CI
# (.github/workflows/ci.yml sources it for the checks job).
build_retry() {
  local log status attempt
  log=$(mktemp)
  for attempt in 1 2 3; do
    set +e
    nix build --no-link --print-out-paths --print-build-logs --keep-going "$@" 2> >(tee "$log" >&2)
    status=$?
    # Until the log is complete ($! is the tee, where bash sets it for a
    # process substitution).
    if [[ -n "${!-}" ]]; then wait "$!" 2>/dev/null || true; fi
    set -e
    [[ $status == 0 ]] && return 0
    grep -qE 'failed to fetch https://[^ ]+ : 5[0-9][0-9]|HTTP error 5[0-9][0-9]|docker-image-[^ ]*> FATA|cannot download [^ ]+ from any mirror' "$log" || return "$status"
    echo "::warning::A download failed with a server error; retrying (attempt $attempt of 3)" >&2
    sleep 30
  done
  return 1
}
