# Every VM test's group of preloaded images (tests/vm/preloads.nix) is
# exactly what its render makes the cluster pull, and the test's own: one
# that's missing leaves its pod in ImagePullBackOff in a VM with no
# internet (one left over only slows k3s' start, but says the lock wasn't
# regenerated). Each group's images are its render's passthru.images
# (vm-images-complete.renders.<group>), which `nix run .#fix` reads to
# write pins/lock.json (vmTests). They're rendered only when this check is
# built (or by `nix run .#fix`), never for listing the checks.
{
  labs,
  lib,
  pkgs,
  testImages,
  expect,
  is,
}:

let
  imagesLib = import ../../lib/images.nix { inherit lib; };
  pinned = (builtins.fromJSON (builtins.readFile ../../pins/lock.json)).vmTests or { };
  groups = import ../vm/preloads.nix {
    inherit labs testImages;
    inherit (imagesLib) images;
  };

  # A group's render with passthru.images: every image its apps pull
  # (sorted, in full: lib/images.nix normalizeImage), and the test's own.
  renderOf =
    g:
    let
      env = g.lab.nixidyEnv;
      objects = env.config.build._transformedObjects;
      apps = g.apps or (lib.attrNames objects);
      all = lib.unique (
        lib.sort (a: b: a < b) (
          lib.concatMap (app: lib.concatMap imagesLib.pulledImages (objects.${app} or [ ])) apps
          ++ map imagesLib.normalizeImage g.extraImages
        )
      );
      # An image named by tag alone where it's also named with its digest
      # (a container's image, and the same in another's args): once, the
      # latter.
      byDigest = map noDigest (lib.filter (lib.hasInfix "@sha256:") all);
      images = lib.filter (i: lib.hasInfix "@sha256:" i || !lib.elem i byDigest) all;
    in
    env.environmentPackage
    // {
      inherit images;
      passthru = (env.environmentPackage.passthru or { }) // {
        inherit images;
      };
    };
  renders = lib.mapAttrs (_: renderOf) groups;

  # A preloaded image is a wanted one when its name and tag are the same,
  # and its digest too if the render names one.
  noDigest = ref: lib.head (lib.splitString "@" ref);
  same = want: have: if lib.hasInfix "@sha256:" want then want == have else want == noDigest have;
  problemsOf =
    group: images:
    let
      have = lib.attrValues (pinned.${group} or { });
    in
    map (i: "${group}: ${i} isn't preloaded") (lib.filter (i: !lib.any (same i) have) images)
    ++ map (h: "${group}: ${h} is preloaded, but nothing pulls it") (
      lib.filter (h: !lib.any (i: same i h) images) have
    );
  problems =
    lib.concatLists (lib.mapAttrsToList (group: r: problemsOf group r.images) renders)
    ++ map (group: "${group}: in pins/lock.json, not a group in tests/vm/preloads.nix") (
      lib.attrNames (removeAttrs pinned (lib.attrNames groups))
    );
in
{
  vm-images-complete =
    pkgs.runCommand "vm-images-complete" { } (
      if problems == [ ] then
        "touch $out"
      else
        ''
          cat <<'EOF'
          pins/lock.json's VM test images (vmTests) aren't what the tests' renders pull: run `nix run .#fix`
          ${lib.concatMapStringsSep "\n" (p: "  " + p) problems}
          EOF
          exit 1
        ''
    )
    // {
      inherit renders;
    };

  # What an object makes the cluster pull (lib/images.nix pulledImages),
  # in full, wherever its containers are, and only real image references
  # among their words.
  pulled-images =
    let
      inherit (imagesLib) pulledImages;
      d = "sha256:${lib.fixedWidthString 64 "0" "1"}";
      deployment = {
        kind = "Deployment";
        spec.template.spec = {
          initContainers = [ { image = "busybox"; } ];
          containers = [
            {
              image = "quay.io/x/manager:v1@${d}";
              args = [
                "--engine-image"
                "longhornio/longhorn-engine:v1.13.0"
                "--reloader=quay.io/x/reloader:v2"
                "--listen=0.0.0.0:9090"
                "--config=/etc/x/config.yaml"
                "--url=http://svc.ns:8080/path"
              ];
              env = [
                {
                  name = "CSI_IMAGE";
                  value = "registry.k8s.io/sig-storage/csi-attacher:v4.13.0";
                }
                {
                  name = "DB";
                  value = "db:5432";
                }
              ];
            }
          ];
        };
      };
    in
    expect "pulled-images" [
      (is (
        lib.sort (a: b: a < b) (pulledImages deployment) == [
          "docker.io/library/busybox:latest"
          "docker.io/longhornio/longhorn-engine:v1.13.0"
          "quay.io/x/manager:v1@${d}"
          "quay.io/x/reloader:v2"
          "registry.k8s.io/sig-storage/csi-attacher:v4.13.0"
        ]
      ) "a workload's images: its containers', and those named in their args and environment, in full")
      (is (
        pulledImages {
          kind = "CronJob";
          spec.jobTemplate.spec.template.spec.containers = [ { image = "docker.io/redis:8"; } ];
        } == [ "docker.io/library/redis:8" ]
      ) "a CronJob's, Docker Hub's official images under library/")
      (is (
        pulledImages {
          apiVersion = "monitoring.coreos.com/v1";
          kind = "Prometheus";
          spec.image = "quay.io/prometheus/prometheus:v3";
        } == [ "quay.io/prometheus/prometheus:v3" ]
      ) "the Prometheus operator's resources' spec.image")
      (is (
        pulledImages {
          kind = "Pod";
          metadata.annotations."helm.sh/hook" = "test";
          spec.containers = [ { image = "busybox"; } ];
        } == [ ]
      ) "a chart's test pod pulls nothing (it never runs)")
    ];

  # A digest never changes what it names, so pinChartImages (run by every
  # app's objects: modules/k8s/nixidy.nix pin-chart-images) also sets
  # imagePullPolicy = "IfNotPresent" on a container it leaves pinned by
  # digest, unless the container already set its own - without it,
  # Kubernetes' own default for a floating tag (or no tag at all) is
  # Always, so an airgapped node keeps re-pulling an image it already has
  # (ImagePullBackOff).
  pin-pull-policy =
    let
      inherit (imagesLib) pinChartImages images;
      deployment = containers: {
        kind = "Deployment";
        spec.template.spec.containers = containers;
      };
      containerOf =
        containers: lib.head (pinChartImages (deployment containers)).spec.template.spec.containers;
    in
    expect "pin-pull-policy" [
      (is (
        (containerOf [
          {
            name = "a";
            image = images.curl-jq;
          }
        ]).imagePullPolicy == "IfNotPresent"
      ) "already pinned by digest (its own tag is still \"latest\"): pulled once")
      (is (
        (containerOf [
          {
            name = "a";
            image = images.curl-jq;
            imagePullPolicy = "Always";
          }
        ]).imagePullPolicy == "Always"
      ) "an explicit policy of its own stays, digest or not")
      (is (
        !(
          (containerOf [
            {
              name = "a";
              image = "docker.io/longhornio/longhorn-manager:v9.9.9";
            }
          ])
            ? imagePullPolicy
        )
      ) "runs by tag (byDigest = false): no digest to pin, so no policy forced either")
    ];
}
