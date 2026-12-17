# The runtime switch's node side (modules/apps/handover): for an app
# running here, its takeover before it starts; for an app now on Kubernetes
# whose native side is here (its node, or the NAS node), its retire step,
# while its data is still here. Not gated on this node having any native
# apps of its own: a NAS node can hold a retiree's data with none.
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
    handovers
    takeovers
    retirees
    h
    resticService
    convertPackages
    handoverPath
    handoverScript
    retireDir
    takeoverOwner
    statePaths
    unitOf
    dataDir
    persisted
    ;
in
{
  config = {
    # An app handed over to this node: its takeover before it starts
    # (and, on a conflict, instead of it). It may wait up to 30 minutes
    # for the other side, and the app with it.
    systemd.services =
      lib.listToAttrs (
        map (
          a:
          let
            e = handovers.${a.name};
          in
          lib.nameValuePair "nixlab-handover-${a.name}" {
            description = "nixlab: take ${a.name}'s data over from Kubernetes, if it's handed over";
            after = [ "network-online.target" ];
            wants = [ "network-online.target" ];
            before = [ (unitOf a) ];
            requiredBy = [ (unitOf a) ];
            unitConfig.RequiresMountsFor = statePaths a;
            path = [
              pkgs.restic
              pkgs.coreutils
            ]
            ++ convertPackages e;
            # Never given up on: a run that fails (S3 down) or holds (its
            # data not here yet after 30 minutes: exit 4) is tried again,
            # 1 minute later, then less often (up to 15 minutes); not a
            # conflict (exit 3: yours to resolve). The one that works
            # starts the app, whose own start failed with it.
            unitConfig.StartLimitIntervalSec = 0;
            serviceConfig = resticService // {
              Type = "oneshot";
              RemainAfterExit = true;
              TimeoutStartSec = "${toString (h.waitSeconds / 60 + 10)}min";
              Restart = "on-failure";
              RestartSec = "1min";
              RestartSteps = 4;
              RestartMaxDelaySec = "15min";
              RestartPreventExitStatus = 3;
              ExecStartPost = toString (
                pkgs.writeShellScript "nixlab-handover-${a.name}-start" ''
                  retry=/run/nixlab/handover/${a.name}.takeover.retry
                  if [ -e "$retry" ]; then
                    rm -f "$retry"
                    ${pkgs.systemd}/bin/systemctl start --no-block ${lib.escapeShellArg (unitOf a)}
                  fi
                ''
              );
            };
            script = handoverScript {
              role = "takeover";
              holdExit = true;
              app = a.name;
              inherit (e) marker oldRepo keepOldData;
              load = if e.convert == null then "" else e.convert.load;
              paths = map (
                p:
                handoverPath e (path: if a.nixos == null then dataDir a path else persisted a path) p
                // {
                  owner = if p.owner.native != null then p.owner.native else takeoverOwner a p.native;
                }
              ) e.paths;
            };
          }
        ) takeovers
      )
      # An app now on Kubernetes whose data is here: its retire step, at
      # once and every 15 minutes (it only acts while the data is here
      # and not handed over yet; with keepOldData = false, it deletes it
      # once taken).
      // lib.listToAttrs (
        map (
          e:
          lib.nameValuePair "nixlab-handover-retire-${e.name}" {
            description = "nixlab: hand ${e.name}'s data over to Kubernetes, while it's here";
            after = [ "network-online.target" ];
            wants = [ "network-online.target" ];
            wantedBy = [ "multi-user.target" ];
            path = [
              pkgs.restic
              pkgs.coreutils
            ]
            ++ convertPackages e;
            # A failed run is tried again, 30 seconds later, then less
            # often (up to 10 minutes), 5 times an hour at most; the timer
            # starts it again after that (nixlab_handover_failed meanwhile:
            # NixlabHandoverStuck).
            unitConfig = {
              StartLimitIntervalSec = "1h";
              StartLimitBurst = 5;
            };
            serviceConfig = resticService // {
              Type = "oneshot";
              Restart = "on-failure";
              RestartSec = "30s";
              RestartSteps = 5;
              RestartMaxDelaySec = "10min";
            };
            script = handoverScript {
              role = "retire";
              app = e.name;
              inherit (e) marker keepOldData;
              dump = if e.convert == null then "" else e.convert.dump;
              paths = map (handoverPath e (retireDir e)) e.paths;
            };
          }
        ) retirees
      );
    systemd.timers = lib.listToAttrs (
      map (
        e:
        lib.nameValuePair "nixlab-handover-retire-${e.name}" {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "2min";
            OnUnitActiveSec = "15min";
          };
        }
      ) retirees
    );
  };
}
