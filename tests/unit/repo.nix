# The repository itself: formatting, shell scripts, the Renovate preset, the
# update tool.
{
  lib,
  mkTools,
  pkgs,
  templateVars,
}:

{
  # Every Nix file is in nixfmt's style (`nix fmt` formats them).
  formatting = pkgs.runCommand "formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
    cd ${lib.cleanSource ../../.}
    find . -name '*.nix' -print0 | xargs -0 nixfmt --check
    touch $out
  '';

  # tools/nixlab.sh (nixlab without Nix installed): POSIX sh, for Linux and
  # macOS. It runs for real in CI's "portable" job.
  nixlab-sh = pkgs.runCommand "nixlab-sh" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
    shellcheck -s sh ${../../tools/nixlab.sh}
    touch $out
  '';
  # The Renovate preset (renovate/default.json5) is a valid Renovate config.
  renovate-config = pkgs.runCommand "renovate-config" { nativeBuildInputs = [ pkgs.renovate ]; } ''
    export HOME=$TMPDIR
    renovate-config-validator --strict ${../../renovate/default.json5}
    touch $out
  '';
  # nixlab's own update tool (shellchecked when built).
  update-library =
    (mkTools {
      vars = templateVars;
      mode = "library";
    }).update;
}
