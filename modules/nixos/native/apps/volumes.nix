# A native app's data kept across reboots (the root is wiped at boot): in
# /persist (nixlab.persist.directories, modules/nixos/base/impermanence),
# or (stateOn = "nas") an NFS mount from the NAS node, pulled in by the
# app's unit (not fileSystems, which VM tests replace).
#
# A plain value (not a NixOS module/import): see ./assertions.nix for why.
args@{ lib, ... }:

let
  shared = import ./common.nix args;
  inherit (shared)
    mine
    statePaths
    local
    onNas
    nasAddress
    nasPath
    composeVolumes
    unitName
    ;
in
lib.mkIf (mine != [ ]) {
  # Kept across reboots.
  nixlab.persist.directories = lib.genAttrs (lib.concatMap statePaths local) (_: { });

  # Data on the NAS: NFS mounts the app's unit pulls in (systemd units, not
  # fileSystems, which VM tests replace). They wait up to 10 minutes for
  # the NAS (e.g. both booting after a power cut), without holding up boot.
  boot.supportedFilesystems.nfs = lib.mkIf (lib.any onNas mine) true;
  # (Each state path, and a Compose app's named volumes.)
  systemd.mounts = lib.concatMap (
    a:
    lib.zipListsWith (path: mountPoint: {
      what = "${nasAddress}:${nasPath a path}";
      where = mountPoint;
      type = "nfs";
      options = "nfsvers=4.2,_netdev,retry=10";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      mountConfig.TimeoutSec = "11min";
    }) (a.state ++ lib.optionals (a.nixos == null) (composeVolumes a)) (statePaths a)
  ) (lib.filter onNas mine);

  # An app with data on the NAS starts once its mounts are there.
  systemd.services = lib.listToAttrs (
    map (
      a:
      lib.nameValuePair (unitName a) {
        unitConfig.RequiresMountsFor = statePaths a;
      }
    ) (lib.filter (a: onNas a && a.state != [ ]) mine)
  );
}
