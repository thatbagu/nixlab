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
  # the flake itself, the shared library, the pins (lock.json changes
  # follow from default.nix, so a pin bump is always under here too), the
  # test labs and helpers every check is built from, and this workflow.
  # ci.yml passes this to isFullRun; nix run .#check -- affected doesn't
  # (that's a developer's own look at a change, not a safety net).
  ciGlobalSources = [
    "flake.nix"
    "flake.lock"
    "lib/"
    "pins/"
    "tests/labs/"
    "tests/lib.nix"
    ".github/workflows/ci.yml"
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
  # one of globalSources, or a file no definition's sources mention at
  # all (a new or shared path lib.testIndex hasn't been taught yet).
  # Either way, .github/workflows/ci.yml keeps the whole VM matrix.
  isFullRun =
    {
      index,
      files,
      globalSources ? ciGlobalSources,
    }:
    let
      relevant = lib.filter (f: !ignorable f) files;
      knownSources = lib.unique (lib.concatMap (d: d.sources) (lib.attrValues index));
      coveredBy = sources: f: lib.any (matchesSource [ f ]) sources;
    in
    relevant != [ ]
    && (lib.any (coveredBy globalSources) relevant || lib.any (f: !coveredBy knownSources f) relevant);
}
