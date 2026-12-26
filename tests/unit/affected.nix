# Which definitions a change affects (lib/affected.nix, `nix run .#check --
# affected`): by the files it touches, against a definition's sources
# (lib.testIndex), and by the pins it changes. isFullRun: whether a pull
# request's files are too broad to narrow at all (.github/workflows/
# ci.yml's "changes" job).
{
  lib,
  expect,
  is,
}:

let
  inherit (import ../../lib/tests/affected.nix { inherit lib; })
    affected
    isFullRun
    ;

  noPins = {
    images = [ ];
    charts = [ ];
    releases = [ ];
  };
  index = {
    "catalog/jellyfin" = {
      sources = [ "catalog/jellyfin.nix" ];
      checks = [ "catalog-jellyfin" ];
      vmChecks = [ "vm-catalog-1" ];
      pins = {
        images = [ "jellyfin" ];
        charts = [ ];
        releases = [ ];
      };
    };
    "catalog/vaultwarden" = {
      sources = [ "catalog/vaultwarden.nix" ];
      checks = [ "catalog-vaultwarden" ];
      vmChecks = [ "vm-catalog-vaultwarden" ];
      pins = {
        images = [ "vaultwarden" ];
        charts = [ ];
        releases = [ ];
      };
    };
    "platform/gateway" = {
      sources = [ "modules/core/gateway/" ];
      checks = [ "gateway" ];
      vmChecks = [ "vm-gateway" ];
      pins = {
        images = [ "traefik" ];
        charts = [ "traefik/traefik" ];
        releases = [ "gateway-api" ];
      };
    };
    "platform/monitoring" = {
      sources = [ "modules/core/monitoring/" ];
      checks = [ "monitoring" ];
      vmChecks = [ "vm-monitoring" ];
      pins = noPins;
    };
  };
in
{
  affected = expect "affected" [
    (is (
      affected {
        inherit index;
        files = [ "catalog/jellyfin.nix" ];
        pins = noPins;
      } == [ "catalog/jellyfin" ]
    ) "an exact source path matches only its own definition")
    (is (
      affected {
        inherit index;
        files = [ "modules/core/gateway/routes.nix" ];
        pins = noPins;
      } == [ "platform/gateway" ]
    ) "a source ending in \"/\" matches a file anywhere under it")
    (is (
      affected {
        inherit index;
        files = [ "modules/core/gatewayed.nix" ];
        pins = noPins;
      } == [ ]
    ) "a directory source doesn't match a file that merely shares its prefix")
    (is (
      affected {
        inherit index;
        files = [ "README.md" ];
        pins = {
          images = [ "vaultwarden" ];
          charts = [ ];
          releases = [ ];
        };
      } == [ "catalog/vaultwarden" ]
    ) "a changed pin matches the definition that owns it, with no file change")
    (is (
      affected {
        inherit index;
        files = [ "README.md" ];
        pins = {
          images = [ ];
          charts = [ "traefik/traefik" ];
          releases = [ ];
        };
      } == [ "platform/gateway" ]
    ) "a changed chart matches the definition that owns it")
    (is (
      affected {
        inherit index;
        files = [ ];
        pins = noPins;
      } == [ ]
    ) "nothing changed, nothing affected")
    (is (
      affected {
        inherit index;
        files = [
          "catalog/jellyfin.nix"
          "modules/core/gateway/routes.nix"
        ];
        pins = {
          images = [ "vaultwarden" ];
          charts = [ ];
          releases = [ ];
        };
      } == [
        "catalog/jellyfin"
        "catalog/vaultwarden"
        "platform/gateway"
      ]
    ) "several changes affect several definitions, sorted")
  ];

  isFullRun = expect "isFullRun" [
    (is (
      !isFullRun {
        inherit index;
        files = [
          "docs/catalog.md"
          "README.md"
        ];
      }
    ) "a docs-only change is never a full run")
    (is (
      !isFullRun {
        inherit index;
        files = [
          "catalog/jellyfin.nix"
          ".changes/unreleased/jellyfin.yaml"
        ];
      }
    ) "a changie fragment doesn't turn a narrow change into a full run")
    (is (isFullRun {
      inherit index;
      files = [ "lib/helpers/net.nix" ];
    }) "a file no definition's sources mention runs everything")
    (is (isFullRun {
      inherit index;
      files = [ "flake.lock" ];
    }) "flake.lock runs everything, even though some definition's sources happen to mention it")
    (is (
      !(isFullRun {
        inherit index;
        files = [ "catalog/jellyfin.nix" ];
      })
    ) "a catalog entry's own file never runs everything")
    (is (
      !(isFullRun {
        inherit index;
        files = [
          "pins/default.nix"
          "pins/lock.json"
        ];
        pins = {
          images = [ ];
          charts = [ "traefik/traefik" ];
          releases = [ ];
        };
      })
    ) "a pin-only change of a pin a definition uses never runs everything")
    (is (isFullRun {
      inherit index;
      files = [
        "pins/default.nix"
        "pins/lock.json"
      ];
      pins = {
        images = [ ];
        charts = [ "someone/else" ];
        releases = [ ];
      };
    }) "a pin no definition uses runs everything")
    (is (isFullRun {
      inherit index;
      files = [
        "pins/lock.json"
        "lib/helpers/net.nix"
      ];
      pins = {
        images = [ ];
        charts = [ "traefik/traefik" ];
        releases = [ ];
      };
    }) "a pin change alongside a lib/ change runs everything")
    (is (isFullRun {
      inherit index;
      files = [ "pins/default.nix" ];
      pins = {
        images = [ ];
        charts = [ ];
        releases = [ ];
      };
    }) "pins/default.nix changed with no pin named in pins/lock.json's diff runs everything")
  ];

  # The pull request narrowing ci.yml's "changes" job does, in full:
  # isFullRun decides whether to narrow at all, affected which checks.
  mapping = expect "ci test mapping" [
    (is (
      let
        files = [ "docs/catalog.md" ];
      in
      !isFullRun { inherit index files; }
      &&
        affected {
          inherit index files;
          pins = noPins;
        } == [ ]
    ) "a docs-only change selects no VM tests")
    (is (
      let
        files = [ "catalog/jellyfin.nix" ];
      in
      !isFullRun { inherit index files; }
      &&
        affected {
          inherit index files;
          pins = noPins;
        } == [ "catalog/jellyfin" ]
    ) "a catalog entry's own file selects only its own tests")
    (is (isFullRun {
      inherit index;
      files = [ "lib/helpers/net.nix" ];
    }) "a lib/ change runs the whole VM matrix")
    (is (
      let
        files = [
          "pins/default.nix"
          "pins/lock.json"
        ];
        pins = {
          images = [ ];
          charts = [ "traefik/traefik" ];
          releases = [ ];
        };
      in
      !isFullRun { inherit index files pins; }
      && affected { inherit index files pins; } == [ "platform/gateway" ]
    ) "a pin-only change selects only the definition that owns it")
  ];
}
