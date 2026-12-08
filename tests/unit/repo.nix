# The repository itself: formatting, shell scripts, the Renovate preset, the
# update tool.
{
  lib,
  mkTools,
  pkgs,
  templateVars,
}:

{
  # Every Nix file is in nixfmt's style (`nix run .#fix` or `nix fmt`
  # formats them).
  formatting = pkgs.runCommand "formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
    cd ${lib.cleanSource ../../.}
    find . -name '*.nix' -print0 | xargs -0 nixfmt --check \
      || { echo "Not in nixfmt's style (above): run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';

  # The built-in Nextcloud is gone with its special cases (Nextcloud is a
  # catalog app): nothing refers to them any more, but the way from it
  # (docs/nextcloud.md) and doctor --fix, which names the old settings to
  # rewrite them (tools/migrations.nix).
  nextcloud-removed = pkgs.runCommand "nextcloud-removed" { } ''
    cd ${lib.cleanSource ../../.}
    pattern='features\.nextcloud|namespaces\.nextcloud|nextcloudUser|restore-nextcloud-db|restoreNextcloudDb|NEXTCLOUD_SSO_SECRET|nextcloud-sso-secret|nextcloud_sso_secret|nextcloud_admin_password|nextcloud_db_password|nextcloud-db-dump|nextcloud-tls|charts\.nextcloud|apps/nextcloud\.nix|(^|[^.a-z])nextcloud\.enable'
    if grep -rnE "$pattern" modules lib tools template catalog docs README.md \
      | grep -vE '^docs/nextcloud\.md:.*built-in|^tools/migrations\.nix:'; then
      echo "the built-in Nextcloud is still referred to (above)"; exit 1
    fi
    if [ -e modules/k8s/apps/nextcloud.nix ] || grep -q "/nextcloud\"" pins/default.nix; then
      echo "the built-in Nextcloud's module or chart is still there"; exit 1
    fi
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
