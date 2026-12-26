# CHANGELOG.md's tooling (changie, .changie.yaml, .changes/): a pull
# request adds a fragment to .changes/unreleased/ instead of hand-editing
# CHANGELOG.md; the release workflow turns them into a version with
# `changie batch` and `changie merge`.
{ pkgs, testLib }:

{
  # `changie merge` (.changie.yaml and .changes/, as committed) regenerates
  # CHANGELOG.md byte for byte: a fragment never drifts from the file it's
  # meant to produce, and CHANGELOG.md's whole history (imported once into
  # .changes/v0.39.0.md) stays reproducible too. CHANGELOG.md is otherwise
  # never hand-edited (its title and Upgrading notes are a fragment's body,
  # like everything else). Marked whole-tree for drv-proof: every pull
  # request's own fragment changes its input, so a pure move can't keep its
  # drvPath either.
  changelog-merge = testLib.markWholeTree (
    pkgs.runCommand "changelog-merge" { nativeBuildInputs = [ pkgs.changie ]; } ''
      work="$TMPDIR/work"
      mkdir -p "$work"
      cp ${../../.changie.yaml} "$work/.changie.yaml"
      cp -r ${../../.changes} "$work/.changes"
      chmod -R u+w "$work"
      ( cd "$work" && changie merge )
      diff -u ${../../CHANGELOG.md} "$work/CHANGELOG.md" \
        || { echo "CHANGELOG.md doesn't match \`changie merge\`'s output (above): run \`changie merge\` and commit the result, or (more likely) add the missing fragment to .changes/unreleased/."; exit 1; }
      touch $out
    ''
  );
}
