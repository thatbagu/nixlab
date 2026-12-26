# nixlab import data: argument parsing, source detection (local folder,
# over SSH, a Docker named volume, restic) and its dry-run plan, from your
# machine, against fixture appsData and a fixture import contract
# (NIXLAB_IMPORT_CONTRACT/NIXLAB_IMPORT_PLAN stand in for the flake's
# legacyPackages.<system>.nixlabVersions, lib/build/versions.nix, which a
# sandboxed test can't evaluate for real: tools/data/import.nix).
{
  baseVars,
  lib,
  mkTools,
  pkgs,
  testLib,
}:

let
  data = pkgs.writeText "apps.json" (
    builtins.toJSON {
      native = {
        jellyfin = {
          name = "jellyfin";
          node = "tmaster";
          module = true;
          unit = "jellyfin.service";
        };
        nextcloud = {
          name = "nextcloud";
          node = "tmaster";
          module = true;
          unit = "phpfpm-nextcloud.service";
        };
        whoami = {
          name = "whoami";
          node = "tmaster";
          module = true;
          unit = "whoami.service";
        };
        vaultwarden = {
          name = "vaultwarden";
          node = "tmaster";
          module = true;
          unit = "vaultwarden.service";
        };
      };
      kubernetes = { };
      workloads = { };
      catalog = {
        jellyfin.volumes.config = {
          size = "10Gi";
          native = "/var/lib/jellyfin";
          kubernetes = "/config";
          subPath = {
            native = "";
            kubernetes = "";
          };
          owner = {
            native = null;
            kubernetes = null;
          };
        };
        whoami.volumes = { };
        vaultwarden.volumes.data = {
          size = "10Gi";
          native = "/var/lib/vaultwarden";
          kubernetes = "/data";
          subPath = {
            native = "";
            kubernetes = "";
          };
          owner = {
            native = null;
            kubernetes = null;
          };
        };
        nextcloud.volumes.data = {
          size = "10Gi";
          native = "/var/lib/nextcloud";
          kubernetes = "/var/www/html/data";
          subPath = {
            native = "";
            kubernetes = "";
          };
          owner = {
            native = null;
            kubernetes = null;
          };
        };
      };
    }
  );
  contract = pkgs.writeText "import-contract.json" (
    builtins.toJSON {
      jellyfin = {
        images = [
          {
            ref = "docker.io/jellyfin/jellyfin";
            paths.config = "/config";
          }
          {
            ref = "lscr.io/linuxserver/jellyfin";
            paths.config = "/data";
          }
        ];
        database = null;
        after = null;
        versionCommand = null;
      };
      nextcloud = {
        images = [
          {
            ref = "docker.io/library/nextcloud";
            paths.data = "/var/www/html/data";
          }
        ];
        database = {
          engine = "postgres";
          loadPath = {
            dumps = "/var/lib/nextcloud-dumps";
            request = "/var/lib/nextcloud-dumps/restore";
            dumpFile = "nextcloud.dump";
            native = {
              stop = [ "phpfpm-nextcloud.service" ];
              start = [ "phpfpm-nextcloud.service" ];
            };
          };
        };
        after = "occ files:scan --all";
        versionCommand = null;
      };
      whoami = {
        images = [ ];
        database = null;
        after = null;
        versionCommand = null;
      };
      # Its own image, pinned, plus the same project's own image on
      # another registry (no path override: the same layout) - the
      # pinned one is the default unconditionally, never a "laid out
      # like more than one" refusal (the bug #568 found: real catalog
      # entries like Vaultwarden's own shape it this way).
      vaultwarden = {
        images = [
          {
            ref = "docker.io/vaultwarden/server";
            paths.data = "/data";
          }
          {
            ref = "ghcr.io/dani-garcia/vaultwarden";
            paths.data = "/data";
          }
        ];
        database = {
          engine = "sqlite";
          loadPath = null;
        };
        after = null;
        versionCommand = null;
        pinned = true;
      };
    }
  );
  plan = pkgs.writeText "import-plan.json" (builtins.toJSON { });
  inherit
    (mkTools {
      vars = lib.recursiveUpdate baseVars { nodes.tmaster.address = "192.168.1.10"; };
    })
    import
    ;
  fakeDocker = pkgs.writeShellScriptBin "docker" ''
    { printf 'docker'; printf ' [%s]' "$@"; echo; } >> "$HOME/node.log"
    # "docker run --rm -v <vol>:/nixlab-import-src:ro -v <dst>:/nixlab-import-dst alpine sh -c '...'"
    dst=""
    for a in "$@"; do
      case "$a" in
        *:/nixlab-import-dst) dst=''${a%:/nixlab-import-dst} ;;
      esac
    done
    if [ -n "$dst" ]; then
      mkdir -p "$dst/config"
      echo "docker-volume-marker" > "$dst/config/marker"
    fi
  '';
