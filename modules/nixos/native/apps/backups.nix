# Native apps' data, backed up like Kubernetes apps' volumes, into the same
# S3 target and repositories (one per volume, named after it, as its claim
# on Kubernetes), on backups.apps.schedule; restic wrappers and
# nixlab-restore-app for doing it, and undoing it, by hand.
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
    backups
    backedUp
    onCalendar
    resticService
    backupScript
    resticWrappers
    restoreApp
    ;
in
{
  config = lib.mkIf (mine != [ ]) {
    # Backed up like Kubernetes apps' volumes (backupScript), on the
    # same schedule.
    systemd.services = lib.mkIf backups (
      lib.listToAttrs (
        map (
          a:
          lib.nameValuePair "nixlab-backup-${a.name}" {
            description = "nixlab: back ${a.name} up";
            after = [ "network-online.target" ];
            wants = [ "network-online.target" ];
            path = [
              pkgs.restic
              pkgs.systemd
              pkgs.coreutils
            ];
            script = backupScript a;
            # Only what changed is uploaded (minutes); the app is
            # stopped meanwhile, so a run still going after 6 hours
            # is stopped, and the app started again (its trap).
            serviceConfig = resticService // {
              Type = "oneshot";
              TimeoutStartSec = "6h";
            };
          }
        ) backedUp
      )
    );
    systemd.timers = lib.mkIf backups (
      lib.listToAttrs (
        map (
          a:
          lib.nameValuePair "nixlab-backup-${a.name}" {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = onCalendar;
              Persistent = true;
            };
          }
        ) backedUp
      )
    );
    environment.systemPackages = lib.mkIf backups (
      resticWrappers ++ lib.optional (backedUp != [ ]) restoreApp
    );
  };
}
