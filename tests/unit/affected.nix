# Which definitions a change affects (lib/affected.nix, `nix run .#check --
# affected`): by the files it touches, against a definition's sources
# (lib.testIndex), and by the pins it changes.
{
  lib,
  expect,
  is,
}:

let
  inherit (import ../../lib/tests/affected.nix { inherit lib; }) affected;

  noPins = {
    images = [ ];
    charts = [ ];
    releases = [ ];
  };
  index = {
    "catalog/jellyfin" = {
      sources = [ "catalog/jellyfin.nix" ];
      pins = {
        images = [ "jellyfin" ];
        charts = [ ];
        releases = [ ];
      };
    };
    "catalog/vaultwarden" = {
      sources = [ "catalog/vaultwarden.nix" ];
      pins = {
        images = [ "vaultwarden" ];
        charts = [ ];
        releases = [ ];
      };
    };
    "platform/gateway" = {
      sources = [ "modules/core/gateway/" ];
      pins = {
        images = [ "traefik" ];
        charts = [ "traefik/traefik" ];
        releases = [ "gateway-api" ];
      };
    };
    "platform/monitoring" = {
      sources = [ "modules/core/monitoring/" ];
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
}
