# The images nixlab runs (pins/images.nix), and their parts for Helm values;
# the Helm charts' own images by digest (pins/chart-images.nix), but those
# pins/chart-images-unpinned.nix names.
{ lib }:

let
  chartImages = import ../pins/chart-images.nix;
  chartImagesUnpinned = import ../pins/chart-images-unpinned.nix;

  # Whether an image runs by tag, never by digest: its repository (without
  # the tag) is in pins/chart-images-unpinned.nix.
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

  # "image" as the chart renders it, with its digest (pins/chart-images.nix)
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
  images = import ../pins/images.nix;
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
  # that pins/chart-images.nix has (the charts' own images, as rendered)
  # gets "@sha256:..." (`nix run .#update -- chart-images` keeps that file
  # current). Any other image is left as it is, and so are those that run
  # by tag (pins/chart-images-unpinned.nix: their component compares them
  # with a tag as strings).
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
