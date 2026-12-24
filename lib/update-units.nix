# Updates come one per app: everything a definition pins (its chart, the
# chart's own images, its images, its releases) is one update, and a pin
# nobody owns (or several share) is one on its own. The update tool
# (tools/update.sh) and Renovate (the groups `nix run .#fix` writes into
# renovate.json5) both group by this, so they make the same updates.
#
# index: "<kind>/<name>" -> { pins = { images; charts; releases; }; ... }
# (lib/pin-owners.nix until lib.testIndex has the same field).
{ lib }:

let
  sections = [
    "images"
    "charts"
    "releases"
  ];

  # A pin's owner, where exactly one definition owns it:
  # { images.<name> = "<kind>/<name>"; charts...; releases...; }.
  ownerOf =
    index:
    lib.genAttrs sections (
      section:
      let
        claims = lib.concatLists (
          lib.mapAttrsToList (def: d: map (pin: { inherit def pin; }) (d.pins.${section} or [ ])) index
        );
        byPin = builtins.groupBy (c: c.pin) claims;
      in
      lib.mapAttrs (_: cs: (lib.head cs).def) (
        lib.filterAttrs (_: cs: lib.length (lib.unique (map (c: c.def) cs)) == 1) byPin
      )
    );

  # What Renovate calls a pin (renovate/default.json5's regex managers):
  # an image's registry/repository (an image with a digest: Renovate reads
  # only those), a chart's name, a release's GitHub repository (<owner>/
  # <repo>, from its tags; null for one elsewhere: Renovate doesn't read it).
  imageDep =
    ref:
    let
      base = lib.head (lib.splitString "@" ref);
      parts = lib.splitString "/" base;
      last = lib.last parts;
      repo = lib.head (lib.splitString ":" last);
    in
    lib.concatStringsSep "/" (lib.init parts ++ [ repo ]);
  refOf = i: if builtins.isString i then i else i.ref or "";
  chartDep = name: c: c.chart or (lib.last (lib.splitString "/" name));
  releaseDep =
    r:
    let
      m = builtins.match "https://github\\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/?" (r.tags or "");
    in
    if m == null then null else lib.removeSuffix ".git" (lib.head m);

  # Renovate's packageRules for one update per app: a definition's pins in
  # one group ("<kind>/<name>"), its images' new tags and its releases'
  # new versions in another (they wait for you, as the update tool's
  # version:<definition> does), and every major version on its own
  # (Renovate splits majors out of a group: the update tool's
  # major:<definition>). Only pins Renovate reads.
  renovateRules =
    { decisions, index }:
    let
      owners = ownerOf index;
      images = lib.filterAttrs (
        n: i: owners.images ? ${n} && lib.hasInfix "@sha256:" (refOf i) && !lib.hasInfix "TODO" (refOf i)
      ) (decisions.images or { });
      charts = lib.filterAttrs (n: _: owners.charts ? ${n}) (decisions.charts or { });
      releases = lib.filterAttrs (n: r: owners.releases ? ${n} && releaseDep r != null) (
        decisions.releases or { }
      );
      sorted = xs: lib.unique (lib.sort lib.lessThan xs);
      rulesOf =
        def:
        let
          own = section: lib.filterAttrs (_: d: d == def) owners.${section};
          imageDeps = sorted (
            lib.mapAttrsToList (_: i: imageDep (refOf i)) (lib.intersectAttrs (own "images") images)
          );
          chartDeps = sorted (lib.mapAttrsToList chartDep (lib.intersectAttrs (own "charts") charts));
          releaseDeps = sorted (
            lib.mapAttrsToList (_: releaseDep) (lib.intersectAttrs (own "releases") releases)
          );
          slug = lib.replaceStrings [ "/" ] [ "-" ] def;
        in
        lib.optional (imageDeps ++ chartDeps ++ releaseDeps != [ ]) {
          groupName = def;
          groupSlug = slug;
          matchDepNames = sorted (imageDeps ++ chartDeps ++ releaseDeps);
        }
        ++ lib.optional (imageDeps ++ releaseDeps != [ ]) {
          groupName = "${def} new versions";
          groupSlug = "${slug}-new-versions";
          matchDatasources =
            lib.optional (imageDeps != [ ]) "docker" ++ lib.optional (releaseDeps != [ ]) "github-tags";
          matchDepNames = sorted (imageDeps ++ releaseDeps);
          matchUpdateTypes = [
            "minor"
            "patch"
          ];
        };
    in
    lib.concatMap rulesOf (lib.attrNames index);

  # Renovate never bumps the version of an image that follows its nixpkgs
  # package (followers: lib/pin-owners.nix followers): `nix run .#fix` sets
  # its tag to the package's version. Its digest for that tag still moves.
  # An image whose native package follows it (imageFollowers: follows =
  # "image") gets its new patch and minor versions merged by themselves:
  # fix computes the native package's hashes on the branch
  # (renovate-fix.yml), and the pull request merges only once every check
  # passes on that commit (ci-ok, the app's VM test among them; before
  # fix's commit, catalog-versions fails, so it can't merge early). New
  # majors still wait for you. After the groups (a later rule wins).
  followRules =
    {
      decisions,
      followers,
      imageFollowers ? [ ],
    }:
    let
      depsOf =
        names:
        lib.unique (
          lib.sort lib.lessThan (
            map (n: imageDep (refOf decisions.images.${n})) (
              lib.filter (n: lib.hasInfix "@sha256:" (refOf (decisions.images.${n} or ""))) names
            )
          )
        );
      deps = depsOf followers;
      imageDeps = depsOf imageFollowers;
    in
    lib.optional (deps != [ ]) {
      matchDepNames = deps;
      matchUpdateTypes = [
        "major"
        "minor"
        "patch"
      ];
      enabled = false;
    }
    ++ lib.optional (imageDeps != [ ]) {
      matchDepNames = imageDeps;
      matchUpdateTypes = [
        "minor"
        "patch"
      ];
      automerge = true;
    };

  # Images whose major version is pinned data, not a version to bump
  # (pins/default.nix images.<name>.major = false, lib/pins.nix: a database
  # a newer major can't read the old one's files without a migration
  # nothing automated can run, e.g. PostgreSQL): Renovate never proposes
  # that update, for any entry that pins it (catalog or platform alike, so
  # this needs no app-by-app special case), whatever else it follows. A new
  # minor or patch still can, like any other image.
  majorPinRules =
    { decisions }:
    let
      deps = lib.unique (
        lib.sort lib.lessThan (
          lib.mapAttrsToList (_: i: imageDep (refOf i)) (
            lib.filterAttrs (
              _: i: builtins.isAttrs i && !(i.major or true) && lib.hasInfix "@sha256:" (refOf i)
            ) (decisions.images or { })
          )
        )
      );
    in
    lib.optional (deps != [ ]) {
      matchDepNames = deps;
      matchUpdateTypes = [ "major" ];
      enabled = false;
    };

  # Digest-only updates (a tag's new build, usually security fixes) in one
  # pull request a week instead of one each as they're published; they
  # still merge by themselves once CI passes (the preset's automerge).
  # Last: it wins over each app's group for its digests.
  digestRules = [
    {
      groupName = "weekly digests";
      groupSlug = "weekly-digests";
      matchDatasources = [ "docker" ];
      matchUpdateTypes = [ "digest" ];
      schedule = [ "before 6am on monday" ];
    }
  ];

  # The lines renovate.json5 has between the markers (in its packageRules),
  # in its style: JSON5, one rule a block, indented four spaces.
  markers = {
    begin = "// BEGIN nixlab update groups: written by `nix run .#fix` (one update per app); don't edit";
    end = "// END nixlab update groups";
  };
  renovateBlock =
    rules:
    let
      key =
        k: v:
        "      ${k}: ${
                if builtins.isList v then
                  "[" + lib.concatMapStringsSep ", " builtins.toJSON v + "]"
                else
                  builtins.toJSON v
              },";
      order = [
        "groupName"
        "groupSlug"
        "matchDatasources"
        "matchDepNames"
        "matchUpdateTypes"
        "schedule"
        "enabled"
        "automerge"
      ];
      rule =
        r:
        "    {\n"
        + lib.concatMapStrings (k: lib.optionalString (r ? ${k}) (key k r.${k} + "\n")) order
        + "    },\n";
    in
    lib.concatMapStrings rule rules;

  # renovate.json5's text with its block (between the markers) as given;
  # null when it has no markers.
  withBlock =
    text: block:
    let
      lines = lib.splitString "\n" text;
      trimmed = l: lib.trim l;
      at = m: lib.lists.findFirstIndex (l: trimmed l == m) null lines;
      b = at markers.begin;
      e = at markers.end;
    in
    if b == null || e == null || e < b then
      null
    else
      lib.concatStringsSep "\n" (
        lib.take (b + 1) lines
        ++ lib.optional (block != "") (lib.removeSuffix "\n" block)
        ++ lib.drop e lines
      );
in
{
  inherit
    ownerOf
    imageDep
    releaseDep
    renovateRules
    followRules
    majorPinRules
    digestRules
    renovateBlock
    markers
    withBlock
    ;
}
