# The images nixlab runs (pins/default.nix images, lib/pins.nix), and their
# parts for Helm values; the Helm charts' own images by digest (the entries
# with from = "chart:...", and any other pinned image a chart renders as is),
# but those with byDigest = false. A homelab repo's pins (userPinsDir) lay
# over nixlab's.
{
  lib,
  userPinsDir ? null,
}:

let
  pins = (import ./pins.nix { inherit lib; }).merged userPinsDir;
  noDigest = ref: lib.head (lib.splitString "@" ref);
  entries = lib.filterAttrs (_: i: i.from != "test") pins.images;
  # What a chart renders (its image without a digest) -> the digest pinned
  # for it.
  chartImages = lib.listToAttrs (
    lib.concatMap (
      i:
      let
        m = builtins.match "([^@]+)@(sha256:[0-9a-f]{64})" i.ref;
      in
      lib.optional (i.byDigest && m != null) (lib.nameValuePair (lib.head m) (lib.last m))
    ) (lib.attrValues entries)
  );
  # The repositories whose images run by tag (byDigest = false), each with why.
  chartImagesUnpinned = lib.listToAttrs (
    map (i: lib.nameValuePair (noDigest i.ref) i.why) (
      lib.filter (i: !i.byDigest) (lib.attrValues entries)
    )
  );

  # Whether an image runs by tag, never by digest: its repository (without
  # the tag) is one with byDigest = false.
  runsByTag =
    image:
    let
      m = builtins.match "([^@]*[^/@]):[^:/@]+(@sha256:[0-9a-f]+)?" image;
    in
    m != null && chartImagesUnpinned ? ${lib.head m};

  # Where an object keeps its pod spec (null: it has none).
  podSpecPath =
    obj:
    {
      Pod = [ "spec" ];
      Deployment = podTemplate;
      StatefulSet = podTemplate;
      DaemonSet = podTemplate;
      ReplicaSet = podTemplate;
      Job = podTemplate;
      CronJob = [
        "spec"
        "jobTemplate"
      ]
      ++ podTemplate;
    }
    .${obj.kind or ""} or null;
  podTemplate = [
    "spec"
    "template"
    "spec"
  ];
  # The Prometheus operator's resources name their main image in spec.image
  # (the operator makes the StatefulSet).
  operatorKinds = [
    "Prometheus"
    "Alertmanager"
    "ThanosRuler"
  ];
  isOperatorResource =
    obj:
    lib.elem (obj.kind or "") operatorKinds
    && lib.hasPrefix "monitoring.coreos.com/" (obj.apiVersion or "")
    && (obj.spec.image or null) != null;
  podSpecOf =
    obj:
    let
      path = podSpecPath obj;
    in
    if path == null then null else lib.attrByPath path null obj;

  # "image" as the chart renders it, with its digest (chartImages)
  # when it has none yet and isn't one that runs by tag.
  pinImage =
    image:
    if lib.hasInfix "@sha256:" image || runsByTag image || !(chartImages ? ${image}) then
      image
    else
      "${image}@${chartImages.${image}}";
  pinContainers = map (c: if c ? image then c // { image = pinImage c.image; } else c);
  pinPodSpec =
    spec:
    spec
    // lib.mapAttrs (_: pinContainers) (
      lib.getAttrs (lib.filter (k: spec ? ${k}) [
        "containers"
        "initContainers"
      ]) spec
    );
in
{
  # images.<name>: each pinned image's "registry/repository:tag@sha256:..."
  # (the VM tests' own fixtures aside: testImages).
  images = lib.mapAttrs (_: i: i.ref) entries;
  testImages = lib.mapAttrs' (n: i: lib.nameValuePair (lib.removePrefix "test-" n) i.ref) (
    lib.filterAttrs (_: i: i.from == "test") pins.images
  );
  inherit chartImages chartImagesUnpinned runsByTag;

  # registry, repository, version (the tag) and tag (with its digest, as
  # Helm charts' image.tag takes it) of "registry/repository:tag[@sha256:...]".
  imageParts =
    ref:
    let
      m = builtins.match "([^/]+)/([^:@]+):([^@]+)(@sha256:[0-9a-f]{64})?" ref;
      at = lib.elemAt m;
    in
    if m == null then
      throw "not a pinned image (registry/repository:tag[@sha256:...]): ${ref}"
    else
      {
        registry = at 0;
        repository = at 1;
        version = at 2;
        tag = at 2 + (if at 3 == null then "" else at 3);
      };

  # Whether an object runs containers whose images objectImages lists (a
  # workload's pod template, a Pod, the Prometheus operator's resources).
  hasImages = obj: podSpecOf obj != null || isOperatorResource obj;

  # The images an object runs: its containers' and init containers'.
  objectImages =
    obj:
    let
      spec = podSpecOf obj;
    in
    lib.optional (isOperatorResource obj) obj.spec.image
    ++ lib.optionals (spec != null) (
      lib.concatMap (k: lib.filter (i: i != null) (map (c: c.image or null) (spec.${k} or [ ]))) [
        "containers"
        "initContainers"
      ]
    );

  # An object with its images pinned by digest: each one without a digest
  # that pins/default.nix pins (the charts' own images, as rendered: `nix
  # run .#fix` keeps them) gets "@sha256:...". Any other image is left as
  # it is, and so are those that run by tag (byDigest = false: their
  # component compares them with a tag as strings).
  pinChartImages =
    obj:
    let
      path = podSpecPath obj;
    in
    if isOperatorResource obj then
      lib.recursiveUpdate obj { spec.image = pinImage obj.spec.image; }
    else if path != null && lib.hasAttrByPath path obj then
      lib.updateManyAttrsByPath [
        {
          inherit path;
          update = pinPodSpec;
        }
      ] obj
    else
      obj;
}
