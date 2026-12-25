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
  # Every container of a pod spec found anywhere in an object (a workload's
  # template, a Pod, a custom resource that carries one): containers, init
  # containers and ephemeral containers.
  containersIn =
    v:
    if builtins.isAttrs v then
      lib.concatMap (
        k:
        let
          x = v.${k};
        in
        if
          lib.elem k [
            "containers"
            "initContainers"
            "ephemeralContainers"
          ]
          && builtins.isList x
        then
          lib.filter builtins.isAttrs x
        else
          containersIn x
      ) (lib.attrNames v)
    else if builtins.isList v then
      lib.concatMap containersIn v
    else
      [ ];
  # An image reference among a container's words (its environment's values,
  # args and command split at spaces, "=" and ","): a repository path with a
  # "/" and a tag or a digest. A component that starts other images itself
  # names them so (Longhorn's --engine-image, the Prometheus operator's
  # --prometheus-config-reloader, CSI sidecars in environment variables).
  isImageRef =
    w:
    builtins.match "([a-z0-9.-]+(:[0-9]+)?/)?[a-z0-9]+([._-]+[a-z0-9]+)*(/[a-z0-9]+([._-]+[a-z0-9]+)*)+(:[A-Za-z0-9_][A-Za-z0-9._-]*)?(@sha256:[0-9a-f]{64})?" w
    != null
    && builtins.match ".*/[^/]*[:@][^/]*" w != null;
  wordsOf =
    c:
    lib.concatMap
      (s: lib.filter (w: builtins.isString w && w != "") (builtins.split "[[:space:]=,]+" s))
      (
        lib.filter builtins.isString (
          map (e: e.value or null) (c.env or [ ]) ++ (c.args or [ ]) ++ (c.command or [ ])
        )
      );
  # A Helm chart's test (helm test): it never runs in the cluster.
  isHelmTest = obj: lib.hasPrefix "test" (obj.metadata.annotations."helm.sh/hook" or "");
  # "registry/repository:tag[@sha256:...]" in full, as k3s names an image it
  # has: Docker Hub's with docker.io/ (its official images under library/),
  # the tag "latest" when there's none.
  normalizeImage =
    ref:
    let
      m = builtins.match "([^@]+)(@sha256:[0-9a-f]{64})?" ref;
      base = lib.head m;
      digest = if lib.last m == null then "" else lib.last m;
      parts = lib.splitString "/" base;
      first = lib.head parts;
      hasRegistry =
        lib.length parts > 1 && (lib.hasInfix "." first || lib.hasInfix ":" first || first == "localhost");
      full =
        if first == "docker.io" && lib.length parts == 2 then
          "docker.io/library/${lib.last parts}"
        else if hasRegistry then
          base
        else if lib.length parts == 1 then
          "docker.io/library/${base}"
        else
          "docker.io/${base}";
      tagged = if builtins.match ".*/[^/]*:[^/]*" full != null then full else "${full}:latest";
    in
    tagged + digest;

  # A digest never changes what it names, so pulling it again is pointless:
  # every container whose image ends up pinned by digest gets
  # imagePullPolicy = "IfNotPresent" (Kubernetes' own default for a tag, or
  # none, is Always, so an airgapped node keeps re-pulling it and never
  # starts: ImagePullBackOff), unless it already sets its own.
  withPullPolicy =
    image: c:
    c
    // lib.optionalAttrs (!(c ? imagePullPolicy) && lib.hasInfix "@sha256:" image) {
      imagePullPolicy = "IfNotPresent";
    };
  pinContainers = map (
    c:
    if c ? image then
      let
        image = pinImage c.image;
      in
      withPullPolicy image (c // { inherit image; })
    else
      c
  );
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
      throw "not a pinned image (registry/repository:tag[@sha256:...]): ${ref}. Pin it in pins/default.nix (images.<name> = \"registry/repository:tag@sha256:<digest>\"), read it as nixlab.images.<name>, then run `nix run .#fix`"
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

  # Every container an object runs (containers, init and ephemeral ones),
  # wherever its pod spec is: for checks over a rendered object (pulledImages
  # finds their images the same way).
  objectContainers = obj: containersIn (obj.spec or { });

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

  inherit normalizeImage;

  # Every image an object makes the cluster pull, in full (normalizeImage):
  # its containers' (init and ephemeral ones too, in any pod spec it has),
  # the Prometheus operator's resources' spec.image, and the images its
  # containers name in their environment, args or command (isImageRef), for
  # a component that starts them itself. None for a Helm chart's test.
  pulledImages =
    obj:
    if isHelmTest obj || (obj.kind or "") == "CustomResourceDefinition" then
      [ ]
    else
      let
        containers = containersIn (obj.spec or { });
      in
      map normalizeImage (
        lib.optional (isOperatorResource obj) obj.spec.image
        ++ lib.filter builtins.isString (map (c: c.image or null) containers)
        ++ lib.filter isImageRef (lib.concatMap wordsOf containers)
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
