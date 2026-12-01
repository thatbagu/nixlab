# Every pin lives in pins/: no image reference or digest anywhere else in
# what nixlab runs (modules/, lib/, catalog/, tools/). Comments may show
# examples.
{ pkgs }:

{
  pins = pkgs.runCommand "pins" { } ''
    found=$(cd ${../..} && grep -rnE '@sha256:[0-9a-f]{64}|"[a-z0-9.-]+\.[a-z]+/[a-z0-9._/-]+:[A-Za-z0-9._-]+' \
      modules lib catalog tools --include='*.nix' --include='*.sh' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
    if [ -n "$found" ]; then
      echo "Pins belong in pins/ (images: pins/images.nix, read as nixlab.images.<name>):"
      echo "$found"
      exit 1
    fi
    touch $out
  '';
}
