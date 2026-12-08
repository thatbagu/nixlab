# nix run .#update: keeps everything that's pinned up to date, one update at
# a time. The weekly CI job (.github/workflows/update.yml) tests each one on
# its own, merges the ones that pass and opens a pull request for the rest.
#
# What's pinned: flake.lock (the flake inputs), pins/default.nix (images,
# Helm charts, releases: the decisions) and pins/lock.json (what follows from
# them: hashes, the VM tests' images). The same in nixlab and in a homelab
# repo, whose pins lay over nixlab's (lib/pins.nix).
#
# What gets updated, each its own unit:
#   input:<name>        a flake input (nixpkgs: NixOS, k3s, kernel; nixlab in
#                       your homelab repo; ...)
#   chart:<repo>/<c>    a Helm chart, to its newest release in the same major
#                       version
#   chart-major:...     a Helm chart's new major version (never merged by
#                       itself: read its release notes)
#   image:<ref>         a pinned image's digest at its current tag (security
#                       fixes within a version)
#   image-tag:<ref>     a pinned image's newer tag (never merged by itself)
#   release:<name>      a release's newer version in the same major (the
#                       Gateway API's CRDs; never merged by itself)
#   chart-images        the charts' own images: a tag that points to a new
#                       build (nixlab repo only)
#
#   nix run .#update              everything but the majors and new tags
#   nix run .#update -- list      the units with an update (JSON)
#   nix run .#update -- apply ID  one unit; in CI it also says which tests
#                                 to run for it
#   nix run .#update -- fix       nix run .#fix: everything that follows
#                                 from the pins, written again (fixup: the
#                                 same, its old name)
#   nix run .#update -- chart-images  every chart image's digest again
#
# Renovate (renovate/default.json5) is the default way updates arrive; this
# tool is for updating by hand, or instead of Renovate (the weekly workflow).
{
  pkgs,
  lib,
  vars,
  mkTool,
  library,
  ...
}:

