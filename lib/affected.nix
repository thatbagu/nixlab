# Which definitions (lib.testIndex) a change affects: tools/dev/check.nix
# (`nix run .#check -- affected`). Names and paths only: nothing here
# reads a lab or a render.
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
}
