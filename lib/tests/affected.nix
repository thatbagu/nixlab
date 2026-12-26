# Which definitions (lib.testIndex) a change affects: tools/check.nix
# (`nix run .#check -- affected`), and (isFullRun below) whether a pull
# request's VM matrix can be narrowed at all (.github/workflows/ci.yml's
# "changes" job). Names and paths only: nothing here reads a lab or a
# render.
{ lib }:

let
  # A changed file matches a source: the same path, or (a source ending in
  # "/") a file under that directory.
  matchesSource =
    files: source:
    if lib.hasSuffix "/" source then
      lib.any (f: lib.hasPrefix source f) files
    else
      lib.elem source files;

  # changed: { images = [...]; charts = [...]; releases = [...]; } (the pin
  # names that changed). pins: a definition's own ({ images; charts;
  # releases; }, lib.testIndex's pins). True when it owns one that changed.
  matchesPins =
    changed: pins:
    lib.any (section: lib.any (p: lib.elem p (changed.${section} or [ ])) (pins.${section} or [ ])) [
      "images"
      "charts"
      "releases"
    ];

  # A path no VM test cares about on its own: ci.yml's "changes" job
  # already keeps docs/Markdown/license-only changes off the VM matrix
  # entirely (docs/ covers the website, under docs/site/), so isFullRun
  # never has to call one of these broad either (it would otherwise,
  # being in no definition's sources). The same for changie's fragments
  # (.changes/): every pull request adds one, and only changelog-merge
  # (a quick check, which always runs) reads them.
  ignorable =
    f:
    lib.hasPrefix "docs/" f || lib.hasPrefix ".changes/" f || lib.hasSuffix ".md" f || f == "LICENSE";

  # Paths whose change can reach further than lib.testIndex's sources see:
  # the flake itself, the shared library, the test labs and helpers every
  # check is built from, and this workflow. ci.yml passes this to
  # isFullRun; nix run .#check -- affected doesn't (that's a developer's
  # own look at a change, not a safety net). pins/ isn't here: its two
  # files are narrowed by the pins they changed instead (pinFiles,
  # isFullRun below), not treated as global.
  ciGlobalSources = [
    "flake.nix"
    "flake.lock"
    "lib/"
    "tests/labs/"
    "tests/lib.nix"
    ".github/workflows/ci.yml"
  ];

  # The only two files under pins/ isFullRun places narrowly (by the pins
  # they changed, its own `pins` argument), rather than running everything
  # whenever one of them changes: pins/default.nix (the decisions) and
  # pins/lock.json (what follows from them). Anything else nixlab might
  # one day add under pins/ stays unplaced, the same safe default as any
  # other new path (isFullRun's "a file no definition's sources mention"
  # catch-all, below).
  pinFiles = [
    "pins/default.nix"
    "pins/lock.json"
  ];
in
{
  # index: lib.testIndex. files: changed repo-relative paths (git diff
  # --name-only). pins: the changed pin names, by section. -> the affected
  # definitions' names ("<kind>/<name>"), sorted.
  affected =
    {
      index,
      files,
      pins,
    }:
    lib.sort lib.lessThan (
      lib.attrNames (
        lib.filterAttrs (_: d: lib.any (matchesSource files) d.sources || matchesPins pins d.pins) index
      )
    );

  inherit ciGlobalSources;

  # Whether a change is too broad for lib.testIndex to place: it touches
  # one of globalSources, a file no definition's sources mention at all (a
  # new or shared path lib.testIndex hasn't been taught yet), or a pins/
  # file (pinFiles above) whose own changed pins (this function's `pins`
  # argument, by section: ci.yml's own copy of changed_pins, lock.json
  # only, no nix eval) isFullRun can't place narrowly either: none found
  # (pins/lock.json keys charts and releases by the same name
  # pins/default.nix and lib.testIndex's own `pins` use, but images by
  # digest, not by name - an image-only bump shows here as "no changed
  # pins", the same as any other pins/default.nix edit that isn't a plain
  # chart or release bump), or one found that no definition owns yet.
  # Either way, .github/workflows/ci.yml keeps the whole VM matrix.
  isFullRun =
    {
      index,
      files,
      pins ? null,
      globalSources ? ciGlobalSources,
    }:
    let
      relevant = lib.filter (f: !ignorable f) files;
      knownSources = lib.unique (lib.concatMap (d: d.sources) (lib.attrValues index));
      coveredBy = sources: f: lib.any (matchesSource [ f ]) sources;
      isPinFile = f: lib.elem f pinFiles;
      pinRelevant = lib.filter isPinFile relevant;
      otherRelevant = lib.filter (f: !isPinFile f) relevant;
      # Every pin any definition owns (lib.testIndex's own pins): a
      # changed pin outside this is one nothing has been taught to own
      # yet, the same "unplaced" case a file in no definition's sources
      # is.
      knownPins = lib.unique (
        lib.concatMap (d: (d.pins.images or [ ]) ++ (d.pins.charts or [ ]) ++ (d.pins.releases or [ ])) (
          lib.attrValues index
        )
      );
      changedPins =
        if pins == null then
          [ ]
        else
          (pins.images or [ ]) ++ (pins.charts or [ ]) ++ (pins.releases or [ ]);
      pinsUnsafe =
        pinRelevant != [ ] && (changedPins == [ ] || lib.any (p: !lib.elem p knownPins) changedPins);
    in
    relevant != [ ]
    && (
      lib.any (coveredBy globalSources) otherRelevant
      || lib.any (f: !coveredBy knownSources f) otherRelevant
      || pinsUnsafe
    );
}
