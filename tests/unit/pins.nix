# Every pin lives in pins/: no image reference or digest anywhere else in
# what nixlab runs (modules/, lib/, catalog/, tools/). Comments may show
# examples. And what's generated in pins/ matches its pin:
# gateway-api-crds.yaml is exactly the CRDs of the Gateway API release
# gateway-api.nix names (`nix run .#update` writes both). Checked when built,
# so rendering never downloads it (no import-from-derivation). And every
# image the charts render runs by digest, from chart-images.nix.
{
  pkgs,
  lib,
  labs,
  chartImagesOf,
}:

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

  # Every image the platform's charts render runs by digest: each one is in
  # pins/chart-images.nix, which the renders pin (pin-chart-images in
  # modules/k8s/nixidy.nix). These labs have every chart in pins/charts/
  # between them (the update tool reads all the VM tests' renders), and are
  # only evaluated.
  chart-images =
    let
      checked = [
        "monitoring-full" # Argo CD, cert-manager, ExternalDNS, Longhorn, MetalLB, kube-prometheus-stack, Pi-hole, Traefik
        "monitoring" # the light flavor's Prometheus chart
        "app-backups-vm" # VolSync, the snapshot controller
        "flux-bootstrap-vm" # Flux
        "cilium-bootstrap-vm" # Cilium
      ];
      inherit (import ../../lib/images.nix { inherit lib; }) objectImages;
      unpinned =
        name:
        let
          lab = labs.${name};
          rendered = lib.concatMap (lib.concatMap objectImages) (
            lib.attrValues lab.nixidyEnv.config.build._transformedObjects
          );
        in
        map (i: "  ${i} (${name})") (
          lib.intersectLists (chartImagesOf lab) (lib.filter (i: !lib.hasInfix "@sha256:" i) rendered)
        );
      missing = lib.unique (lib.concatMap unpinned checked);
    in
    pkgs.runCommand "chart-images" { } (
      if missing == [ ] then
        "touch $out"
      else
        ''
          cat <<'EOF'
          These charts' images render without a digest (pins/chart-images.nix doesn't have them):
          ${lib.concatStringsSep "\n" missing}
          Pin them: nix run .#update -- chart-images
          EOF
          exit 1
        ''
    );
}
