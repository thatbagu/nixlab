# The repository itself: formatting, no relative paths across directories,
# shell scripts, the Renovate preset, the update tool.
{
  lib,
  mkTools,
  pkgs,
  templateVars,
  testLib,
}:

{
  # Every Nix file is in nixfmt's style (`nix run .#fix` or `nix fmt`
  # formats them).
  formatting = testLib.markWholeTree (
    pkgs.runCommand "formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
      cd ${lib.cleanSource ../../.}
      find . -name '*.nix' -print0 | xargs -0 nixfmt --check \
        || { echo "Not in nixfmt's style (above): run \`nix run .#fix\`"; exit 1; }
      touch $out
    ''
  );

  # The built-in Nextcloud is gone with its special cases (Nextcloud is a
  # catalog app): nothing refers to them any more, but the way from it
  # (docs/nextcloud.md) and doctor --fix, which names the old settings to
  # rewrite them (tools/data/migrations.nix).
  nextcloud-removed = testLib.markWholeTree (
    pkgs.runCommand "nextcloud-removed" { } ''
      cd ${lib.cleanSource ../../.}
      pattern='features\.nextcloud|namespaces\.nextcloud|nextcloudUser|restore-nextcloud-db|restoreNextcloudDb|NEXTCLOUD_SSO_SECRET|nextcloud-sso-secret|nextcloud_sso_secret|nextcloud_admin_password|nextcloud_db_password|nextcloud-db-dump|nextcloud-tls|charts\.nextcloud|apps/nextcloud\.nix|(^|[^.a-z])nextcloud\.enable'
      if grep -rnE "$pattern" modules lib tools template catalog docs README.md \
        | grep -vE '^docs/nextcloud\.md:.*built-in|^tools/data/migrations\.nix:'; then
        echo "the built-in Nextcloud is still referred to (above)"; exit 1
      fi
      if [ -e modules/k8s/apps/nextcloud.nix ]; then
        echo "the built-in Nextcloud's module is still there"; exit 1
      fi
      touch $out
    ''
  );

  # catalog/, lib/, modules/ and template/ don't reach into each other with
  # relative paths (`../lib/images.nix` from a module): what a file needs from
  # another directory comes in through the nixlab argument. The same top-level
  # directory is always fine; tests/ and tools/ aren't scanned. Comment lines
  # and quoted strings don't count.
  no-cross-imports = testLib.markWholeTree (
    pkgs.runCommand "no-cross-imports" { } ''
      cd ${lib.cleanSource ../../.}
      # Every other current violation, one "file dir" per line. Temporary:
      # shrinks to zero: each Top #9 step deletes its lines.
      cat > $TMPDIR/allowed <<'EOF'
      modules/apps/catalog.nix lib
      modules/k8s/apps/status-page.nix lib
      modules/k8s/backends/gitops/argocd/app.nix lib
      modules/k8s/backends/gitops/flux/app.nix lib
      modules/k8s/nixidy.nix .
      modules/k8s/nixidy.nix lib
      modules/k8s/overrides.nix lib
      modules/k8s/platform/core/backups.nix lib
      modules/nixos/base/node.nix lib
      modules/nixos/cluster/bootstrap/packages.nix tools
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
            lib/*:pins | lib/catalog/catalog.nix:catalog | catalog/default.nix:lib | catalog/_page.nix:lib | catalog/_apps-page.nix:lib) continue ;;        esac
          grep -qxF "$file $dir" $TMPDIR/allowed && continue
          echo "$file:$line: $p reaches $dir/: use the nixlab argument"
          fail=1
        done
      done < <(grep -rnE --include='*.nix' '\.\./' catalog lib modules template)
      [ $fail = 0 ]
      touch $out
    ''
  );

  # Every in-cluster Service's URL or bare DNS name is built with
  # lib/network/net.nix's serviceUrl/serviceHost (refactor/service-url-
  # helper): no other .nix file hand-assembles one with "svc.cluster.local"
  # itself, outside a comment. Three exceptions, none a URL this file
  # builds: an option's own example text (modules/vars/options.nix,
  # edge.tcp: what a user would type, not nixlab's), and catalog/
  # nextcloud.nix's and catalog/immich.nix's own dbHost/DB_HOSTNAME (a
  # catalog entry's pure data, evaluated before nixlab exists, like
  # contract.nix's `forwardAuth`/`externalDns`; unlike those,
  # `kubernetes = app: ...` is every catalog entry's own shared interface,
  # not this one's to add a second argument to).
  no-hand-built-service-urls = testLib.markWholeTree (
    pkgs.runCommand "no-hand-built-service-urls" { } ''
      cd ${lib.cleanSource ../../.}
      cat > $TMPDIR/allowed <<'EOF'
      modules/vars/options.nix
      catalog/nextcloud.nix
      catalog/immich.nix
      EOF
      fail=0
      while IFS=: read -r file line text; do
        [ "$file" = "lib/network/net.nix" ] && continue
        # This check's own file: its message and pattern below say the
        # substring, which isn't the hand-built address it's checking for.
        [ "$file" = "tests/unit/repo.nix" ] && continue
        [[ $text =~ ^[[:space:]]*# ]] && continue
        grep -qxF "$file" $TMPDIR/allowed && continue
        echo "$file:$line: svc.cluster.local, hand-built: use lib/network/net.nix's serviceUrl or serviceHost"
        fail=1
      done < <(grep -rnE --include='*.nix' 'svc\.cluster\.local' modules lib catalog tests tools)
      [ $fail = 0 ]
      touch $out
    ''
  );

  # environment.persistence is written in one place only
  # (modules/nixos/base/impermanence, step C2-style: nixlab.persist.
  # directories/files, keyed by path, rendered sorted there): every other
  # module (and catalog/'s native sides, through modules/nixos/native/apps/
  # volumes.nix) sets nixlab.persist.directories/files instead, so moving
  # one between files never reorders that rendered list (and the
  # derivations that read it). Comment lines are exempt (mentioning it in
  # prose, e.g. explaining where a path ends up, isn't writing it).
  persistence-keyed = testLib.markWholeTree (
    pkgs.runCommand "persistence-keyed" { } ''
      cd ${lib.cleanSource ../../.}
      renderer='modules/nixos/base/impermanence/default.nix'
      fail=0
      while IFS=: read -r file line text; do
        [ "$file" = "$renderer" ] && continue
        [[ $text =~ ^[[:space:]]*# ]] && continue
        echo "$file:$line: writes environment.persistence directly: use nixlab.persist.directories/files ($renderer renders it, sorted by path, in one place)"
        fail=1
      done < <(grep -rnE --include='*.nix' 'environment\.persistence' modules lib catalog)
      [ $fail = 0 ]
      touch $out
    ''
  );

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
