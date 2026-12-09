# The repository itself: formatting, no relative paths across directories,
# shell scripts, the Renovate preset, the update tool.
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

  # catalog/, lib/, modules/ and template/ don't reach into each other with
  # relative paths (`../lib/images.nix` from a module): what a file needs from
  # another directory comes in through the nixlab argument. The same top-level
  # directory is always fine; tests/ and tools/ aren't scanned. Comment lines
  # and quoted strings don't count.
  no-cross-imports = pkgs.runCommand "no-cross-imports" { } ''
    cd ${lib.cleanSource ../../.}
    # Every other current violation, one "file dir" per line. Temporary:
    # shrinks to zero: each Top #9 step deletes its lines.
    cat > $TMPDIR/allowed <<'EOF'
    catalog/signal-proxy.nix lib
    catalog/telegram-proxy.nix lib
    catalog/vaultwarden.nix lib
    lib/apps/common.nix modules
    lib/apps/default.nix modules
    lib/default.nix modules
    modules/apps/catalog.nix lib
    modules/apps/handover/app.nix lib
    modules/apps/handover/default.nix lib
    modules/core/status/native.nix lib
    modules/k8s/apps/auth.nix lib
    modules/k8s/apps/status-page.nix lib
    modules/k8s/backends/gitops/argocd/app.nix lib
    modules/k8s/backends/gitops/flux/app.nix lib
    modules/k8s/nixidy.nix lib
    modules/k8s/nixidy.nix .
    modules/k8s/overrides.nix lib
    modules/k8s/platform/core/backups.nix lib
    modules/k8s/platform/core/edge.nix lib
    modules/k8s/platform/core/gateway.nix lib
    modules/k8s/platform/core/gateway.nix pins
    modules/k8s/platform/core/longhorn.nix lib
    modules/k8s/platform/vpn/caddy.nix lib
    modules/k8s/platform/vpn/sso.nix lib
    modules/k8s/platform/vpn/wireguard.nix lib
    modules/nixos/base/auto-upgrade/default.nix lib
    modules/nixos/cluster/bootstrap.nix lib
    modules/nixos/cluster/bootstrap.nix tools
    modules/nixos/cluster/leftovers-tool.nix lib
    modules/vars/default.nix lib
    modules/vars/derived.nix lib
    modules/vars/doc.nix lib
    modules/vars/options.nix lib
    EOF
    fail=0
    while IFS=: read -r file line text; do
      [[ $text =~ ^[[:space:]]*# ]] && continue
      text=$(sed -E 's/"([^"\\]|\\.)*"//g' <<<"$text")
      for p in $(grep -oE '(\.\./)+[A-Za-z0-9._+/-]*' <<<"$text"); do
        target=$(realpath -m -s --relative-to=. "$(dirname "$file")/$p")
        dir=''${target%%/*}
        [ "$dir" = "''${file%%/*}" ] && continue
        # The assembly (lib/build) and the data reads, for good.
        case "$file:$dir" in
          lib/build/*:modules | lib/build/*:pins | lib/build/mk-flake.nix:tools) continue ;;
          lib/*:pins | lib/catalog.nix:catalog | catalog/default.nix:lib | catalog/_page.nix:lib) continue ;;        esac
        grep -qxF "$file $dir" $TMPDIR/allowed && continue
        echo "$file:$line: $p reaches $dir/: use the nixlab argument"
        fail=1
      done
    done < <(grep -rnE --include='*.nix' '\.\./' catalog lib modules template)
    [ $fail = 0 ]
    touch $out
  '';

  # tools/nixlab.sh (nixlab without Nix installed): POSIX sh, for Linux and
  # macOS. It runs for real in CI's "portable" job.
  nixlab-sh = pkgs.runCommand "nixlab-sh" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
    shellcheck -s sh ${../../tools/nixlab.sh}
    touch $out
  '';
  # The Renovate preset (renovate/default.json5) and the repo configs (with
  # their update groups: renovate-groups) are valid Renovate configs.
  renovate-config = pkgs.runCommand "renovate-config" { nativeBuildInputs = [ pkgs.renovate ]; } ''
    export HOME=$TMPDIR
    renovate-config-validator --strict ${../../renovate/default.json5}
    renovate-config-validator --strict ${../../renovate.json5}
    renovate-config-validator --strict ${../../template/renovate.json5}
    touch $out
  '';
  # nixlab's own update tool (shellchecked when built).
  update-library =
    (mkTools {
      vars = templateVars;
      mode = "library";
    }).update;
}
