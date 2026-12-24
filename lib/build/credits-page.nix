# docs/credits.md, generated from what nixlab actually pins (tests/unit/
# docs.nix checks the page is up to date; `nix run .#fix` regenerates it).
# Pure: everything that needs a relative path across directories (flake.lock,
# pins/default.nix, the catalog's entries, lib/pin-owners.nix's index) is
# read by the caller and given here as data (tests/unit/repo.nix
# no-cross-imports).
{
  lib,
  # flake.lock's own direct inputs (its root node's `inputs`, resolved to
  # each one's `locked`): name -> { type; owner; repo; ... } (type =
  # "github" for all of nixlab's today; another fetcher falls back to its
  # own `url`).
  flakeInputs,
  # pins/default.nix itself (charts, images, releases): unresolved, no
  # lock needed (only names and refs, never a hash).
  pins,
  # lib/pin-owners.nix's definitions (catalogDirs: the caller's catalog/):
  # "catalog/<name>".pins.{charts,images,releases}, so a pin a catalog app
  # already claims is credited through its own homepage, not again here.
  pinOwners,
  # The catalog's own entries (nixlab.catalog.entries): name -> { meta =
  # { homepage; ... }; ... }.
  catalog,
  # Ideas and patterns, not dependencies: lib/credits-influences.nix's own
  # list of { name; url; what; }.
  influences,
}:

let
  chartName = name: lib.last (lib.splitString "/" name);
  # For comparing a chart's name with an image's (dashes and case aside).
  norm = s: lib.replaceStrings [ "-" ] [ "" ] (lib.toLower s);

  # A chart's own repo as a link: its Helm repository (an index, for lack
  # of one generic "project page" every chart has), its oci:// scheme (a
  # registry, not a browser) swapped for https.
  chartLink =
    repo: if lib.hasPrefix "oci://" repo then "https://" + lib.removePrefix "oci://" repo else repo;

  # An image's project page, derived from its registry and repository (the
  # tag and digest dropped): docker.io's own "library" images go to Docker
  # Hub's unnamespaced images, the rest of docker.io to its namespaced
  # ones, ghcr.io to the GitHub repository it mirrors, quay.io to its own
  # UI. Any other registry has no such generic page: its own path, on its
  # own registry, is the closest thing. (A ref with no registry at all,
  # "org/name", is docker.io's own short form: a registry has a "." or a
  # ":" (a port) in it, or is "localhost".)
  imageLink =
    ref:
    let
      noDigest = lib.head (lib.splitString "@" ref);
      parts = lib.splitString "/" noDigest;
      first = lib.head parts;
      hasRegistry = lib.hasInfix "." first || lib.hasInfix ":" first || first == "localhost";
      registry = if hasRegistry then first else "docker.io";
      rest = if hasRegistry then lib.tail parts else parts;
      lastName = lib.head (lib.splitString ":" (lib.last rest));
      repository = lib.concatStringsSep "/" (lib.init rest ++ [ lastName ]);
    in
    if registry == "docker.io" then
      if lib.hasPrefix "library/" repository then
        "https://hub.docker.com/_/${lib.removePrefix "library/" repository}"
      else
        "https://hub.docker.com/r/${repository}"
    else if registry == "ghcr.io" then
      "https://github.com/${repository}"
    else if registry == "quay.io" then
      "https://quay.io/repository/${repository}"
    else
      "https://${registry}/${repository}";

  refOf = i: if builtins.isString i then i else i.ref;
  fromOf = i: if builtins.isString i then null else (i.from or null);

  catalogDefs = lib.filterAttrs (n: _: lib.hasPrefix "catalog/" n) pinOwners;
  claimed = kind: lib.unique (lib.concatMap (d: d.pins.${kind} or [ ]) (lib.attrValues catalogDefs));

  # Platform: every chart, image and release not already claimed by a
  # catalog app (credited through its own homepage below) or, for images,
  # a VM test's fixture (from = "test": never really run for you).
  platformCharts = lib.filterAttrs (n: _: !lib.elem n (claimed "charts")) pins.charts;
  platformImages = lib.filterAttrs (
    n: i: !lib.elem n (claimed "images") && fromOf i != "test"
  ) pins.images;
  platformReleases = lib.filterAttrs (n: _: !lib.elem n (claimed "releases")) pins.releases;

  chartKeys = lib.attrNames platformCharts;
  imageKeys = lib.attrNames platformImages;

  # An image named just like a chart's own project (traefik, pihole,
  # external-dns, prometheus, volsync, ...): the same project, pinned
  # twice (the chart, and the image it installs), shown once here, by the
  # image (closer to the project's own registry than a Helm repo's index).
  dedupedImage = chartKey: lib.findFirst (k: norm k == norm (chartName chartKey)) null imageKeys;
  dedupedImageKeys = lib.unique (lib.filter (k: k != null) (map dedupedImage chartKeys));

  chartRow =
    chartKey:
    let
      img = dedupedImage chartKey;
    in
    {
      name = chartName chartKey;
      url =
        if img != null then
          imageLink (refOf platformImages.${img})
        else
          chartLink pins.charts.${chartKey}.repo;
    };
  imageRow = k: {
    name = k;
    url = imageLink (refOf platformImages.${k});
  };
  releaseRow = k: {
    name = k;
    url = platformReleases.${k}.tags;
  };

  platformRows =
    map chartRow chartKeys
    ++ map imageRow (lib.subtractLists dedupedImageKeys imageKeys)
    ++ map releaseRow (lib.attrNames platformReleases);

  foundationRows = lib.mapAttrsToList (name: input: {
    inherit name;
    url =
      if (input.type or null) == "github" then
        "https://github.com/${input.owner}/${input.repo}"
      else
        input.url or "";
  }) flakeInputs;

  catalogRows = lib.mapAttrsToList (name: e: {
    inherit name;
    url = e.meta.homepage;
  }) catalog;

  sorted = rows: lib.sort (a: b: a.name < b.name) rows;
  row = r: "| \`${r.name}\` | <${r.url}> |\n";
  table = rows: lib.concatMapStrings row (sorted rows);

  influenceRow = i: "| [${i.name}](${i.url}) | ${i.what} |\n";
  influencesTable = lib.concatMapStrings influenceRow (sorted influences);
in
''
  <!-- Generated from flake.lock, pins/default.nix and the catalog's own
       meta.homepage by lib/build/credits-page.nix: don't edit by hand.
       Regenerate: nix run .#fix -->
  # Credits

  The open-source projects nixlab is built on, and runs for you: generated
  from what it actually pins (flake.lock, pins/default.nix) and the App
  Catalog's own homepages.

  ## Foundations

  nixlab itself: its flake inputs.

  | Project | Repository |
  |---|---|
  ${table foundationRows}

  ## Platform

  What the platform layers (Kubernetes, GitOps, the gateway, DNS, storage,
  monitoring, backups, ...) run, not already credited below as a catalog
  app.

  | Project | Repository |
  |---|---|
  ${table platformRows}

  ## Catalog apps

  The App Catalog's own apps ([App Catalog](./catalog.md)), by their own
  homepage.

  | App | Homepage |
  |---|---|
  ${table catalogRows}

  ## Ideas and patterns

  Not dependencies: ideas nixlab's own design draws on.

  | Idea | What nixlab takes from it |
  |---|---|
  ${influencesTable}
''
