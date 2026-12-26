# The runtime switch's node side (modules/apps/handover): for an app
# running here, its takeover before it starts; for an app now on Kubernetes
# whose native side is here (its node, or the NAS node), its retire step,
# while its data is still here. Not gated on this node having any native
# apps of its own: a NAS node can hold a retiree's data with none.
#
# A plain value (not a NixOS module/import): see ./assertions.nix for why.
args@{
  lib,
  pkgs,
  hostname,
  ...
}:

let
  shared = import ./common.nix args;
  # An app's volumes here, as its takeover (and its hooks) has them.
  takeoverPaths =
    a: e:
    map (
      p:
      handoverPath e (path: if a.nixos == null then dataDir a path else persisted a path) p
      // {
        owner = if p.owner.native != null then p.owner.native else takeoverOwner a p.native;
      }
    ) e.paths;
  inherit (shared)
    handovers
    takeovers
    retirees
    h
    resticService
    convertPackages
    nativeHooksOf
    handoverPath
    handoverScript
    retireDir
    takeoverOwner
    statePaths
    unitOf
    handoverUnitsOf
    dataDir
    persisted
    ;
in
{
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
          # Every unit that owns one of its state paths, not only its
          # main one (handoverUnitsOf): so a second unit (e.g. a
          # database's own setup) can't initialise a volume before this
          # has classified it, which it would then wrongly see as data of
          # its own (modules/apps/handover script.nix classify, CONFLICT).
          before = handoverUnitsOf a;
          requiredBy = handoverUnitsOf a;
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
            load =
              if e.convert == null then
                ""
              else
                (h.convertFor e.convert (h.pairOn "native" false e.kubeForm)).load;
            paths = takeoverPaths a e;
            hooks = nativeHooksOf e;
            inherit (e) kubeForm;
            # Its own place (modules/apps/handover script.nix): this node,
            # or "nas" - more than one place can be "native" now (moving an
            # app between native nodes), so marker checks need their own.
            place = if e.stateOn == "nas" then "nas" else hostname;
          };
        }
      ) takeovers
    )
    # Its takeover.after hook, once a takeover left it pending: after the
    # app's unit starts (each time; nothing pending, nothing to do), as
    # root, tried again like the takeover (nixlab_handover_failed
    # meanwhile: NixlabHandoverStuck).
    // lib.listToAttrs (
      map (
        a:
        let
          e = handovers.${a.name};
        in
        lib.nameValuePair "nixlab-handover-after-${a.name}" {
          description = "nixlab: ${a.name}'s takeover.after hook, after a takeover";
          after = [ (unitOf a) ];
          wantedBy = [ (unitOf a) ];
          unitConfig = {
            RequiresMountsFor = statePaths a;
            StartLimitIntervalSec = 0;
          };
          path = [ pkgs.coreutils ] ++ convertPackages e;
          serviceConfig = {
            Type = "oneshot";
            Restart = "on-failure";
            RestartSec = "1min";
            RestartSteps = 4;
            RestartMaxDelaySec = "15min";
          };
          script = handoverScript {
            role = "hook";
            hookPoint = "takeover_after";
            app = a.name;
            inherit (e) marker oldRepo keepOldData;
            paths = takeoverPaths a e;
            hooks = nativeHooksOf e;
            inherit (e) kubeForm;
          };
        }
      ) (lib.filter (a: nativeHooksOf handovers.${a.name} ? takeover_after) takeovers)
    )
    # Its retire.running hook, while it's still native (a companion of the
    # app's own unit, present for as long as this generation runs it): its
    # ExecStop runs the hook, and systemd stops units in the reverse of
    # their start order, so ordering this one After= the app's unit means
    # it stops BEFORE the app's unit does (not after, as a unit ordered
    # Before= it would: man systemd.unit, "Before=/After="). PartOf= ties
    # its own stop to the app's, and wantedBy= to the app's start.
    #
    # It runs on every stop of the app's unit while this companion exists:
    # a genuine runtime switch (the next generation drops this app from
    # `mine`, so switch-to-configuration stops both as obsolete, this one
    # first), but also a plain restart or reboot. Nothing here can tell
    # those apart before the new generation is in place (switch-to-
    # configuration stops units using the OLD generation's loaded units,
    # which know nothing of what the new one will be), so the hook must be
    # idempotent like the others, and a catalog entry that cares (e.g. only
    # acting with a handover actually pending) reads its own state to tell.
    // lib.listToAttrs (
      map (
        a:
        let
          e = handovers.${a.name};
        in
        lib.nameValuePair "nixlab-handover-running-${a.name}" {
          description = "nixlab: ${a.name}'s retire.running hook, while it's still up here";
          wantedBy = [ (unitOf a) ];
          partOf = [ (unitOf a) ];
          after = [ (unitOf a) ];
          unitConfig.RequiresMountsFor = statePaths a;
          path = [ pkgs.coreutils ] ++ convertPackages e;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.coreutils}/bin/true";
            # One chance, as the app stops: nothing left running to retry
            # it against once it's gone (unlike the periodic retire step,
            # NixlabHandoverStuck still fires from the same
            # nixlab_handover_failed metric).
            TimeoutStopSec = "2min";
            ExecStop = toString (
              pkgs.writeShellScript "nixlab-handover-running-${a.name}-stop" (handoverScript {
                role = "hook";
                hookPoint = "retire_running";
                app = a.name;
                inherit (e) marker oldRepo keepOldData;
                paths = takeoverPaths a e;
                hooks = nativeHooksOf e;
                inherit (e) kubeForm;
              })
            );
          };
        }
      ) (lib.filter (a: nativeHooksOf handovers.${a.name} ? retire_running) takeovers)
    )
    # An app now placed elsewhere whose data is here: its retire step, at
    # once and every 15 minutes (it only acts while the data is here and
    # not handed over yet; with keepOldData = false, it deletes it once
    # taken) - to Kubernetes (e.runtime == "kubernetes"), or to another
    # native node (e.handTo, a move: modules/nixos/native/apps common.nix).
    // lib.listToAttrs (
      map (
        e:
        lib.nameValuePair "nixlab-handover-retire-${e.name}" {
          description = "nixlab: hand ${e.name}'s data over to ${e.handTo}, while it's here";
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
          script = handoverScript (
            {
              role = "retire";
              app = e.name;
              inherit (e) marker keepOldData;
              # Never for a native move (e.runtime == "native"): the same
              # form on both ends, nothing to convert.
              dump =
                if e.runtime != "kubernetes" || e.convert == null then
                  ""
                else
                  (h.convertFor e.convert (h.pairOn "native" true e.kubeForm)).dump;
              # Never a conversion's own exclusions for a native move
              # either (handoverPath's are on the way to Kubernetes: its
              # own form both ends, nothing here to convert; dropping an
              # excluded path from the snapshot, with no dump of it going
              # along, would lose it for good).
              paths = map (
                p:
                let
                  hp = handoverPath e (retireDir e) p;
                in
                if e.runtime == "kubernetes" then hp else hp // { exclude = p.exclude; }
              ) e.paths;
              hooks = nativeHooksOf e;
              inherit (e) kubeForm;
            }
            # A move between native nodes needs its own place (place,
            # handTo: modules/apps/handover script.nix), to tell two
            # native nodes apart; the switch to Kubernetes keeps the
            # default ("native", unchanged).
            // lib.optionalAttrs (e.runtime == "native") {
              place = if e.stateOn == "nas" then "nas" else hostname;
              inherit (e) handTo;
            }
          );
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
}