let
  # The VM tests' own images (not part of a render): pins/default.nix's
  # images with from = "test".
  inherit (import ../lib/images.nix { inherit lib; }) testImages;
  # pins/default.nix's layout (lib/pins.nix format), for JSON pins.
  pinsFormat = pkgs.writeText "pins-format.nix" ''
    { json }:
    (import ${../lib/pins.nix} { lib = import ${pkgs.path}/lib; }).format (builtins.fromJSON json)
  '';
  # Longhorn names most of its images in environment variables and arguments
  # (it starts those components itself): also = what else to look for.
  longhornImages = "(docker\\.io/)?longhornio/(longhorn-(manager|engine|instance-manager)|csi-[a-z-]+|livenessprobe):[A-Za-z0-9._-]+";
  # Each VM test's preloaded images: those of its rendered apps (apps; left
  # out: every app in its render), plus the test's own fixtures (not part of
  # the render). A chart or image update runs the VM tests whose apps it
  # changes.
  vmTests = {
    vm-cluster = {
      render = "render-default";
      apps = [
        "argocd"
        "nixlab-secrets"
      ];
      extra = [ testImages.whoami ];
    };
    vm-monitoring = {
      render = "render-monitoring";
      apps = [
        "monitoring"
        "nixlab-secrets"
      ];
      extra = [ testImages.http-https-echo ];
    };
    vm-monitoring-full = {
      render = "render-monitoring-full";
      apps = [
        "monitoring"
        "nixlab-secrets"
      ];
      extra = [ testImages.http-https-echo ];
    };
    vm-minimal = {
      render = "render-minimal";
      apps = [ ];
      extra = [ testImages.whoami ];
    };
    vm-sso = {
      render = "render-sso-vm";
      apps = [
        "wireguard"
        "cert-manager"
        "cert-manager-issuers"
        "nixlab-secrets"
      ];
      extra = [ ];
    };
    vm-ha = {
      render = "render-ha";
      apps = [ ];
      extra = [ testImages.whoami ];
    };
    vm-multinode = {
      render = "render-multinode-vm";
      apps = [ ];
      extra = [
        testImages.whoami
        testImages.alpine
      ];
    };
    vm-longhorn = {
      render = "render-longhorn-vm";
      apps = [ "longhorn" ];
      extra = [ testImages.alpine ];
      also = longhornImages;
    };
    vm-app-backups = {
      render = "render-app-backups-vm";
      apps = [
        "snapshot-controller"
        "volsync"
        "nixlab-secrets"
        "notes"
      ];
      extra = [ ];
    };
    vm-single = {
      render = "render-single-vm";
      apps = [
        "traefik"
        "cert-manager"
        "cert-manager-issuers"
        "pihole"
        "externaldns-pihole"
        "wireguard"
        "nixlab-secrets"
        "whoami"
      ];
      extra = [ ];
    };
    vm-gateway = {
      render = "render-gateway-vm";
      apps = [
        "metallb"
        "metallb-config"
        "traefik"
        "cert-manager"
        "cert-manager-issuers"
        "haproxy"
        "whoami"
      ];
      extra = [ ];
    };
    vm-bootstrap = {
      render = "render-bootstrap-vm";
      extra = [ ];
      also = longhornImages;
    };
    vm-cilium-bootstrap = {
      render = "render-cilium-bootstrap-vm";
      extra = [ ];
      also = longhornImages;
    };
    vm-status-page = {
      render = "render-status-page-vm";
      apps = [
        "metallb"
        "metallb-config"
        "traefik"
        "status"
      ];
      extra = [ testImages.whoami ];
    };
    vm-auth = {
      render = "render-auth-vm";
      apps = [
        "metallb"
        "metallb-config"
        "traefik"
        "cert-manager"
        "cert-manager-issuers"
        "oauth2-proxy"
      ];
      extra = [ testImages.whoami ];
    };
    vm-native-app = {
      render = "render-native-app-vm";
      apps = [
        "metallb"
        "metallb-config"
        "traefik"
        "cert-manager"
        "cert-manager-issuers"
      ];
      extra = [ testImages.whoami ];
    };
    vm-flux-bootstrap = {
      render = "render-flux-bootstrap-vm";
      extra = [ ];
      also = longhornImages;
    };
    # The runtime switch's restic (VolSync's image), and Vaultwarden's
    # image (pinned in pins/default.nix: its render isn't a test lab's).
    vm-catalog-vaultwarden = {
      render = "render-app-backups-vm";
      apps = [
        "snapshot-controller"
        "volsync"
      ];
      extra = [
        (import ../lib/images.nix { inherit lib; }).images.vaultwarden
        testImages.alpine
      ];
    };
    # The same for Uptime Kuma's image.
    vm-catalog-uptime-kuma = {
      render = "render-app-backups-vm";
      apps = [
        "snapshot-controller"
        "volsync"
      ];
      extra = [
        (import ../lib/images.nix { inherit lib; }).images.uptime-kuma
        testImages.alpine
      ];
    };
  };
  build = check: "nix build --no-link --print-out-paths .#checks.x86_64-linux.${check}";
  renders = lib.unique (map (t: t.render) (lib.attrValues vmTests));
  # The nixlab repo only: the VM tests' preloaded images, regenerated into
  # pins/lock.json (vmTests.<test>.<name>: "name:tag@sha256:...", and each
  # digest's hash in images). An image already there keeps its hash; a new
  # one is fetched once for it.
  vmImages = ''
    echo "==> Updating the VM tests' images" >&2
    # What's there: "name tag digest hash" lines.
    known=$(lock_json | jq -r '.images as $h | [.vmTests // {} | .[][]] | unique[]
      | capture("^(?<n>.+):(?<t>[^:/@]+)@(?<d>sha256:[0-9a-f]{64})$")
      | select($h[.d].hash) | [.n, .t, .d, $h[.d].hash] | @tsv')
    tests='{}' hashes='{}'
    ${lib.concatStrings (
      lib.mapAttrsToList (test: t: ''
        env=$(${build t.render})
        ${
          if t ? apps then
            "vm_apps=(${lib.escapeShellArgs t.apps})"
          else
            ''vm_apps=(); for d in "$env"/*/; do d=''${d%/}; d=''${d##*/}; [[ $d == apps ]] || vm_apps+=("$d"); done''
        }
        wanted=$( {
          for vm_app in "''${vm_apps[@]}"; do
            # Charts' own test pods (helm test) never run in the VM tests.
            # Images without a registry (pihole/pihole:...) are Docker Hub's.
            # (An app may have no images, e.g. nixlab-secrets: not an error.)
            { grep -RhoE --exclude='Pod-*-test*.yaml' '(image: |prometheus-config-reloader=)"?[a-z0-9][a-z0-9./_-]*(:[A-Za-z0-9._-]+)?(@sha256:[0-9a-f]{64})?' "$env/$vm_app" || true; } \
              | sed -E 's/^(image: |prometheus-config-reloader=)"?//' \
              | sed -E '/^[^/]+\.[a-z]+\//! s|^|docker.io/|; s|^docker\.io/([^/]+)(:[^/]*)?$|docker.io/library/\1\2|'
            # (No match in most apps: not an error.)
            ${lib.optionalString (t ? also)
              ''{ grep -RhoE ${lib.escapeShellArg t.also} "$env/$vm_app" || true; } | sed -E 's|^longhornio/|docker.io/longhornio/|' ''
            }
          done
          ${lib.optionalString (t.extra != [ ]) "printf '%s\\n' ${lib.escapeShellArgs t.extra}"}
        } | sort -u)
        for ref in $wanted; do
          # name[:tag][@sha256:...]; digest-only images get the tag "latest"
          # (the VM tests strip digests: preloaded images match by tag).
          base=''${ref%@*} digest=""
          [[ "$ref" == *@sha256:* ]] && digest=''${ref#*@}
          if [[ "''${base##*/}" == *:* ]]; then name=''${base%:*} tag=''${base##*:}; else name=$base tag=latest; fi
          key=''${name##*/}
          kept=$(awk -F'\t' -v n="$name" -v t="$tag" -v d="$digest" '$1 == n && $2 == t && (d == "" || $3 == d) { print $3 "\t" $4; exit }' <<<"$known")
          if [[ -z "$kept" ]]; then
            if [[ -n "$digest" ]]; then by=(--image-digest "$digest" --final-image-tag "$tag"); else by=(--image-tag "$tag"); fi
            kept=$(nix-prefetch-docker --image-name "$name" "''${by[@]}" --os linux --arch amd64 --json --quiet \
              | jq -r '[.imageDigest, (.hash // .sha256)] | @tsv')
            [[ $kept == sha256:*$'\t'sha256-* ]] || { echo "couldn't fetch the VM test image $name:$tag" >&2; return 1; }
            known+=$'\n'"$name"$'\t'"$tag"$'\t'"$kept"
            note "VM test image $name:$tag"
          fi
          IFS=$'\t' read -r digest hash <<<"$kept"
          tests=$(jq -c --arg g ${test} --arg k "$key" --arg r "$name:$tag@$digest" '.[$g][$k] = $r' <<<"$tests")
          hashes=$(jq -c --arg d "$digest" --arg h "$hash" --arg i "$name:$tag" '.[$d] = { hash: $h, image: $i }' <<<"$hashes")
        done
      '') vmTests
    )}
    lock_edit --argjson t "$tests" --argjson h "$hashes" '.vmTests = $t | .images = $h'
  '';
  # The nixlab repo only: the generated docs (docs/cli.md, docs/catalog.md,
  # docs/options/) and the derived values' snapshot, each from the check
  # that compares it.
  regenerateDocs = ''
    echo "==> Regenerating the docs and the derived values' snapshot" >&2
    local out
    out=$(${build "cli-reference"}) && cp "$out" docs/cli.md && chmod u+w docs/cli.md || return 1
    out=$(${build "catalog-reference"}) && cp "$out" docs/catalog.md && chmod u+w docs/catalog.md || return 1
    out=$(nix build --no-link --print-out-paths .#options-doc) || return 1
    rm -rf docs/options && cp -r "$out" docs/options && chmod -R u+w docs/options
    out=$(${build "derived-snapshot.generated"}) || return 1
    rm -rf tests/snapshots/derived && cp -r "$out" tests/snapshots/derived && chmod -R u+w tests/snapshots/derived
  '';
in
mkTool {
  name = "update";
  runtimeInputs = with pkgs; [
    nix
    git
    gh
    crane
    jq
    yq-go
    curl
    kubernetes-helm
    gnugrep
    gnused
    gawk
    coreutils
    findutils
    nix-prefetch-docker
    nixfmt
  ];
  text =
    builtins.readFile ./build-retry.sh
    +
      builtins.replaceStrings
        [ "@library@" "@pinsFormat@" "@chartImagesCheck@" ]
        [ (lib.boolToString library) "${pinsFormat}" "chart-images" ]
        (builtins.readFile ./update.sh)
    + ''

      # shellcheck disable=SC2016 # jq programs (lock_edit)
      vm_images() {
        ${if library then vmImages else ":"}
      }
      regenerate_docs() {
        ${if library then regenerateDocs else ":"}
      }
      # Checks to run for a unit: all of them for a flake input; for a chart or
      # image, the quick ones plus the VM tests whose apps changed.
      affected_tests() {
        local kind=$1
        ${
          if library then
            ''
              local all
              all=$(nix eval --json .#checks.x86_64-linux --apply builtins.attrNames | jq -r '.[]') || return 1
              if [[ "$kind" == input ]]; then echo "$all"; return; fi
              grep -vxE 'host-.*|vm-.*' <<<"$all"
              ${lib.concatStrings (
                lib.mapAttrsToList (test: t: ''
                  if ${
                    if !(t ? apps) then
                      ''! diff -rq "''${before[${t.render}]}" "''${after[${t.render}]}" >/dev/null 2>&1''
                    else if t.apps == [ ] then
                      "false"
                    else
                      lib.concatMapStringsSep " || " (
                        app:
                        ''! diff -rq "''${before[${t.render}]}/${app}" "''${after[${t.render}]}/${app}" >/dev/null 2>&1''
                      ) t.apps
                  }; then echo ${test}; fi
                '') vmTests
              )}
              # vm-cluster checks the whole default render against the API server.
              if ! diff -rq "''${before[render-default]}" "''${after[render-default]}" >/dev/null 2>&1; then echo vm-cluster; fi
            ''
          else
            ''
              # A homelab repo: its checks (the render, every node evaluates), and
              # every node built.
              nix eval --json .#checks.x86_64-linux --apply builtins.attrNames | jq -r '.[]' || return 1
              nix eval --json .#nixosConfigurations --apply builtins.attrNames | jq -r '.[] | "node:" + .' || return 1
            ''
        }
      }
      # The renders' store paths: "<render> <path>" lines.
      snapshot() {
        ${
          if library then
            ''
              local r
              for r in ${lib.concatStringsSep " " renders}; do echo "$r $(${build "$r"})"; done
            ''
          else
            ":"
        }
      }

      main "$@"
    '';
}
