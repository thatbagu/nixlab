# Every pin lives in pins/: no image reference or digest anywhere else in
# what nixlab runs (modules/, lib/, catalog/, tools/). Comments may show
# examples. And what's generated in pins/ matches its pin:
# gateway-api-crds.yaml is exactly the CRDs of the Gateway API release
# gateway-api.nix names (`nix run .#update` writes both). Checked when built,
# so rendering never downloads it (no import-from-derivation).
{ pkgs }:

let
  gatewayApi = import ../../pins/gateway-api.nix;
  gatewayInstall = pkgs.fetchurl {
    url = "https://github.com/kubernetes-sigs/gateway-api/releases/download/v${gatewayApi.version}/standard-install.yaml";
    inherit (gatewayApi) hash;
  };
in
{
  pins = pkgs.runCommand "pins" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
    found=$(cd ${../..} && grep -rnE '@sha256:[0-9a-f]{64}|"[a-z0-9.-]+\.[a-z]+/[a-z0-9._/-]+:[A-Za-z0-9._-]+' \
      modules lib catalog tools --include='*.nix' --include='*.sh' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
    if [ -n "$found" ]; then
      echo "Pins belong in pins/ (images: pins/images.nix, read as nixlab.images.<name>):"
      echo "$found"
      exit 1
    fi

    crds=${../../pins/gateway-api-crds.yaml}
    # Every CRD is of the pinned release (the version alone can change
    # without the hash, and a download already in the store is reused).
    others=$(yq '.metadata.annotations["gateway.networking.k8s.io/bundle-version"]' "$crds" \
      | grep -vxF -- v${gatewayApi.version} | grep -vxF -- --- || true)
    if [ -n "$others" ] || ! grep -q '^kind: CustomResourceDefinition$' "$crds"; then
      echo "pins/gateway-api-crds.yaml isn't the Gateway API ${gatewayApi.version}'s CRDs (pins/gateway-api.nix): nix run .#update -- fixup regenerates it"
      exit 1
    fi
    yq 'select(.kind == "CustomResourceDefinition")' ${gatewayInstall} > expected.yaml
    if ! cmp -s expected.yaml "$crds"; then
      echo "pins/gateway-api-crds.yaml differs from the Gateway API ${gatewayApi.version}'s CRDs (pins/gateway-api.nix): nix run .#update -- fixup regenerates it"
      diff expected.yaml "$crds" | head -20
      exit 1
    fi
    touch $out
  '';
}
