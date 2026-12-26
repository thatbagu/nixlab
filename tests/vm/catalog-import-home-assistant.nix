# The catalog import contract, for Home Assistant (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own /config,
# imported into its native volume, then Home Assistant started on it -
# docker.io/homeassistant/home-assistant (catalog/home-assistant.nix's own
# alternative) is the project's own, older Docker Hub name for the same
# image: the same layout, needing no path override.
{
  lib,
  pkgs,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
}:
(import ../generate/catalog-import.nix {
  inherit
    lib
    pkgs
    mkVmLab
    mkVmTest
    vmNode
    nativeSingle
    soloMaster
    ;
})
  {
    name = "home-assistant";
    volume = "var-lib-hass";
    # Its own instance id, generated at its first start (home-assistant/
    # core's instance_id helper): unique to this install, unlike a plain
    # file any fresh one would also have.
    marker = ".storage/core.uuid";
    # Its own storage directory, carried along whole, not just the one
    # file the marker hashes.
    check = { native, ... }: "[ -d ${native}/.storage ]";
  }
