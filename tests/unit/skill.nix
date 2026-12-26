# The nixlab Agent Skill (skills/nixlab/), shipped for a coding agent
# working on a lab repo (§0g part 2; part 1: template/AGENTS.md,
# tests/unit/template.nix). Same checks as that test, generalized over
# every file in the skill rather than one:
#   - every `nixlab <command>` it names is real (tools/default.nix
#     cliCommands), so it can't rot.
#   - every https://nixlab.sh/docs/<page>.md link it gives resolves to a
#     docs page that actually exists (the site mirrors every docs/<page>.md
#     next to its built HTML: tools/ci/build-site.sh), so a link can't rot
#     either.
{
  lib,
  pkgs,
  tools,
}:

{
  skill-files-exist = pkgs.runCommand "skill-files-exist" { } ''
    test -f ${../../skills/nixlab/SKILL.md}
    test -d ${../../skills/nixlab/recipes}
    grep -q '^name: nixlab$' ${../../skills/nixlab/SKILL.md}
    grep -q '^description:' ${../../skills/nixlab/SKILL.md}
    touch $out
  '';

  skill-commands-exist =
    let
      commandNames = pkgs.writeText "nixlab-command-names" (
        lib.concatMapStringsSep "\n" (c: c.name) tools.nixlab.commands
      );
    in
    pkgs.runCommand "skill-commands-exist" { } ''
      grep -rohE '`nixlab [a-z][a-z-]*' ${../../skills/nixlab} \
        | sed 's/^`//' | awk '{print $2}' | sort -u > mentioned
      sort -u ${commandNames} > known
      unknown=$(comm -23 mentioned known)
      if [ -n "$unknown" ]; then
        echo "The nixlab skill names commands that don't exist (tools/default.nix cliCommands):"
        echo "$unknown"
        exit 1
      fi
      touch $out
    '';

  skill-docs-links-resolve = pkgs.runCommand "skill-docs-links-resolve" { } ''
    docs=${../../docs}
    grep -rohE 'nixlab\.sh/docs/[A-Za-z0-9/_-]+\.md' ${../../skills/nixlab} \
      | sed 's#^nixlab\.sh/docs/##' | sort -u > linked
    missing=""
    while read -r page; do
      [ -n "$page" ] || continue
      if [ ! -f "$docs/$page" ]; then
        missing="$missing $page"
      fi
    done < linked
    if [ -n "$missing" ]; then
      echo "The nixlab skill links to docs pages that don't exist:$missing"
      exit 1
    fi
    touch $out
  '';
}
