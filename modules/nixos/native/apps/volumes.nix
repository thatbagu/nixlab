# A native app's data kept across reboots (the root is wiped at boot): in
# /persist (environment.persistence), or (stateOn = "nas") an NFS mount from
# the NAS node, pulled in by the app's unit (not fileSystems, which VM tests
# replace).
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  shared = import ./common.nix {
    inherit
      lib
      nixlab
      config
      pkgs
      hostname
      nixidyEnv
      userVars
      derived
      secretsDir
      ;
  };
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
{
  config = lib.mkIf (mine != [ ]) {
    # Kept across reboots.
    environment.persistence."/persist".directories = lib.concatMap statePaths local;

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
  };
}
