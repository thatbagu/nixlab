# A NixOS app as a container image: every systemd service its module adds
# (and the system starts), run by a small generated supervisor in one
# container. Each unit runs as it would natively: the same package, version
# and generated config, as its own user, after the units it's ordered after,
# with its setup steps (oneshots), its timers (as loops at their interval) and
# its credentials. Used for the catalog's apps on Kubernetes (catalog.nix).
#
# One container, not one per unit: the units' scripts expect one system
# (`systemctl is-active`, readiness over sd_notify, a setup that runs after
# its database is up), and a unit that stops restarts the whole app, as a
# pod would. What a container can't do, the translation refuses (problems).
{ lib }:

rec {
  # The name of an app's image (its tag: catalog.nix tagOf).
  repository = name: "docker.io/nixlab-catalog/${name}";

  # The unit settings the translation applies (the others are listed in
  # notEnforced, or ignored).
  applied = [
    "Type"
    "ExecCondition"
    "ExecStart"
    "ExecStartPre"
    "ExecStartPost"
    "User"
    "Group"
    "DynamicUser"
    "UMask"
    "WorkingDirectory"
    "Environment"
    "EnvironmentFile"
    "LoadCredential"
    "SetCredential"
    "StateDirectory"
    "StateDirectoryMode"
    "CacheDirectory"
    "CacheDirectoryMode"
    "LogsDirectory"
    "LogsDirectoryMode"
    "RuntimeDirectory"
    "RuntimeDirectoryMode"
    "ConfigurationDirectory"
    "ConfigurationDirectoryMode"
    "Restart"
    "RemainAfterExit"
    "TimeoutSec"
    "TimeoutStartSec"
    "PIDFile"
    "PermissionsStartOnly"
    "AmbientCapabilities"
  ];

  # What changes on Kubernetes: unit settings the container doesn't enforce
  # per unit, and what holds instead (docs/catalog.md, catalog/page.nix).
  # A unit's unitConfig Condition*/Assert* are listed as "Condition*".
  notEnforced = [
    {
      keys = [
        "ProtectSystem"
        "ProtectHome"
        "ReadWritePaths"
        "ReadOnlyPaths"
        "InaccessiblePaths"
        "PrivateTmp"
        "PrivateMounts"
        "MountAPIVFS"
        "TemporaryFileSystem"
        "RuntimeDirectoryPreserve"
      ];
      instead = "The container has a filesystem of its own (the app's store paths and its volumes, nothing of the node's): a unit can write wherever its user's permissions allow there, and only its volumes are kept.";
    }
    {
      keys = [
        "PrivateDevices"
        "DeviceAllow"
        "DevicePolicy"
      ];
      instead = "The container sees only the runtime's basic devices (/dev/null, /dev/zero, /dev/urandom, ...), never the node's.";
    }
    {
      keys = [
        "ProtectKernelTunables"
        "ProtectKernelModules"
        "ProtectKernelLogs"
        "ProtectControlGroups"
        "ProtectClock"
        "ProtectHostname"
        "ProtectProc"
        "ProcSubset"
        "PrivateUsers"
        "RestrictNamespaces"
        "LockPersonality"
        "MemoryDenyWriteExecute"
        "RestrictRealtime"
        "RemoveIPC"
      ];
      instead = "The container runtime's isolation applies to every unit instead (its own namespaces, a read-only /sys and /proc/sys, no kernel modules or logs, no clock changes), not each unit's finer restrictions.";
    }
    {
      keys = [
        "SystemCallFilter"
        "SystemCallArchitectures"
        "SystemCallErrorNumber"
        "RestrictAddressFamilies"
      ];
      instead = "The pod's RuntimeDefault seccomp profile filters every unit's system calls, in place of each unit's own filter.";
    }
    {
      keys = [
        "NoNewPrivileges"
        "RestrictSUIDSGID"
        "CapabilityBoundingSet"
      ];
      instead = "Every unit runs without privilege escalation (the container's allowPrivilegeEscalation: false, as NoNewPrivileges=yes), whether it asks or not. Capabilities are the container's default set (the supervisor runs as root and switches to each unit's user): a unit running as root keeps that set whatever its CapabilityBoundingSet, and AmbientCapabilities outside it aren't granted.";
    }
    {
      keys = [
        "LimitNOFILE"
        "LimitNPROC"
        "LimitCORE"
        "Nice"
        "CPUQuota"
        "MemoryMax"
        "MemoryHigh"
        "TasksMax"
        "OOMScoreAdjust"
        "IOSchedulingClass"
        "Slice"
      ];
      instead = "The container's limits (its resources) apply to the app as a whole.";
    }
    {
      keys = [
        "SuccessExitStatus"
        "RestartSec"
        "Condition*"
      ];
      instead = "A unit's exit is a success only with status 0; a unit that fails restarts the whole app (Kubernetes restarts the pod); every unit starts, whatever its Condition*/Assert* settings.";
    }
    {
      keys = [
        "ExecReload"
        "KillMode"
        "KillSignal"
        "WatchdogSec"
      ];
      instead = "The units stop with the app, each sent SIGTERM (as the pod stops), and are never reloaded: a change makes a new image, and a new pod. No watchdog: Kubernetes' probes watch the app.";
    }
  ];

  # A unit's settings the translation doesn't apply: notEnforced's, and any
  # other it doesn't know.
  unenforced =
    svc:
    lib.subtractLists applied (lib.attrNames (svc.serviceConfig or { }))
    ++ lib.optional (lib.any (k: lib.hasPrefix "Condition" k || lib.hasPrefix "Assert" k) (
      lib.attrNames (svc.unitConfig or { })
    )) "Condition*";

  # A systemd Environment= value as its assignments, as systemd reads it:
  # words separated by spaces, except inside "..." or '...' (the quotes
  # removed; a backslash keeps the next character as it is): "A=b c" D=e.
  envWords =
    v:
    let
      step =
        st: ch:
        if st.escape then
          st
          // {
            cur = st.cur + ch;
            escape = false;
          }
        else if ch == "\\" then
          st
          // {
            escape = true;
            started = true;
          }
        else if st.quote != null then
          (if ch == st.quote then st // { quote = null; } else st // { cur = st.cur + ch; })
        else if ch == "\"" || ch == "'" then
          st
          // {
            quote = ch;
            started = true;
          }
        else if ch == " " || ch == "\t" || ch == "\n" then
          (
            if st.started then
              st
              // {
                words = st.words ++ [ st.cur ];
                cur = "";
                started = false;
              }
            else
              st
          )
        else
          st
          // {
            cur = st.cur + ch;
            started = true;
          };
      end = lib.foldl' step {
        words = [ ];
        cur = "";
        quote = null;
        escape = false;
        started = false;
      } (lib.stringToCharacters (toString v));
    in
    end.words ++ lib.optional end.started end.cur;

  # A systemd time span ("5m", "1h 30min", "300") in seconds, or null.
  seconds =
    s:
    let
      unit = {
        "" = 1;
        s = 1;
        sec = 1;
        second = 1;
        seconds = 1;
        m = 60;
        min = 60;
        minute = 60;
        minutes = 60;
        h = 3600;
        hr = 3600;
        hour = 3600;
        hours = 3600;
        d = 86400;
        day = 86400;
        days = 86400;
        w = 604800;
        week = 604800;
        weeks = 604800;
      };
      parts = map (t: builtins.match "([0-9]+)([a-z]*)" t) (
        lib.filter (t: t != "") (lib.splitString " " (toString s))
      );
    in
    if s == null || parts == [ ] || lib.any (p: p == null || !(unit ? ${lib.elemAt p 1})) parts then
      null
    else
      lib.foldl' (acc: p: acc + lib.toInt (lib.head p) * unit.${lib.elemAt p 1}) 0 parts;

  # A timer's OnCalendar as an interval in seconds, for the shapes services
  # use (hourly, daily, *:0/15, ...), or null.
  calendar =
    c:
    let
      named = {
        minutely = 60;
        hourly = 3600;
        daily = 86400;
        weekly = 604800;
        monthly = 2592000;
      };
      every = builtins.match "(\\*-\\*-\\* )?\\*:0?0/([0-9]+)(:00)?" c;
    in
    if c == null then
      null
    else
      named.${c} or (if every != null then 60 * lib.toInt (lib.elemAt every 1) else null);

  # The app's units: { units (in start order), users, groups, tmpfiles,
  # etc, problems }. A unit: { name, svc, kind ("service", "oneshot" or
  # "timer"), timer (for timers: { first; every; }) }.
  graph =
    {
      pkgs,
      nixos,
      stateVersion,
    }:
    let
      mk =
        m:
        pkgs.nixos {
          imports = [ m ];
          boot.isContainer = true;
          system.stateVersion = stateVersion;
        };
      base = (mk { }).config;
      sys = (mk nixos).config;
      # Units by their full names ("x.service", "x.target"): a target and a
      # service may share a name (postgresql.target, postgresql.service).
      services = lib.mapAttrs' (n: v: lib.nameValuePair "${n}.service" v) (
        lib.filterAttrs (n: _: !(base.systemd.services ? ${n})) sys.systemd.services
      );
      targets = lib.mapAttrs' (n: v: lib.nameValuePair "${n}.target" v) sys.systemd.targets;
      timers = lib.filterAttrs (
        n: t: !(base.systemd.timers ? ${n}) && t.enable or true
      ) sys.systemd.timers;
      sockets = lib.filterAttrs (n: _: !(base.systemd.sockets ? ${n})) sys.systemd.sockets;
      full = u: if lib.hasInfix "." u then u else "${u}.service";
      short = lib.removeSuffix ".service";
      timerUnit = n: full (timers.${n}.timerConfig.Unit or "${n}.service");

      # Which units the system starts: wanted by multi-user.target, directly
      # or through targets and requirements (and the timers' units).
      unit = u: services.${u} or targets.${u} or { };
      deps = u: map full ((unit u).requires or [ ] ++ (unit u).wants or [ ]);
      wantedBy = u: map full ((unit u).wantedBy or [ ] ++ (unit u).requiredBy or [ ]);
      names = lib.attrNames services ++ lib.attrNames targets;
      step =
        set:
        lib.unique (
          set ++ lib.concatMap deps set ++ lib.filter (u: lib.any (w: lib.elem w set) (wantedBy u)) names
        );
      grow =
        set:
        let
          next = step set;
        in
        if lib.length next == lib.length set then set else grow next;
      started = grow [ "multi-user.target" ];
      byTimer = lib.unique (map timerUnit (lib.attrNames timers));
      long = lib.filter (u: services ? ${u} && !(lib.elem u byTimer)) started;

      # Ordering: After= (and the other side's Before=), a target standing
      # for the services it pulls in.
      members =
        t:
        lib.filter (u: services ? ${u}) (
          lib.unique (deps t ++ lib.filter (u: lib.elem t (wantedBy u)) names)
        );
      expand =
        u:
        if services ? ${u} then
          [ u ]
        else if targets ? ${u} then
          members u
        else
          [ ];
      after =
        u:
        lib.unique (
          lib.concatMap (a: expand (full a)) (services.${u}.after or [ ])
          ++ lib.filter (v: lib.any (b: lib.elem u (expand (full b))) (services.${v}.before or [ ])) (
            lib.attrNames services
          )
        );
      order =
        done: todo:
        if todo == [ ] then
          done
        else
          let
            ready = lib.filter (u: lib.all (a: lib.elem a done || !(lib.elem a todo)) (after u)) todo;
          in
          if ready == [ ] then
            done ++ todo # a cycle: as systemd, start them anyway
          else
            order (done ++ ready) (lib.subtractLists ready todo);
      sorted = order [ ] long;

      unitOf = u: {
        name = short u;
        svc = services.${u};
        after = map short (after u);
        kind = if (services.${u}.serviceConfig.Type or "simple") == "oneshot" then "oneshot" else "service";
      };
      timerOf =
        n:
        let
          tc = timers.${n}.timerConfig;
          c = calendar (tc.OnCalendar or null);
          every =
            if tc ? OnUnitActiveSec then
              seconds tc.OnUnitActiveSec
            else if tc ? OnUnitInactiveSec then
              seconds tc.OnUnitInactiveSec
            else
              c;
        in
        (unitOf (timerUnit n))
        // {
          kind = "timer";
          timer = {
            first =
              let
                f = tc.OnBootSec or tc.OnStartupSec or tc.OnActiveSec or null;
              in
              if f != null then seconds f else every;
            inherit every;
            spec = tc;
          };
        };
      timerUnits = map timerOf (lib.filter (n: services ? ${timerUnit n}) (lib.attrNames timers));

      units = map unitOf sorted ++ timerUnits;
      problemsOf =
        u:
        let
          sc = u.svc.serviceConfig;
          type = sc.Type or "simple";
        in
        map (p: "${u.name}: ${p}") (
          lib.optional (lib.elem type [ "dbus" ]) "it's a D-Bus service (Type=dbus)"
          ++ lib.optional (type == "forking" && !(sc ? PIDFile)) "it forks without a PIDFile"
          ++ lib.optional (
            sc ? LoadCredentialEncrypted || sc ? SetCredentialEncrypted
          ) "it reads encrypted credentials"
          ++ lib.optional (
            sc ? RootDirectory || sc ? RootImage
          ) "it runs in its own root (RootDirectory/RootImage)"
          ++ lib.optional (sc ? BindPaths || sc ? BindReadOnlyPaths) "it bind-mounts paths (BindPaths)"
          ++ lib.optional (
            u.kind == "timer" && (u.timer.every == null || u.timer.first == null)
          ) "its timer's schedule isn't one a loop can follow (${builtins.toJSON u.timer.spec})"
          ++
            lib.concatMap
              (
                l:
                lib.optional (
                  builtins.match ".*%[^tSCLTVnNphud%].*" l != null
                ) "its command uses a systemd specifier this translation doesn't know (${l})"
              )
              (
                map toString (
                  lib.toList (sc.ExecStart or [ ])
                  ++ lib.toList (sc.ExecCondition or [ ])
                  ++ lib.toList (sc.ExecStartPre or [ ])
                  ++ lib.toList (sc.ExecStartPost or [ ])
                )
              )
          ++ lib.concatMap (
            f:
            lib.optional (
              !(lib.hasPrefix "-" f) && !(lib.hasPrefix "/nix/store/" f)
            ) "it reads an environment file outside the Nix store (${f})"
          ) (map toString (lib.toList (sc.EnvironmentFile or [ ])))
        );

      # The module's users and groups (fixed IDs where it sets them, else
      # from 999 down, by name, as NixOS allocates system IDs).
      newUsers = lib.filterAttrs (n: _: !(base.users.users ? ${n})) sys.users.users;
      dynUsers = lib.concatMap (
        u:
        let
          sc = u.svc.serviceConfig;
        in
        lib.optional (
          (sc.DynamicUser or false)
          && !(newUsers ? ${sc.User or u.name})
          && !(base.users.users ? ${sc.User or u.name})
        ) (sc.User or u.name)
      ) units;
      userNames = lib.attrNames newUsers ++ lib.unique dynUsers;
      newGroups = lib.filterAttrs (n: _: !(base.users.groups ? ${n})) sys.users.groups;
      groupNames = lib.unique (lib.attrNames newGroups ++ map (u: newUsers.${u}.group or u) userNames);
      allocate =
        fixed: free:
        let
          taken = lib.filter (x: x != null) (lib.attrValues fixed);
          pick =
            acc: n:
            let
              next = lib.findFirst (i: !(lib.elem i (taken ++ lib.attrValues acc))) null (
                lib.reverseList (lib.range 400 999)
              );
            in
            acc // { ${n} = next; };
        in
        lib.filterAttrs (_: v: v != null) fixed
        // lib.foldl' pick { } (lib.filter (n: fixed.${n} == null) free);
      uids = allocate (lib.genAttrs userNames (n: newUsers.${n}.uid or null)) userNames;
      gids =
        (lib.mapAttrs (_: g: g.gid) (lib.filterAttrs (_: g: g.gid != null) base.users.groups))
        // allocate (lib.genAttrs groupNames (n: newGroups.${n}.gid or null)) groupNames;
      groupOf = u: newUsers.${u}.group or u;
      groupMembers =
        g:
        lib.unique (
          (newGroups.${g}.members or [ ])
          ++ lib.filter (u: lib.elem g (newUsers.${u}.extraGroups or [ ])) userNames
        );

      # The module's tmpfiles rules (as systemd-tmpfiles lines).
      settingsLines = lib.concatLists (
        lib.mapAttrsToList (
          _: paths:
          lib.concatLists (
            lib.mapAttrsToList (
              path: types:
              lib.mapAttrsToList (
                type: r:
                lib.concatStringsSep " " [
                  type
                  path
                  (r.mode or "-")
                  (r.user or "-")
                  (r.group or "-")
                  (r.age or "-")
                  (r.argument or "")
                ]
              ) types
            ) paths
          )
        ) (lib.filterAttrs (n: _: !(base.systemd.tmpfiles.settings ? ${n})) sys.systemd.tmpfiles.settings)
      );
      tmpfiles =
        lib.subtractLists base.systemd.tmpfiles.rules sys.systemd.tmpfiles.rules ++ settingsLines;
      etc = lib.filterAttrs (
        n: e:
        !(base.environment.etc ? ${n})
        && e.enable
        && !(lib.elem n [
          "passwd"
          "group"
          "shadow"
        ])
      ) sys.environment.etc;
    in
    {
      inherit
        units
        tmpfiles
        etc
        uids
        gids
        groupOf
        ;
      users = lib.genAttrs userNames (n: {
        uid = uids.${n};
        group = groupOf n;
        home = newUsers.${n}.home or "/var/empty";
        createHome = newUsers.${n}.createHome or false;
      });
      groups = lib.genAttrs groupNames (n: {
        gid = gids.${n};
        members = groupMembers n;
      });
      # Each unit's settings the container doesn't apply (notEnforced).
      unenforced = lib.listToAttrs (map (u: lib.nameValuePair u.name (unenforced u.svc)) units);
      problems =
        lib.concatMap problemsOf units
        ++ lib.optional (
          sockets != { }
        ) "it's socket-activated (${lib.concatStringsSep ", " (lib.attrNames sockets)})"
        ++ lib.optional (units == [ ]) "its module starts no service";
    };

  # The supervisor and its unit scripts, as { entrypoint, problems, units }.
  translate =
    {
      pkgs,
      name,
      nixos,
      stateVersion,
      ...
    }:
    let
      g = graph { inherit pkgs nixos stateVersion; };
      toList = x: if x == null then [ ] else lib.toList x;
      sh = lib.escapeShellArg;
      R = "/run/nixlab";
      bin = lib.makeBinPath (
        with pkgs;
        [
          coreutils
          gnugrep
          gnused
          util-linux
          socat
          findutils
        ]
      );

      # systemctl for the units' scripts: what they ask of it, from the
      # supervisor's markers (R/<unit>.active holds its main PID, or "done").
      # (NIXLAB_RUN: the markers' directory elsewhere, for the tests.)
      systemctl = pkgs.writeShellScriptBin "systemctl" ''
        R=''${NIXLAB_RUN:-${R}}
        q=; value=; props=; args=()
        while [ $# -gt 0 ]; do
          case "$1" in
            -q|--quiet) q=1 ;;
            --value) value=1 ;;
            -p|--property) props="$props,''${2:-}"; shift ;;
            -P) props="$props,''${2:-}"; value=1; shift ;;
            --property=*) props="$props,''${1#--property=}" ;;
            -p*) props="$props,''${1#-p}" ;;
            -*) ;;
            *) args+=("$1") ;;
          esac
          shift
        done
        cmd=''${args[0]:-}; unit=''${args[1]:-}; u=''${unit%.service}
        active() { local f=$R/$u.active; [ -e "$f" ] || return 1; local p; p=$(cat "$f"); [ "$p" = done ] || [ -d "/proc/$p" ]; }
        case "$cmd" in
          is-active) if active; then [ -n "$q" ] || echo active; exit 0; else [ -n "$q" ] || echo inactive; exit 3; fi ;;
          is-failed) if [ -e "$R/$u.failed" ]; then [ -n "$q" ] || echo failed; exit 0; else [ -n "$q" ] || echo active; exit 1; fi ;;
          show)
            pid=0 state=inactive sub=dead result=success
            if active; then
              p=$(cat "$R/$u.active"); state=active
              if [ "$p" = done ]; then sub=exited; else sub=running; pid=$p; fi
            elif [ -e "$R/$u.failed" ]; then state=failed sub=failed result=exit-code
            fi
            IFS=, read -ra asked <<< "''${props#,}"
            [ ''${#asked[@]} -gt 0 ] || asked=(Id LoadState ActiveState SubState Result MainPID)
            for p in "''${asked[@]}"; do
              case "$p" in
                Id) v=$u.service ;;
                LoadState) v=loaded ;;
                ActiveState) v=$state ;;
                SubState) v=$sub ;;
                Result) v=$result ;;
                MainPID|ExecMainPID) v=$pid ;;
                *) v= ;;
              esac
              if [ -n "$value" ]; then echo "$v"; else echo "$p=$v"; fi
            done ;;
          daemon-reload|reset-failed) exit 0 ;;
          *) echo "systemctl $cmd: not available in nixlab's container (the supervisor runs the units)" >&2; exit 1 ;;
        esac
      '';
      shims = lib.makeBinPath [ systemctl ];

      spec =
        u: s:
        builtins.replaceStrings
          [
            "%t"
            "%S"
            "%C"
            "%L"
            "%T"
            "%V"
            "%n"
            "%N"
            "%p"
            "%h"
            "%u"
            "%d"
            "%%"
          ]
          [
            "/run"
            "/var/lib"
            "/var/cache"
            "/var/log"
            "/tmp"
            "/var/tmp"
            "${u.name}.service"
            u.name
            u.name
            (homeOf u)
            (userOf u)
            # The unit's credentials (LoadCredential), copied there at start.
            "/run/credentials/${u.name}.service"
            "%"
          ]
          s;
      userOf =
        u:
        let
          sc = u.svc.serviceConfig;
        in
        if (sc.DynamicUser or false) then sc.User or u.name else sc.User or "root";
      groupOf =
        u:
        let
          sc = u.svc.serviceConfig;
          user = userOf u;
        in
        sc.Group or (if user == "root" then "root" else g.groupOf user);
      homeOf = u: (g.users.${userOf u} or { home = "/root"; }).home;
      # ExecStart lines without systemd's prefixes (with substring: it keeps
      # the store paths as dependencies; builtins.match would drop them).
      parse =
        line:
        let
          go =
            p: x:
            if
              x != ""
              && lib.elem (builtins.substring 0 1 x) [
                "-"
                "@"
                ":"
                "+"
                "!"
              ]
            then
              go (p ++ [ (builtins.substring 0 1 x) ]) (builtins.substring 1 (builtins.stringLength x - 1) x)
            else
              {
                prefixes = p;
                cmd = x;
              };
        in
        go [ ] (toString line);
      caps =
        u: lib.concatMap (lib.splitString " ") (toList (u.svc.serviceConfig.AmbientCapabilities or null));

      # One unit's script: `<script> start` runs ExecStartPre then execs
      # ExecStart (each line, for oneshots); `<script> post`, ExecStartPost.
      unitScript =
        u:
        let
          sc = u.svc.serviceConfig;
          user = userOf u;
          group = groupOf u;
          dirsOf =
            key: root:
            map
              (d: {
                path = "${root}/${d}";
                mode = toString (sc."${key}Mode" or "0755");
              })
              (
                lib.filter (d: d != "") (
                  lib.concatMap (lib.splitString " ") (map toString (toList (sc.${key} or null)))
                )
              );
          dirs =
            dirsOf "StateDirectory" "/var/lib"
            ++ dirsOf "CacheDirectory" "/var/cache"
            ++ dirsOf "LogsDirectory" "/var/log"
            ++ dirsOf "RuntimeDirectory" "/run"
            ++ dirsOf "ConfigurationDirectory" "/etc";
          envFiles = map toString (toList (sc.EnvironmentFile or null));
          creds = map (
            c:
            let
              p = lib.splitString ":" c;
            in
            {
              n = lib.head p;
              path = lib.concatStringsSep ":" (lib.tail p);
            }
          ) (lib.filter (c: c != "") (map toString (toList (sc.LoadCredential or null))));
          setCreds = map (
            c:
            let
              p = lib.splitString ":" c;
            in
            {
              n = lib.head p;
              value = lib.concatStringsSep ":" (lib.tail p);
            }
          ) (lib.filter (c: c != "") (map toString (toList (sc.SetCredential or null))));
          workDir =
            let
              w = toString (sc.WorkingDirectory or "");
            in
            builtins.replaceStrings [ "~" ] [ (homeOf u) ] (lib.removePrefix "-" w);
          # As the unit's user, with its ambient capabilities (those the
          # container has), or as root for "+" and "!" lines.
          asUser =
            line:
            let
              p = parse (spec u line);
              root =
                lib.any (
                  x:
                  lib.elem x [
                    "+"
                    "!"
                  ]
                ) p.prefixes
                || user == "root";
            in
            {
              inherit (p) prefixes;
              run =
                if root then
                  "${pkgs.bash}/bin/bash -c ${sh "exec ${p.cmd}"}"
                else
                  "setpriv --reuid=${sh user} --regid=${sh group} --init-groups $(caps) -- ${pkgs.bash}/bin/bash -c ${sh "exec ${p.cmd}"}";
            };
          lines = key: map asUser (map toString (toList (sc.${key} or null)));
          rootPre =
            key:
            map (
              l:
              let
                p = parse (spec u l);
              in
              {
                inherit (p) prefixes;
                run = "${pkgs.bash}/bin/bash -c ${sh "exec ${p.cmd}"}";
              }
            ) (map toString (toList (sc.${key} or null)));
          pre = if sc.PermissionsStartOnly or false then rootPre "ExecStartPre" else lines "ExecStartPre";
          step = l: if lib.elem "-" l.prefixes then "${l.run} || true" else "${l.run} || exit $?";
          # ExecCondition, as systemd: exit 1-254 skips the unit (a success:
          # nothing to do now), 255 or a signal fails it.
          condition =
            l:
            "${l.run} || { rc=$?; [ $rc -lt 255 ] || exit $rc; echo ${sh "${u.name}: skipped (ExecCondition)"}; exit 0; }";
          env = lib.filterAttrs (_: v: v != null) u.svc.environment;
          envLines = lib.concatMap envWords (toList (sc.Environment or null));
        in
        pkgs.writeShellScript "${name}-${u.name}" ''
          set -u
          caps() { local c out=; for c in ${
            lib.concatMapStringsSep " " (c: sh (lib.toLower (lib.removePrefix "CAP_" c))) (caps u)
          }; do
            setpriv --inh-caps "+$c" --ambient-caps "+$c" true 2>/dev/null && out="$out,+$c"; done
            [ -n "$out" ] && echo "--inh-caps=''${out#,} --ambient-caps=''${out#,}"; }
          # What systemd sets for a unit (with User=: its user's), then its own.
          export USER=${sh user} LOGNAME=${sh user} HOME=${sh (homeOf u)} SHELL=${pkgs.bash}/bin/bash
          ${lib.concatStrings (lib.mapAttrsToList (k: v: "export ${k}=${sh (spec u (toString v))}\n") env)}
          ${lib.concatMapStrings (e: lib.optionalString (lib.hasInfix "=" e) "export ${sh e}\n") envLines}
          ${lib.concatMapStrings (
            f:
            if lib.hasPrefix "-" f then
              "[ -r ${sh (lib.removePrefix "-" f)} ] && { set -a; . ${sh (lib.removePrefix "-" f)}; set +a; }\n"
            else
              "set -a; . ${sh f}; set +a\n"
          ) envFiles}
          export PATH=${shims}:''${PATH:-${bin}}:${bin}
          ${lib.optionalString (sc ? UMask) "umask ${toString sc.UMask}"}
          case "''${1:-start}" in
          start)
            ${lib.concatMapStrings (
              d:
              # Its contents too when its owner isn't the unit's (data copied
              # in from elsewhere, e.g. by move-app), as systemd does; else
              # nothing, so a start stays quick.
              "mkdir -p ${sh d.path}; chmod ${d.mode} ${sh d.path}; [ \"$(stat -c %U:%G ${sh d.path})\" = ${sh "${user}:${group}"} ] || chown -R ${sh "${user}:${group}"} ${sh d.path}\n"
            ) dirs}
            ${lib.optionalString (creds != [ ] || setCreds != [ ]) ''
              export CREDENTIALS_DIRECTORY=/run/credentials/${u.name}.service
              # /run/credentials is open to everyone, as systemd makes it (a
              # strict UMask would lock the unit's own user out); each unit's
              # directory is its user's alone.
              mkdir -p /run/credentials && chmod 755 /run/credentials
              mkdir -p "$CREDENTIALS_DIRECTORY"
              ${lib.concatMapStrings (
                c:
                "cp -L ${sh c.path} \"$CREDENTIALS_DIRECTORY\"/${sh c.n} || { echo \"${u.name}: credential ${c.n}: ${c.path} is missing\"; exit 1; }\n"
              ) creds}
              ${lib.concatMapStrings (
                c: "printf %s ${sh c.value} > \"$CREDENTIALS_DIRECTORY\"/${sh c.n}\n"
              ) setCreds}
              chown -R ${sh "${user}:${group}"} "$CREDENTIALS_DIRECTORY"; chmod -R go-rwx "$CREDENTIALS_DIRECTORY"
            ''}
            ${lib.optionalString (workDir != "") "mkdir -p ${sh workDir}; cd ${sh workDir}"}
            ${lib.concatMapStrings (l: condition l + "\n") (lines "ExecCondition")}
            ${lib.concatMapStrings (l: step l + "\n") pre}
            ${
              if u.kind == "oneshot" || u.kind == "timer" then
                lib.concatMapStrings (l: step l + "\n") (lines "ExecStart")
              else
                "exec ${(lib.head (lines "ExecStart")).run}"
            }
            ;;
          post)
            ${lib.optionalString (workDir != "") "cd ${sh workDir}"}
            ${lib.concatMapStrings (l: step l + "\n") (lines "ExecStartPost")}
            ;;
          esac
        '';

      # The supervisor (the container's entrypoint).
      id = u: builtins.replaceStrings [ "-" "." "@" ] [ "_" "_" "_" ] u.name;
      timeout =
        u:
        let
          t = u.svc.serviceConfig.TimeoutStartSec or u.svc.serviceConfig.TimeoutSec or "90";
        in
        if toString t == "infinity" then 0 else (if seconds t == null then 90 else seconds t);
      startUnit =
        u:
        let
          sc = u.svc.serviceConfig;
          type = sc.Type or "simple";
          s = unitScript u;
        in
        if u.kind == "timer" then
          ''
            # ${u.name}: every ${toString u.timer.every}s (its timer)
            ( sleep ${toString u.timer.first}; while true; do
                log "${u.name}: running (timer)"; ${s} start > >(prefix ${sh u.name}) 2>&1 || log "${u.name}: failed ($?)"
                sleep ${toString u.timer.every}; done ) &
            jobs_+=($!); unit_of[$!]=${sh "${u.name} (timer)"}; policy_of[$!]=always
          ''
        else if u.kind == "oneshot" then
          ''
            log "${u.name}: running"
            if ${s} start > >(prefix ${sh u.name}) 2>&1; then echo done > ${R}/${u.name}.active; ${s} post > >(prefix ${sh u.name}) 2>&1 || true
            else rc=$?; touch ${R}/${u.name}.failed; log "${u.name}: failed ($rc)"; stop 1; fi
          ''
        else
          ''
            log "${u.name}: starting"
            ${lib.optionalString (type == "notify" || type == "notify-reload") ''
              rm -f ${R}/${u.name}.sock ${R}/${u.name}.notify; touch ${R}/${u.name}.notify
              socat -u UNIX-RECV:${R}/${u.name}.sock STDOUT >> ${R}/${u.name}.notify 2>/dev/null & jobs_aux+=($!)
              for _ in $(seq 50); do [ -S ${R}/${u.name}.sock ] && break; sleep 0.1; done; chmod 666 ${R}/${u.name}.sock
            ''}
            NOTIFY_SOCKET=${
              lib.optionalString (type == "notify" || type == "notify-reload") "${R}/${u.name}.sock"
            } ${s} start > >(prefix ${sh u.name}) 2>&1 &
            pid_${id u}=$!; ${
              if type == "forking" then
                ""
              else
                "jobs_+=($!); unit_of[$!]=${sh u.name}; policy_of[$!]=${sh (toString (sc.Restart or "no"))}"
            }
            ${
              if type == "notify" || type == "notify-reload" then
                ''
                  t=0; until grep -q READY=1 ${R}/${u.name}.notify; do
                    [ -d /proc/$pid_${id u} ] || { log "${u.name}: stopped before it was ready"; stop 1; }
                    ${lib.optionalString (timeout u > 0)
                      "[ $t -lt ${toString (timeout u * 10)} ] || { log \"${u.name}: not ready after ${toString (timeout u)}s\"; stop 1; }"
                    }
                    sleep 0.1; t=$((t + 1)); done
                  mp=$(grep -o 'MAINPID=[0-9]*' ${R}/${u.name}.notify | tail -1 | cut -d= -f2); echo "''${mp:-$pid_${id u}}" > ${R}/${u.name}.active
                ''
              else if type == "forking" then
                ''
                  wait $pid_${id u} || { log "${u.name}: failed to start"; stop 1; }
                  for _ in $(seq 100); do [ -s ${sh (toString sc.PIDFile)} ] && break; sleep 0.1; done
                  mp=$(cat ${sh (toString sc.PIDFile)}); echo "$mp" > ${R}/${u.name}.active
                  ( while [ -d /proc/$mp ]; do sleep 2; done; exit 1 ) & jobs_+=($!); unit_of[$!]=${sh u.name}; policy_of[$!]=${
                    sh (toString (sc.Restart or "no"))
                  }
                ''
              else
                ''
                  echo $pid_${id u} > ${R}/${u.name}.active
                ''
            }
            ${s} post > >(prefix ${sh u.name}) 2>&1 || { log "${u.name}: ExecStartPost failed"; stop 1; }
          '';

      tmpfilesConf = pkgs.writeText "${name}-tmpfiles.conf" (lib.concatStringsSep "\n" g.tmpfiles + "\n");
      entrypoint = pkgs.writeShellScript "${name}-supervisor" ''
        set -u
        export PATH=${bin}
        log() { echo "nixlab: $*"; }
        prefix() { while IFS= read -r l; do printf '[%s] %s\n' "$1" "$l"; done; }
        jobs_=(); jobs_aux=(); declare -A unit_of policy_of
        stop() { trap - TERM INT; kill -TERM "''${jobs_[@]}" 2>/dev/null; wait "''${jobs_[@]}" 2>/dev/null; kill "''${jobs_aux[@]}" 2>/dev/null; exit "''${1:-0}"; }
        trap 'log stopping; stop 0' TERM INT
        mkdir -p ${R} /tmp /var/tmp /var/lib /var/cache /var/log; chmod 1777 /tmp /var/tmp; rm -f ${R}/*
        ${lib.concatStrings (
          lib.mapAttrsToList (
            n: us:
            lib.optionalString (
              us.createHome || us.home != "/var/empty"
            ) "mkdir -p ${sh us.home}; chown ${sh "${n}:${us.group}"} ${sh us.home}\n"
          ) g.users
        )}
        ${lib.optionalString (g.tmpfiles != [ ])
          "${pkgs.systemdMinimal}/bin/systemd-tmpfiles --create --remove --boot ${tmpfilesConf} || log \"tmpfiles: some rules failed ($?)\""
        }
        ${lib.concatMapStrings startUnit g.units}
        log "all units started"
        # A unit that ends: done if it succeeded (and isn't Restart=always),
        # as with systemd; else the app stops, and Kubernetes restarts it.
        while [ ''${#jobs_[@]} -gt 0 ]; do
          wait -n -p ended "''${jobs_[@]}"; rc=$?
          u=''${unit_of[$ended]:-?}; p=''${policy_of[$ended]:-no}
          jobs_=($(for j in "''${jobs_[@]}"; do [ "$j" = "$ended" ] || echo "$j"; done))
          rm -f "${R}/$u.active"
          if [ $rc -eq 0 ] && [ "$p" != always ]; then log "$u: finished"; continue; fi
          touch "${R}/$u.failed"; log "$u: stopped ($rc): stopping the app"; stop 1
        done
        log "every unit finished"; sleep infinity & wait
      '';
    in
    {
      inherit entrypoint systemctl;
      graph = g;
      inherit (g) problems units;
    };

  image =
    {
      pkgs,
      name,
      nixos,
      stateVersion,
      tag,
      ...
    }:
    let
      t = translate {
        inherit
          pkgs
          name
          nixos
          stateVersion
          ;
      };
      g = t.graph;
      etc = pkgs.runCommand "${name}-etc" { } ''
        mkdir -p $out/etc
        cat > $out/etc/passwd <<'EOF'
        root:x:0:0:root:/root:${pkgs.bashInteractive}/bin/bash
        ${
          lib.concatStrings (
            lib.mapAttrsToList (
              n: u:
              "${n}:x:${toString u.uid}:${toString g.gids.${u.group}}::${u.home}:/run/current-system/sw/bin/nologin\n"
            ) g.users
          )
        }nobody:x:65534:65534:nobody:/var/empty:/run/current-system/sw/bin/nologin
        EOF
        cat > $out/etc/group <<'EOF'
        root:x:0:
        ${
          lib.concatStrings (
            lib.mapAttrsToList (
              n: gr: "${n}:x:${toString gr.gid}:${lib.concatStringsSep "," gr.members}\n"
            ) g.groups
          )
        }nogroup:x:65534:
        EOF
        sed -i 's/^ *//' $out/etc/passwd $out/etc/group
        printf 'passwd: files\ngroup: files\nshadow: files\nhosts: files dns\n' > $out/etc/nsswitch.conf
        ${lib.concatStrings (
          lib.mapAttrsToList (n: e: "mkdir -p $out/etc/${dirOf n}; ln -s ${e.source} $out/etc/${n}\n") g.etc
        )}
      '';
    in
    assert lib.assertMsg (
      t.problems == [ ]
    ) "catalog ${name} can't run on Kubernetes: ${lib.concatStringsSep "; " t.problems}";
    pkgs.dockerTools.buildLayeredImage {
      name = repository name;
      inherit tag;
      contents = with pkgs; [
        etc
        dockerTools.caCertificates
        bashInteractive
        coreutils
        tzdata
      ];
      extraCommands = "mkdir -p -m 1777 tmp var/tmp; mkdir -p run var/lib var/cache var/log var/empty root; ln -s ../run var/run";
      config = {
        Entrypoint = [ t.entrypoint ];
        Env = [
          "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
          "TZDIR=${pkgs.tzdata}/share/zoneinfo"
        ];
      };
    };
}
