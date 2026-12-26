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

  # changie turns a fragment's body into ONE bullet ("- {{.Body}}"), so a
  # nested list inside a body must be indented: a "- " item at the body's
  # own column 0 would end that bullet and start a new top-level one (it
  # happened in v0.40.0's and v0.41.0's notes). The body block itself is
  # indented two spaces in the YAML, so a nested item needs four.
  changelog-fragment-nesting = testLib.markWholeTree (
    pkgs.runCommand "changelog-fragment-nesting" { } ''
      bad=$(for f in ${../../.changes/unreleased}/*.yaml; do
        [ -e "$f" ] || continue
        awk -v f="$(basename "$f")" '/^body: \|-/{b=1;next} b && /^  - /{print f": line "NR": "$0}' "$f"
      done)
      if [ -n "$bad" ]; then
        echo "These fragments have a list item at their body's column 0: indent it by two more spaces (four in the YAML) so it nests under the fragment's own bullet:"
        echo "$bad"
        exit 1
      fi
      touch $out
    ''
  );
}