in
testLib.withFishLogin [ ] {
  tool-import-run = testLib.mkSandboxTest {
    name = "import-run";
    runtimeInputs = [
      import
      fakeDocker
    ];
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      export NIXLAB_APPS_DATA=${data} NIXLAB_IMPORT_CONTRACT=${contract} NIXLAB_IMPORT_PLAN=${plan}
      mkdir -p src/config
      echo "a-real-config-file" > src/config/marker
      mkdir -p srcLS/data
      echo "a-real-config-file" > srcLS/data/marker
      mkdir -p src2/var/www/html/data
      echo "a-real-data-file" > src2/var/www/html/data/marker
      mkdir -p srcVW/data
      echo "a-real-vault-file" > srcVW/data/marker
    '';
    steps = [
      {
        desc = "no args: usage, exit 2";
        succeed = ''
          status=0; nixlab-import >out 2>&1 || status=$?
          [ "$status" = 2 ]
          grep -qF usage: out
        '';
      }
      {
        desc = "not \"data\": usage, exit 2";
        succeed = ''
          status=0; nixlab-import compose foo bar >out 2>&1 || status=$?
          [ "$status" = 2 ]
          grep -qF usage: out
        '';
      }
      {
        desc = "an app nixlab doesn't know: exit 2, named";
        succeed = ''
          status=0; nixlab-import data nosuchapp ./src >out 2>&1 || status=$?
          [ "$status" = 2 ]
          grep -qF 'No app named "nosuchapp"' out
        '';
      }
      {
        desc = "restic without --restic-repo: refused, says why";
        succeed = ''
          status=0; nixlab-import data jellyfin restic >out 2>&1 || status=$?
          [ "$status" = 1 ]
          grep -qF -- '--restic-repo' out
        '';
      }
      {
        desc = "--restic-repo without source restic: refused";
        succeed = ''
          status=0; nixlab-import data jellyfin ./src --restic-repo /x >out 2>&1 || status=$?
          [ "$status" = 1 ]
          grep -qF 'only for source "restic"' out
        '';
      }
      {
        desc = "--image not recognized: refused, candidates listed";
        succeed = ''
          status=0; nixlab-import data jellyfin ./src --image nosuch/image >out 2>&1 || status=$?
          [ "$status" = 1 ]
          grep -qF "docker.io/jellyfin/jellyfin" out
          grep -qF "lscr.io/linuxserver/jellyfin" out
        '';
      }
      {
        desc = "an app with no import images at all: refused";
        succeed = ''
          status=0; nixlab-import data whoami ./src >out 2>&1 || status=$?
          [ "$status" = 1 ]
          grep -qF "no import images" out
        '';
      }
      {
        desc = "--db-dump on an app with no database: refused";
        succeed = ''
          status=0; nixlab-import data jellyfin ./src --db-dump ./dump.sql >out 2>&1 || status=$?
          [ "$status" = 1 ]
          grep -qF "no database of its own" out
        '';
      }
      {
        desc = "dry run (local folder, one recognized image): the volume, its size, no changes";
        succeed = ''
          nixlab-import data jellyfin ./src >out 2>&1 || { cat out; exit 1; }
          grep -qF "dry run" out
          grep -qF "config" out
          grep -qF "/var/lib/jellyfin" out
          grep -qF "owner kept" out
          grep -qF "No database" out
          [ ! -e /var/lib/jellyfin ]
        '';
      }
      {
        desc = "dry run with --image: picks that one";
        succeed = ''
          nixlab-import data jellyfin ./srcLS --image lscr.io/linuxserver/jellyfin >out 2>&1 || { cat out; exit 1; }
          grep -qF "lscr.io/linuxserver/jellyfin" out
        '';
      }
      {
        desc = "its own pinned image, plus the same layout on another registry: the pin wins, never \"more than one\"";
        succeed = ''
          nixlab-import data vaultwarden ./srcVW >out 2>&1 || { cat out; exit 1; }
          grep -qF "dry run" out
          grep -qF "docker.io/vaultwarden/server" out
          ! grep -qF "more than one" out
        '';
      }
      {
        desc = "dry run on a Docker named volume: read through docker, not copied anywhere real";
        succeed = ''
          : > "$HOME/node.log"
          nixlab-import data jellyfin docker:jellyfin_config >out 2>&1 || { cat out; exit 1; }
          grep -qF "docker" "$HOME/node.log"
          grep -qF "config" out
          [ ! -e /var/lib/jellyfin ]
        '';
      }
      {
        desc = "nextcloud (postgres, no --db-dump): files only, says so, its after hook";
        succeed = ''
          nixlab-import data nextcloud ./src2 >out 2>&1 || { cat out; exit 1; }
          grep -qF "postgres" out
          grep -qF "no --db-dump was given" out
          grep -qF "occ files:scan --all" out
        '';
      }
      {
        desc = "nextcloud with --db-dump (dry run): names the exact file its load path expects (meta.dbRestore.dumpFile), not a name derived from --db-dump's own file";
        succeed = ''
          echo fake-dump > ./mydump.whatever
          nixlab-import data nextcloud ./src2 --db-dump ./mydump.whatever >out 2>&1 || { cat out; exit 1; }
          grep -qF "postgres" out
          grep -qF "/var/lib/nextcloud-dumps/nextcloud.dump" out
          ! grep -qF "nextcloud-dumps/mydump.whatever" out
        '';
      }
    ];
  };
}
