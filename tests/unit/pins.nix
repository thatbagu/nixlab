# Every pin lives in pins/: no image reference or digest anywhere else in
# what nixlab runs (modules/, lib/, catalog/, tools/). Comments may show
# examples. pins/lock.json follows pins/default.nix (pins-lock), which is in
# its one layout (pins-layout); the Gateway API's install (pins/default.nix's
# releases.gateway-api) is fetched by the hash pins/lock.json has for it (a
# fixed-output fetch proves the hash; a stale lock throws instead of
# building), checked here only for the bundle version it's pinned to. And
# every image the
# charts render runs by digest, but those with byDigest = false (Longhorn's
# manager), which run by tag. Each failure names the fix.
{
  pkgs,
  lib,
  labs,
  chartImagesOf,
  expect,
  is,
  testLib,
}:

let
  pinsLib = import ../../lib/pins.nix { inherit lib; };
  decisions = import ../../pins/default.nix;
  lock = builtins.fromJSON (builtins.readFile ../../pins/lock.json);
  gatewayApi = pinsLib.nixlab.releases.gateway-api;
  gatewayInstall = pkgs.fetchurl { inherit (gatewayApi) url hash; };
  fix = "run `nix run .#fix`";
  # Every icon a catalog entry's meta.icon names, read independently of
  # pins/default.nix icons (lib/catalog/catalog.nix's entries alone, like
  # lib/build/catalog-site.nix's own usedIcons, which `nix run .#fix`
  # (tools/ops/update.sh icon_pins) keeps pins/default.nix icons.names and
  # pins/lock.json icons.hashes matching).
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  inherit
    (import ../../lib {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    })
    catalog
    ;
  usedIcons = lib.unique (
    lib.filter (i: i != null) (
      map (n: catalog.entries.${n}.meta.icon or null) (lib.attrNames catalog.entries)
    )
  );
  # A check that fails listing the problems, or passes without any.
  report =
    name: what: problems:
    pkgs.runCommand name { } (
      if problems == [ ] then
        "touch $out"
      else
        ''
          cat <<'EOF'
          ${what}:
          ${lib.concatMapStringsSep "\n" (p: "  " + p) problems}
          EOF
          exit 1
        ''
    );

  # pins/lock.json against pins/default.nix: an entry for each chart and
  # release, of its version (a hash itself can't be checked without
  # downloading: the build does that), and none left over; a hash for each
  # VM test image, and none left over; and a VM test image pinned in
  # pins/default.nix by that same digest.
  lockProblemsOf =
    decisions: lock:
    let
      chartsOf = decisions.charts or { };
      releasesOf = decisions.releases or { };
      lockCharts = lock.charts or { };
      lockReleases = lock.releases or { };
      lockImages = lock.images or { };
      vmRefs = lib.unique (lib.concatMap lib.attrValues (lib.attrValues (lock.vmTests or { })));
      parse = builtins.match "(.+):([^:/@]+)@(sha256:[0-9a-f]{64})";
      # name:tag as the VM tests spell it (Docker Hub's in full, "latest"
      # for no tag).
      normalize =
        image:
        let
          full =
            if builtins.match "[^/]+\\.[a-z]+/.*" image != null then
              image
            else if lib.hasInfix "/" image then
              "docker.io/${image}"
            else
              "docker.io/library/${image}";
        in
        if builtins.match ".*:[^/]*" full != null then full else "${full}:latest";
      pinnedDigests = lib.listToAttrs (
        lib.concatMap (
          i:
          let
            m = builtins.match "([^@]+)@(sha256:[0-9a-f]{64})" (if builtins.isString i then i else i.ref);
          in
          lib.optional (m != null) (lib.nameValuePair (normalize (lib.head m)) (lib.last m))
        ) (lib.attrValues (decisions.images or { }))
      );
      parsed = lib.filter (r: parse r != null) vmRefs;
      missing =
        what: have: want:
        map (n: "${n}: ${what}") (lib.subtractLists have want);
    in
    lib.concatLists [
      (missing "a chart without its hash in pins/lock.json" (lib.attrNames lockCharts) (
        lib.attrNames chartsOf
      ))
      (missing "in pins/lock.json, not a chart in pins/default.nix" (lib.attrNames chartsOf) (
        lib.attrNames lockCharts
      ))
      (lib.concatLists (
        lib.mapAttrsToList (
          n: c:
          let
            l = lockCharts.${n} or null;
            chart = c.chart or (lib.last (lib.splitString "/" n));
          in
          lib.optional (l != null && (l.version != c.version || l.repo != c.repo || l.chart != chart))
            "${n}: pins/lock.json has the chart ${l.chart} ${l.version} (${l.repo}), not ${chart} ${c.version} (${c.repo})"
        ) chartsOf
      ))
      (missing "a release without its hash in pins/lock.json" (lib.attrNames lockReleases) (
        lib.attrNames releasesOf
      ))
      (missing "in pins/lock.json, not a release in pins/default.nix" (lib.attrNames releasesOf) (
        lib.attrNames lockReleases
      ))
      (lib.concatLists (
        lib.mapAttrsToList (
          n: r:
          let
            l = lockReleases.${n} or null;
          in
          lib.optional (
            l != null && (l.version != r.version || l.url != r.url r.version)
          ) "${n}: pins/lock.json has the release ${l.version} (${l.url}), not ${r.version}"
        ) releasesOf
      ))
      (map (r: "${r}: a VM test image not as name:tag@sha256:...") (
        lib.filter (r: parse r == null) vmRefs
      ))
      (lib.concatMap (
        r:
        let
          m = parse r;
          image = "${lib.elemAt m 0}:${lib.elemAt m 1}";
          digest = lib.elemAt m 2;
        in
        lib.optional (
          (lockImages.${digest}.image or null) != image
        ) "${r}: a VM test image without its hash in pins/lock.json"
        ++ lib.optional (
          (pinnedDigests.${image} or digest) != digest
        ) "${r}: a VM test image, but pins/default.nix pins ${image} by ${pinnedDigests.${image} or ""}"
      ) parsed)
      (missing "in pins/lock.json, an image no VM test preloads" (map (
        r: lib.elemAt (parse r) 2
      ) parsed) (lib.attrNames lockImages))
    ];
