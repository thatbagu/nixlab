# nix run .#update: keeps everything that's pinned up to date, one update at
# a time. The weekly CI job (.github/workflows/update.yml) tests each one on
# its own, merges the ones that pass and opens a pull request for the rest.
#
# What's pinned: flake.lock (the flake inputs), pins/default.nix (images,
# Helm charts, releases: the decisions) and pins/lock.json (what follows from
# them: hashes, the VM tests' images). The same in nixlab and in a homelab
# repo, whose pins lay over nixlab's (lib/pins.nix).
#
# What gets updated: one update per app. Everything a definition (a catalog
# app, a platform service: lib/pin-owners.nix) pins is updated together,
# <definition> being <kind>/<app> (catalog/jellyfin, platform/traefik):
#   update:<definition>   its chart to the newest release in the same major
#                         version, with the chart's own images, and its
#                         images' new digests (security fixes within a
#                         version)
#   version:<definition>  its images' newer tags in the same major version,
#                         its releases' newer versions (never merged by
#                         itself)
#   major:<definition>    its chart's and images' new major versions (never
#                         merged by itself: read their release notes)
# and what no definition owns (or several share) on its own:
#   input:<name>          a flake input (nixpkgs: NixOS, k3s, kernel; nixlab
#                         in your homelab repo; ...)
#   chart:<name>, chart-major:<name>, image:<ref>, image-tag:<ref>,
#   image-major:<ref>, release:<name>, chart-image:<name>: as above, for that
#                         pin alone
# Renovate makes the same groups: `nix run .#fix` writes them into
# renovate.json5 (lib/update-units.nix), and a check says when they're out
# of date.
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
  extraCatalog ? null,
  ...
}:

let
  # Who owns which pin, and Renovate's groups from it, for a repository's
  # pins/default.nix (pins: its path): nixlab's catalog and platform, and
  # your catalog entries. lib/pin-owners.nix is the index until
  # lib.testIndex gives each definition the same `pins` field: then this
  # reads that, and lib/pin-owners.nix goes.
  pinOwners = pkgs.writeText "pin-owners.nix" ''
    { pins }:
    let
      lib = import ${pkgs.path}/lib;
      path = /. + pins;
      decisions = if builtins.pathExists path then import path else { };
      pinOwners = import ${../../lib/pin-owners.nix} { inherit lib; };
      catalogDirs = [ ${../../catalog} ${
        lib.optionalString (
          extraCatalog != null && (builtins.isPath extraCatalog || extraCatalog ? outPath)
        ) "${extraCatalog}"
      } ];
      index = pinOwners.definitions { inherit decisions catalogDirs; };
      units = import ${../../lib/update-units.nix} { inherit lib; };
    in
    {
      owners = units.ownerOf index;
      renovate = {
        inherit (units) markers;
        block = units.renovateBlock (
          units.renovateRules { inherit decisions index; }
          ++ units.followRules {
            inherit decisions;
            followers = pinOwners.followers { inherit decisions catalogDirs; };
            imageFollowers = pinOwners.followers {
              inherit decisions catalogDirs;
              follows = "image";
            };
          }
          ++ units.majorPinRules { inherit decisions; }
          ++ units.digestRules
        );
      };
    }
  '';
  # pins/default.nix's layout (lib/pins.nix format), for JSON pins.
  pinsFormat = pkgs.writeText "pins-format.nix" ''
    { json }:
    (import ${../../lib/pins.nix} { lib = import ${pkgs.path}/lib; }).format (builtins.fromJSON json)
  '';
  # The VM tests' groups of preloaded images (tests/vm/preloads.nix), read
  # without their labs (nothing is rendered here): each group's apps (null:
  # its whole render) and the other tests that preload from it. Their
  # images are each group's render's (passthru.images, on the
  # vm-images-complete check), which `nix run .#fix` evaluates one group at
  # a time.
  vmGroups =
    lib.mapAttrs
      (_: g: {
        # The apps whose render runs the test when it changes (null: all).
        apps = if g.wholeRender or false then null else g.apps or null;
        usedBy = g.usedBy or [ ];
      })
      (
        import ../../tests/vm/preloads.nix {
          labs = { };
          testImages = { };
          images = { };
        }
      );
  groupNames = lib.escapeShellArgs (lib.attrNames vmGroups);
  build = check: "nix build --no-link --print-out-paths .#checks.x86_64-linux.${check}";
  # A group's render (with passthru.images).
  groupRender = group: "vm-images-complete.renders.${group}";
  # The nixlab repo only: the VM tests' preloaded images, regenerated into
  # pins/lock.json (vmTests.<group>.<name>: "name:tag@sha256:...", and each
  # digest's hash in images) from each group's render. An image already
  # there keeps its digest and hash (one the render names by tag alone: the
  # digest it was first pinned at); a new one is fetched once.
  vmImages = ''
    echo "==> Updating the VM tests' images" >&2
    local group images known ref base digest name tag key kept hash tests='{}' hashes='{}'
    local -a by
    local -A count keys long
    # What's there: "name tag digest hash" lines.
    known=$(lock_json | jq -r '.images // {} | to_entries[] | select(.value.hash and .value.image)
      | (.value.image | capture("^(?<n>.+):(?<t>[^:/@]+)$")) as $i | [$i.n, $i.t, .key, .value.hash] | @tsv')
    for group in ${groupNames}; do
      images=$(nix eval --json ".#checks.x86_64-linux.${groupRender "$group"}.images" | jq -r '.[]') \
        || { echo "couldn't read the images of $group's render" >&2; return 1; }
      # Each image's name in the group: its repository's last part; where
      # two share one, their whole paths (image_name), with the tag if
      # that's still the same.
      count=() keys=() long=()
      for ref in $images; do
        base=''${ref%@*} name=''${base%:*} key=''${name##*/}
        count[$key]=$(( ''${count[$key]:-0} + 1 ))
      done
      for ref in $images; do
        base=''${ref%@*} name=''${base%:*} key=''${name##*/}
        if (( ''${count[$key]} > 1 )); then key=$(image_name "$name"); long[$key]=$(( ''${long[$key]:-0} + 1 )); fi
        keys[$ref]=$key
      done
      for ref in $images; do
        # "registry/repository:tag[@sha256:...]", in full (lib/images.nix
        # normalizeImage).
        base=''${ref%@*} digest=""
        [[ "$ref" == *@sha256:* ]] && digest=''${ref#*@}
        name=''${base%:*} tag=''${base##*:} key=''${keys[$ref]}
        if (( ''${long[$key]:-0} > 1 )); then key="$key-$(tr '[:upper:]' '[:lower:]' <<<"$tag" | sed -E 's/[^a-z0-9]+/-/g; s/^-//; s/-$//')"; fi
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
        tests=$(jq -c --arg g "$group" --arg k "$key" --arg r "$name:$tag@$digest" '.[$g][$k] = $r' <<<"$tests")
        hashes=$(jq -c --arg d "$digest" --arg h "$hash" --arg i "$name:$tag" '.[$d] = { hash: $h, image: $i }' <<<"$hashes")
      done
    done
    lock_edit --argjson t "$tests" --argjson h "$hashes" '.vmTests = $t | .images = $h'
  '';
  # The nixlab repo only: the generated docs (docs/cli.md, docs/catalog.md,
  # docs/platform-services.md, docs/interfaces.md, docs/alerts.md,
  # docs/options/, docs/apps/, docs/credits.md) and the derived values'
  # snapshot, each from the check that compares it.
  regenerateDocs = ''
    echo "==> Regenerating the docs and the derived values' snapshot" >&2
    local out
    out=$(${build "cli-reference"}) && cp "$out" docs/cli.md && chmod u+w docs/cli.md || return 1
    out=$(${build "catalog-reference"}) && cp "$out" docs/catalog.md && chmod u+w docs/catalog.md || return 1
    out=$(${build "platform-services-reference"}) && cp "$out" docs/platform-services.md && chmod u+w docs/platform-services.md || return 1
    out=$(${build "interfaces-reference"}) && cp "$out" docs/interfaces.md && chmod u+w docs/interfaces.md || return 1
    out=$(${build "alerts-reference"}) && cp "$out" docs/alerts.md && chmod u+w docs/alerts.md || return 1
    out=$(${build "credits-reference"}) && cp "$out" docs/credits.md && chmod u+w docs/credits.md || return 1
    out=$(nix build --no-link --print-out-paths .#options-doc) || return 1
    rm -rf docs/options && cp -r "$out" docs/options && chmod -R u+w docs/options
    out=$(nix build --no-link --print-out-paths .#apps-doc) || return 1
    rm -rf docs/apps && cp -r "$out" docs/apps && chmod -R u+w docs/apps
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
        [ "@library@" "@pinsFormat@" "@chartImagesCheck@" "@pinOwners@" ]
        [ (lib.boolToString library) "${pinsFormat}" "chart-images" "${pinOwners}" ]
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
      # image, the quick ones (vm-images-complete among them) plus the VM
      # tests whose render changed (a group with apps: one of those apps)
      # or whose preloaded images did (image_tests: pins/lock.json, by
      # digest), and the tests that preload from those groups (usedBy).
      affected_tests() {
        local kind=$1
        ${
          if library then
            ''
              local all group
              all=$(nix eval --json .#checks.x86_64-linux --apply builtins.attrNames | jq -r '.[]') || return 1
              if [[ "$kind" == input ]]; then echo "$all"; return; fi
              grep -vxE 'host-.*|vm-.*' <<<"$all"
              echo vm-images-complete
              {
                ${lib.concatStrings (
                  lib.mapAttrsToList (group: g: ''
                    if ${
                      if g.apps == null then
                        ''! diff -rq "''${before[${group}]}" "''${after[${group}]}" >/dev/null 2>&1''
                      else if g.apps == [ ] then
                        "false"
                      else
                        lib.concatMapStringsSep " || " (
                          app: ''! diff -rq "''${before[${group}]}/${app}" "''${after[${group}]}/${app}" >/dev/null 2>&1''
                        ) g.apps
                    }; then echo ${group}; fi
                  '') vmGroups
                )}
                image_tests HEAD
              } | sort -u | while IFS= read -r group; do
                echo "$group"
                case $group in
                  ${lib.concatStrings (
                    lib.mapAttrsToList (
                      group: g:
                      lib.optionalString (g.usedBy != [ ]) "${group}) printf '%s\\n' ${lib.escapeShellArgs g.usedBy} ;;\n"
                    ) vmGroups
                  )}
                esac
              done | { grep -Fx -f <(echo "$all") || true; }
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
      # The VM test groups' renders' store paths: "<group> <path>" lines.
      snapshot() {
        ${
          if library then
            ''
              local g
              for g in ${groupNames}; do echo "$g $(${build (groupRender "$g")})"; done
            ''
          else
            ":"
        }
      }

      main "$@"
    '';
}