in
{
  pins = testLib.markWholeTree (
    pkgs.runCommand "pins" { } ''
      found=$(cd ${../..} && grep -rnE '@sha256:[0-9a-f]{64}|"[a-z0-9.-]+\.[a-z]+/[a-z0-9._/-]+:[A-Za-z0-9._-]+' \
        modules lib catalog tools --include='*.nix' --include='*.sh' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
      if [ -n "$found" ]; then
        echo "Pins belong in pins/default.nix (images.<name>, read as nixlab.images.<name>):"
        echo "$found"
        exit 1
      fi

      # The fetch above already proves pins/lock.json's hash for
      # releases.gateway-api matches what's downloaded (a stale hash throws
      # before this runs); here only that the version pinned in
      # pins/default.nix is the one the file itself claims (a version bumped
      # without its hash would otherwise pass: a download already in the
      # store is reused).
      others=$(grep -E '^ +gateway\.networking\.k8s\.io/bundle-version:' ${gatewayInstall} \
        | grep -vE ':[[:space:]]+v${lib.escapeRegex gatewayApi.version}$' || true)
      if [ -n "$others" ] || ! grep -q 'gateway.networking.k8s.io/bundle-version' ${gatewayInstall}; then
        echo "pins/default.nix's releases.gateway-api (${gatewayApi.version}) doesn't match its standard-install.yaml's bundle version: ${fix}"
        exit 1
      fi
      touch $out
    ''
  );

  # pins/lock.json has what pins/default.nix pins, and nothing else.
  pins-lock = report "pins-lock" "pins/lock.json doesn't follow pins/default.nix (${fix})" (
    lockProblemsOf decisions lock
  );
  # ... and finds what doesn't: a chart bumped without its hash, a chart or
  # image left over, a VM test image whose digest Renovate moved.
  pins-lock-finds =
    let
      d = "sha256:${lib.fixedWidthString 64 "1" ""}";
      e = "sha256:${lib.fixedWidthString 64 "2" ""}";
      decisions' = {
        charts."r/c" = {
          repo = "https://r";
          version = "2.0.0";
        };
        images.a = "docker.io/library/alpine:3@${e}";
      };
      lock' = {
        charts = {
          "r/c" = {
            chart = "c";
            hash = "sha256-x";
            repo = "https://r";
            version = "1.0.0";
          };
          "r/gone" = {
            chart = "gone";
            hash = "sha256-x";
            repo = "https://r";
            version = "1.0.0";
          };
        };
        images = {
          ${d} = {
            hash = "sha256-x";
            image = "docker.io/library/alpine:3";
          };
          ${e} = {
            hash = "sha256-x";
            image = "docker.io/library/alpine:9";
          };
        };
        vmTests.vm-x.alpine = "docker.io/library/alpine:3@${d}";
      };
      problems = lockProblemsOf decisions' lock';
      has = s: lib.any (lib.hasInfix s) problems;
    in
    expect "pins-lock-finds" [
      (is (lockProblemsOf decisions lock == [ ]) "nixlab's own lock follows its pins")
      (is (has "r/c: pins/lock.json has the chart c 1.0.0") "a chart's new version without its hash")
      (is (has "r/gone: in pins/lock.json, not a chart") "a chart left over")
      (is (has "pins/default.nix pins docker.io/library/alpine:3 by ${e}") "a VM test image's moved digest")
      (is (has "${e}: in pins/lock.json, an image no VM test preloads") "an image hash left over")
      (is (lib.length problems == 4) "nothing else: ${toString problems}")
    ];

  # Every icon a catalog entry's meta.icon names (usedIcons, read
  # independently above) is in pins/default.nix icons.names, with its hash
  # in pins/lock.json icons.hashes at the commit pins/default.nix pins
  # (${fix} keeps both from the same list: tools/ops/update.sh icon_pins).
  icons =
    let
      namesOf = decisions.icons.names or [ ];
      hashesOf = lock.icons.hashes or { };
      commitMatches = (lock.icons.commit or null) == (decisions.icons.commit or null);
    in
    report "icons" "pins/lock.json doesn't have every used icon's hash (${fix})" (
      lib.optional (
        !commitMatches
      ) "pins/lock.json icons.commit doesn't match pins/default.nix icons.commit: ${fix}"
      ++ lib.concatMap (
        i:
        lib.optional (!lib.elem i namesOf) "${i}: not in pins/default.nix icons.names: ${fix}"
        ++ lib.optional (
          commitMatches && !(hashesOf ? ${i})
        ) "${i}: no hash in pins/lock.json icons.hashes: ${fix}"
      ) usedIcons
    );

  # Every icon fetch (pinsLib's resolved icons, lib/pins.nix, what
  # lib/build/catalog-site.nix's fetchurl actually gets) has more than one
  # URL (a mirror: raw.githubusercontent.com, then jsDelivr's GitHub CDN)
  # or its own retry options (curlOptsList): a 503 from one CDN
  # (nixlab-sh/nixlab#527, #536, #560, #572, #579) shouldn't fail the fetch
  # outright, with nowhere else to try and nothing more to wait for.
  icons-mirrors =
    let
      resolved = pinsLib.nixlab.icons;
      mirrorsOf = i: lib.length (i.urls or (lib.optional (i ? url) i.url));
      retriesOf = i: i.curlOptsList or [ ];
    in
    report "icons-mirrors"
      "These icon fetches have neither a second mirror nor retry options (lib/pins.nix)"
      (
        lib.filter (name: mirrorsOf resolved.${name} < 2 && retriesOf resolved.${name} == [ ]) (
          lib.attrNames resolved
        )
      );

  # pins/default.nix is in its one layout (lib/pins.nix format), the one
  # the update tool writes: sorted, one setting a line.
  pins-layout = pkgs.runCommand "pins-layout" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
    nixfmt < ${pkgs.writeText "default.nix" (pinsLib.format decisions)} > canonical.nix
    if ! cmp -s canonical.nix ${../../pins/default.nix}; then
      echo "pins/default.nix isn't in its layout (sorted, one setting a line): ${fix}"
      diff -u ${../../pins/default.nix} canonical.nix | head -40
      exit 1
    fi
    touch $out
  '';

  # Every image the platform's charts render runs by digest: each one is
  # pinned in pins/default.nix (the renders pin it: pin-chart-images in
  # modules/k8s/nixidy.nix). These labs have every chart nixlab pins
  # between them, and are only evaluated. `nix run .#fix` reads the same
  # (passthru.chartImages: each image with its chart) to pin what's new.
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
      # Each image with the first chart (by name) that renders it.
      chartImages = lib.foldl' (
        acc: name:
        acc // lib.filterAttrs (i: chart: !(acc ? ${i}) || chart < acc.${i}) (chartImagesOf labs.${name})
      ) { } checked;
      unpinned =
        name:
        let
          lab = labs.${name};
          rendered = lib.concatMap (lib.concatMap objectImages) (
            lib.attrValues lab.nixidyEnv.config.build._transformedObjects
          );
        in
        map (i: "${i} (${name})") (
          lib.intersectLists (lib.attrNames (chartImagesOf lab)) (
            lib.filter (i: !lib.hasInfix "@sha256:" i) rendered
          )
        );
    in
    report "chart-images" "These charts' images render without a digest (${fix})" (
      lib.unique (lib.concatMap unpinned checked)
    )
    // {
      inherit chartImages;
    };

  # What runs by tag (byDigest = false in pins/default.nix) renders by tag, as its
  # own arguments name it: longhorn-manager compares its pods' images with
  # --manager-image as strings, and with a digest on the image alone it
  # took every manager, itself included, for an old one and crash-looped
  # (v0.35.0). Longhorn's other chart images still run by digest.
  chart-images-by-tag =
    let
      inherit (import ../../lib/images.nix { inherit lib; }) runsByTag;
      objects = lib.concatLists (
        lib.attrValues labs.monitoring-full.nixidyEnv.config.build._transformedObjects
      );
      find =
        kind: name:
        lib.findFirst (o: o.kind == kind && o.metadata.name == name) (throw "no ${kind} ${name}") objects;
      spec = o: o.spec.template.spec;
      container =
        o: name: lib.findFirst (c: c.name == name) (throw "no container ${name}") (spec o).containers;
      manager = find "DaemonSet" "longhorn-manager";
      managerContainer = container manager "longhorn-manager";
      # The value after an argument (null without it).
      argAfter =
        flag: args:
        let
          i = lib.lists.findFirstIndex (a: a == flag) null args;
        in
        if i == null then null else lib.elemAt args (i + 1);
      deployer = find "Deployment" "longhorn-driver-deployer";
      ui = find "Deployment" "longhorn-ui";
      prePull =
        lib.findFirst (c: lib.hasInfix "share-manager" c.image) (throw "no share-manager pre-pull")
          ((spec manager).containers ++ (spec manager).initContainers or [ ]);
      digest = lib.hasInfix "@sha256:";
    in
    expect "chart-images-by-tag" [
      (is (!digest managerContainer.image) "longhorn-manager runs by tag, not ${managerContainer.image}")
      (is (argAfter "--manager-image" managerContainer.command == managerContainer.image)
        "longhorn-manager's image is its --manager-image (${toString (argAfter "--manager-image" managerContainer.command)}), not ${managerContainer.image}"
      )
      (is (lib.all (c: !digest c.image) (
        (spec deployer).containers ++ (spec deployer).initContainers or [ ]
      )) "the driver deployer runs longhorn-manager by tag too")
      (is (lib.all (c: digest c.image) (spec ui).containers) "longhorn-ui still runs by digest")
      (is (digest prePull.image) "the share-manager pre-pull still runs by digest, not ${prePull.image}")
      (is (runsByTag "docker.io/longhornio/longhorn-manager:v9.9.9") "runsByTag: any tag of the repository")
      (is (runsByTag "docker.io/longhornio/longhorn-manager:v1@sha256:${lib.fixedWidthString 64 "0" ""}") "runsByTag: with a digest too")
      (is (!runsByTag "docker.io/longhornio/longhorn-ui:v1.13.0") "runsByTag: not another repository")
      (is (!runsByTag "docker.io/longhornio/longhorn-manager") "runsByTag: not without a tag")
    ];

  # Every rendered container whose image is pinned by digest pulls it only
  # once (imagePullPolicy = "IfNotPresent": lib/images.nix pinChartImages,
  # run by every app's objects), unless it set its own policy: an
  # airgapped node otherwise keeps re-pulling an image it already has
  # (ImagePullBackOff), as #515's audiobookshelf-only fix found. The same
  # labs as chart-images, plus a catalog one, between them render every
  # catalog entry's and platform service's own containers, not only
  # charts'.
  pull-policy =
    let
      inherit (import ../../lib/images.nix { inherit lib; }) objectContainers;
      checked = [
        "monitoring-full"
        "monitoring"
        "app-backups-vm"
        "flux-bootstrap-vm"
        "cilium-bootstrap-vm"
        "catalog-k8s"
      ];
      problemsOf =
        name:
        let
          lab = labs.${name};
          containers = lib.concatMap (lib.concatMap objectContainers) (
            lib.attrValues lab.nixidyEnv.config.build._transformedObjects
          );
        in
        map (c: "${c.name} (${name}): ${c.image}, imagePullPolicy ${c.imagePullPolicy or "unset"}") (
          lib.filter (
            c: lib.hasInfix "@sha256:" c.image && (c.imagePullPolicy or null) != "IfNotPresent"
          ) containers
        );
    in
    report "pull-policy"
      "These rendered containers are pinned by digest but don't have imagePullPolicy = \"IfNotPresent\""
      (lib.unique (lib.concatMap problemsOf checked));
}
