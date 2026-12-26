# The takeover and retire shell script, run on each side of an app's runtime
# switch (modules/apps/handover).
{
  lib,
  stamp,
  waitSeconds,
  # The forms and directions (validate.nix).
  switches,
}:

rec {
  # The script (POSIX sh: it runs under bash natively, and in VolSync's
  # image on Kubernetes). restic must be on PATH, with its password
  # (RESTIC_PASSWORD or RESTIC_PASSWORD_FILE) and S3 keys in the
  # environment.
  script =
    {
      # "retire" or "takeover".
      role,
      app,
      # This side: "kubernetes" or "native".
      side,
      # The repositories' base (s3:<host>/<bucket>/<path>/volsync).
      base,
      marker,
      # [ { dir; repo; owner ? ""; exclude ? [ ]; convert ? false; local ? false; } ]:
      # each volume's data directory here, its repository, who restored
      # data is given to ("": as restored; "systemd": the directory to
      # root, so systemd hands a StateDirectory= to its service
      # recursively, a DynamicUser's too; "<user>:<group>": chown -R), what
      # its snapshot leaves out, whether the conversion is its, and
      # whether it's one-sided (local: only this side has it, its content
      # carried by the app's hooks): its data counts as the app's here
      # (stamped, set aside like the rest), but it's never snapshotted,
      # and the other side has nothing of it to restore.
      paths,
      # The old native layout's repository (oldRepoOf), or null.
      oldRepo ? null,
      keepOldData ? true,
      wait ? waitSeconds,
      # Between two looks at the marker (doubling once held, up to 5
      # minutes).
      poll ? 15,
      # takeover: after `wait` seconds without the data, exit 4 (natively:
      # systemd starts it again later, and a boot or switch doesn't wait
      # forever) instead of waiting on (on Kubernetes: the pod's init
      # container).
      holdExit ? false,
      # retire: seconds to wait first (on Kubernetes the app's pod may
      # still be stopping), and with keepOldData = false how long to wait
      # for the takeover before leaving the data (a later run deletes it).
      settle ? 0,
      deleteWait ? 0,
      # A conversion's (convertOf) shell, run here: dump before a retire's
      # snapshot, load after a takeover's restore ("": none here, or, on
      # Kubernetes, its own container does it).
      dump ? "",
      load ? "",
      # Where to write textfile metrics (handover-<app>-<role>.prom) and a
      # status line (<app>.<role>), or "".
      metricsDir ? "",
      statusDir ? "",
      # The app's hooks on this side (hooksOn): { retire_before = "<shell>";
      # ... }. Run here (runHooks), or only marked pending in its volumes
      # for a container of their own (on Kubernetes: role = "hook").
      hooks ? { },
      runHooks ? true,
      # role = "hook": the one this script runs (retire_before: when the
      # volumes have data to hand over; the rest: when they're pending).
      hookPoint ? null,
      # Its form on Kubernetes (the hooks' FROM and TO).
      kubeForm ? switches.forms.image,
      # The marker's own identity: by default the runtime (native/
      # kubernetes, as a plain switch between them always has it); a
      # specific native place (placeOf: a node, or "nas"), to tell one
      # native place from another when more than one can be "native"
      # (moving an app between native nodes) without changing anything
      # for a plain switch. `side`/`other` stay the runtime either way
      # (the hooks' FROM/TO/DIRECTION, and the metrics' label, read those:
      # a move between native nodes is still "native" on both ends, no
      # conversion).
      place ? side,
      # Where a retire hands its data to, in `place`'s own terms (the
      # taker's own `place`, once it's known): by default the other
      # runtime (switches.otherSide), as a plain switch always does.
      handTo ? switches.otherSide side,
    }:
    let
      other = if side == "native" then "kubernetes" else "native";
      e = lib.escapeShellArg;
      hooks' = lib.filterAttrs (_: s: s != "") hooks;
      has = p: hooks' ? ${p};
      here = p: runHooks && has p;
      opt = lib.optionalString;
      # Where the data goes: on a retire, to the other side; on a takeover
      # (and its hooks), here.
      leaving = p: lib.hasPrefix "retire" p;
      directionOf = p: switches.directions.${if leaving p then other else side};
      fromOf = p: switches.formOn (if leaving p then side else other) kubeForm;
      toOf = p: switches.formOn (if leaving p then other else side) kubeForm;
      hookName = p: lib.replaceStrings [ "_" ] [ "." ] p;
      # One-sided volumes here (local): no repository, never snapshotted.
      anyLocal = lib.any (p: p.local or false) paths;
      # Each volume's directory, for the hooks: VOLUME_<NAME>.
      volEnv = map (p: {
        var = volumeVar p.volume;
        inherit (p) dir;
        inherit (p) volume;
      }) (lib.filter (p: p ? volume) paths);
      hooksBlock = opt (hooks' != { }) (
        ''
          # The app's hooks (hooks.<step>.<when>), each in a subshell with its
          # environment (docs: Hooks). A pending one (retire.after, the
          # takeover's) is a file in each volume, .nixlab-hook-<hook>,
          # holding the handover's id, until it has run: a failed run
          # leaves it, and the next one runs it again.
          mark() {
            while IFS='|' read -r dir repo owner excl conv; do
              if [ -n "$dir" ] && [ -d "$dir" ]; then printf '%s\n' "$2" > "$dir/.nixlab-hook-$1"; fi
            done <<EOF
          $paths
          EOF
          }
          pending() {
            pid=""
            while IFS='|' read -r dir repo owner excl conv; do
              if [ -n "$dir" ] && [ -s "$dir/.nixlab-hook-$1" ]; then pid=$(cat "$dir/.nixlab-hook-$1"); fi
            done <<EOF
          $paths
          EOF
            [ -n "$pid" ] || return 0
            "hook_$1" "$pid"
            while IFS='|' read -r dir repo owner excl conv; do
              if [ -n "$dir" ]; then rm -f "$dir/.nixlab-hook-$1"; fi
            done <<EOF
          $paths
          EOF
          }
        ''
        + lib.concatStrings (
          lib.mapAttrsToList (p: snippet: ''
            hook_${p}() {
              say "its hook ${hookName p} ($1)"
              (
                APP=$app SIDE=$side HOOK=${hookName p} DIRECTION=${directionOf p} FROM=${fromOf p} TO=${toOf p} HANDOVER_ID=$1
                VOLUMES=${e (toString (map (v: v.volume) volEnv))}
                ${
                  lib.concatMapStrings (v: "${v.var}=${e v.dir}\n") volEnv
                }export APP SIDE HOOK DIRECTION FROM TO HANDOVER_ID VOLUMES${
                  lib.concatMapStrings (v: " ${v.var}") volEnv
                }
                cd / || exit 1
                ${snippet}
              )
            }
          '') hooks'
        )
      );
      # What the script runs: its role's function, and natively a
      # takeover's pending takeover.before hook after it.
      main =
        if role == "hook" then
          if hookPoint == "retire_before" then
            ''
              if [ "$settle" -gt 0 ]; then sleep "$settle"; fi
              classify
              if [ "$live" = 1 ]; then hook_retire_before ""; fi
              report ok''
          else if hookPoint == "retire_running" then
            # Run once, directly: the caller (the native companion unit's
            # ExecStop, the Kubernetes Job before the app's workload goes)
            # gives it the "once" that the others get from a pending marker
            # in a volume, which this one may have none of (Kubernetes: the
            # app's pod still has them mounted).
            ''
              hook_retire_running ""
              report ok''
          else
            ''
              pending ${hookPoint}
              report ok''
        else
          ''"$role"'' + opt (role == "takeover" && here "takeover_before") "\npending takeover_before";
    in
    assert lib.elem role [
      "retire"
      "takeover"
      "hook"
    ];
    assert
      role != "hook"
      ||
        lib.elem hookPoint [
          "retire_before"
          "retire_running"
          "retire_after"
          "takeover_before"
          "takeover_after"
        ]
        && has hookPoint;
    ''
      set -eu
      app=${e app} side=${e side} other=${e other} place=${e place} handto=${e handTo} role=${
        e (if role == "hook" then lib.replaceStrings [ "_" ] [ "-" ] hookPoint else role)
      }
      base=${e base}
      marker="$base"/${e marker}
      old=${e (if oldRepo == null then "" else "${base}/${oldRepo}")}
      keep=${if keepOldData then "1" else "0"} wait=${toString wait} poll=${toString poll}
      hold_exit=${if holdExit then "1" else "0"}
      settle=${toString settle} delete_wait=${toString deleteWait}
      metrics=${e metricsDir} status_dir=${e statusDir}
      stampfile=${e stamp}
      # Each volume's directory here, its repository, owner, exclusions and
      # whether it's converted.
      paths=${
        e (
          lib.concatMapStrings (
            p:
            assert lib.all (x: !(lib.hasInfix " " x || lib.hasInfix "|" x)) (p.exclude or [ ]);
            "${p.dir}|${
              if p.local or false then "" else p.repo
            }|${p.owner or ""}|${toString (p.exclude or [ ])}|${if p.convert or false then "1" else "0"}\n"
          ) paths
        )
      }
      host=volsync
      has_dump=${if dump == "" then "0" else "1"} has_load=${if load == "" then "0" else "1"}
      # The conversion's steps, in a volume's directory (a subshell).
      dump_here() {
        :
        ${dump}
      }
      load_here() {
        :
        ${load}
      }

      say() { printf 'nixlab handover %s %s (%s): %s\n' "$role" "$app" "$side" "$*" >&2; }
      now() { date +%s; }

      waiting=0 conflict=0 failed=0 reason=""
      # report <state> [<detail>]: the status line and the metrics. While
      # it waits, $reason says for what (the alert shows it).
      report() {
        if [ -n "$status_dir" ]; then
          mkdir -p "$status_dir"
          printf '%s %s %s %s\n' "$app" "$role" "$1" "''${2:-}" > "$status_dir/$app.$role"
        fi
        if [ -n "$metrics" ]; then
          mkdir -p "$metrics"
          l="app=\"$app\",side=\"$side\",role=\"$role\""
          {
            if [ "$waiting" = 1 ]; then
              echo "nixlab_handover_waiting{$l,reason=\"$reason\"} 1"
            else
              echo "nixlab_handover_waiting{$l} 0"
            fi
            echo "nixlab_handover_conflict{$l} $conflict"
            echo "nixlab_handover_failed{$l} $failed"
            echo "nixlab_handover_last_run_timestamp_seconds{$l} $(now)"
          } > "$metrics/handover-$app-$role.prom.tmp"
          mv "$metrics/handover-$app-$role.prom.tmp" "$metrics/handover-$app-$role.prom"
        fi
      }

      # A run that fails (not a conflict, exit 3, nor a hold, exit 4, nor
      # one stopped by a signal: a shutdown, a pod deleted) says so:
      # nixlab_handover_failed (natively, systemd tries again); a failed or
      # held run leaves a .retry file for the unit's ExecStartPost
      # (natively: start the app once a later run works).
      on_exit() {
        rc=$?
        trap - EXIT
        if [ "$rc" != 0 ] && [ "$rc" != 3 ] && [ "$rc" != 4 ] && [ "$rc" -lt 128 ]; then
          failed=1 waiting=0
          report failed "exit $rc" || true
          say "FAILED (exit $rc): tried again later"
        fi
        if [ "$rc" != 0 ] && [ -n "$status_dir" ]; then
          { mkdir -p "$status_dir" && touch "$status_dir/$app.$role.retry"; } 2>/dev/null || true
        fi
        exit "$rc"
      }
      trap on_exit EXIT
      # Killed mid-run (systemd's KillSignal, TERM by default; a shutdown
      # or a pod deleted does the same): without these, bash's own EXIT
      # trap still fires, but "$?" inside it doesn't reliably carry the
      # signal's 128+n (it can read back 0), so on_exit's "was this a
      # clean run" check above would miss it and skip the retry file.
      # Trapping the signal itself and exiting with its code explicitly
      # keeps rc correct, so the retry file is still left for the next
      # run (systemd's own Restart=on-failure) to pick up.
      trap 'exit 143' TERM
      trap 'exit 130' INT
      trap 'exit 129' HUP

      # entries <dir>: what's in it, but lost+found and data set aside.
      entries() {
        for f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
          [ -e "$f" ] || [ -L "$f" ] || continue
          case ''${f##*/} in lost+found | .nixlab-retired-*) continue ;; esac
          printf '%s\n' "$f"
        done
      }
      is_empty() { [ ! -d "$1" ] || [ -z "$(entries "$1")" ]; }
      # wipe <dir> [all]: its entries (all: its set-aside data too).
      wipe() {
        for f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
          [ -e "$f" ] || [ -L "$f" ] || continue
          case ''${f##*/} in lost+found) continue ;; .nixlab-retired-*) [ "''${2:-}" = all ] || continue ;; esac
          rm -rf "$f"
        done
      }

      # repo_exists <repo>: 0 it does, 1 it doesn't, 2 can't tell. Only
      # restic's exit 10 ("repository does not exist", since restic 0.17:
      # its config is positively missing, S3's NoSuchKey) is "doesn't": any
      # other failure (Access Denied, wrong keys, S3 unreachable, a timeout,
      # an error it doesn't know) can't tell, though restic adds "Is there
      # a repository at the following location?" to them too. Taking one
      # for "none" would start an app empty while its data is elsewhere.
      repo_exists() {
        rc=0
        err=$(restic -r "$1" cat config 2>&1 >/dev/null </dev/null) || rc=$?
        case $rc in
          0) return 0 ;;
          10) return 1 ;;
        esac
        printf '%s\n' "$err" >&2
        return 2
      }
      # ensure_repo <repo>: it exists, or is created; 1 it can't be (said).
      ensure_repo() {
        erc=0
        repo_exists "$1" || erc=$?
        [ "$erc" != 2 ] || return 1
        if [ "$erc" = 1 ] && ! ierr=$(restic -r "$1" init 2>&1 >/dev/null </dev/null); then
          # Created meanwhile (by the other side): fine.
          if repo_exists "$1" 2>/dev/null; then return 0; fi
          say "can't create the repository $1: $ierr"
          return 1
        fi
      }
      # has_snapshots <repo>: 0 it has, 1 it hasn't (or doesn't exist), 2
      # can't tell (S3 down: never "none" then, or an app would start
      # empty while its data is there).
      has_snapshots() {
        hrc=0
        repo_exists "$1" || hrc=$?
        [ "$hrc" = 0 ] || return "$hrc"
        out=$(restic -r "$1" snapshots --json </dev/null 2>/dev/null) || return 2
        case $out in *'"id"'*) return 0 ;; esac
        return 1
      }

      # read_marker: the latest marker in m_*; 0 there's one, 1 none, 2 it
      # can't be read.
      read_marker() {
        m_side="" m_from="" m_id="" m_taken="" m_snaps=""
        rc=0
        repo_exists "$marker" || rc=$?
        [ "$rc" = 0 ] || return "$rc"
        if ! out=$(restic -r "$marker" dump latest /marker </dev/null 2>/dev/null); then
          src=0
          has_snapshots "$marker" || src=$?
          if [ "$src" = 1 ]; then return 1; fi
          return 2
        fi
        while IFS='=' read -r k v; do
          case $k in
            side) m_side=$v ;;
            from) m_from=$v ;;
            id) m_id=$v ;;
            taken) m_taken=$v ;;
            snap) m_snaps="$m_snaps$v
      " ;;
          esac
        done <<EOF
      $out
      EOF
        [ -n "$m_side" ] || return 1
      }
      # write_marker <side> <from> <id> <taken> <snaps>
      write_marker() {
        ensure_repo "$marker" || return 1
        {
          printf 'side=%s\nfrom=%s\nid=%s\ntaken=%s\ntime=%s\n' "$1" "$2" "$3" "$4" "$(now)"
          printf '%s\n' "$5" | while IFS= read -r s; do
            if [ -n "$s" ]; then printf 'snap=%s\n' "$s"; fi
          done
        } | restic -r "$marker" backup --host "$host" --tag nixlab-handover --stdin --stdin-filename marker >/dev/null
      }

      # snapshot <dir> <repo> <exclusions>: its id. Its contents at the
      # snapshot's root, as VolSync's (so either side, and nixlab-restore,
      # restores it), but what's excluded ("*": all of it but a
      # conversion's dump).
      snapshot() {
        ensure_repo "$base/$2" || return 1
        d=$1 r=$2 x=$3
        set -- .
        if [ "$x" = "*" ]; then
          set -- .nixlab-convert
        else
          for p in $x; do set -- "$@" --exclude "$d/$p"; done
        fi
        out=$(cd "$d" && restic -r "$base/$r" backup --host "$host" --tag nixlab-handover --json "$@" </dev/null) || return 1
        id=""
        while IFS= read -r line; do
          case $line in
            *'"snapshot_id"'*)
              rest=''${line#*'"snapshot_id"'}
              rest=''${rest#*'"'}
              id=''${rest%%'"'*}
              ;;
          esac
        done <<EOF
      $out
      EOF
        [ -n "$id" ] || return 1
        printf '%s\n' "$id"
      }

      # What the paths hold: live (data of their own), stamped (retired,
      # $stamp_id), or neither (empty, or a restore that didn't finish).
      classify() {
        live=0 stamped=0 stamp_id=""
        while IFS='|' read -r dir repo owner excl conv; do
          [ -n "$dir" ] || continue
          [ -d "$dir" ] || continue
          if [ -e "$dir/$stampfile" ]; then
            stamped=1
            stamp_id=$(cat "$dir/$stampfile")
          elif [ -e "$dir/.nixlab-restoring" ]; then
            :
          elif ! is_empty "$dir"; then
            live=1
          fi
        done <<EOF
      $paths
      EOF
      }

      # dir_of <repo>: the path here whose repository it is.
      dir_of() {
        while IFS='|' read -r dir repo owner excl conv; do
          if [ -n "$dir" ] && [ "$repo" = "$1" ]; then
            printf '%s|%s|%s\n' "$dir" "$owner" "$conv"
            return 0
          fi
        done <<EOF
      $paths
      EOF
        return 1
      }

      # own <dir> <owner>
      own() {
        case $2 in
          "") ;;
          systemd) chown 0:0 "$1" ;;
          *) chown -R "$2" "$1" ;;
        esac
      }

      # The marker's snapshots into the (empty or retired) paths here; the
      # marker taken.
      restore() {
        say "restoring handover $m_id from $m_from"
        while IFS='|' read -r dir repo owner excl conv; do
          [ -n "$dir" ] || continue
          mkdir -p "$dir"
          if [ -e "$dir/$stampfile" ]; then
            sid=$(cat "$dir/$stampfile")
            if [ "$keep" = 1 ]; then
              say "setting the old data in $dir aside, in .nixlab-retired-$sid/ (keepOldData)"
              mkdir -p "$dir/.nixlab-retired-$sid"
              entries "$dir" | while IFS= read -r f; do mv "$f" "$dir/.nixlab-retired-$sid/"; done
            else
              say "deleting the old data in $dir (keepOldData = false)"
              wipe "$dir"
            fi
          elif [ -e "$dir/.nixlab-restoring" ]; then
            # An earlier restore that didn't finish.
            wipe "$dir"
          fi
          : > "$dir/.nixlab-restoring"
        done <<EOF
      $paths
      EOF
        while IFS=: read -r repo id; do
          [ -n "$repo" ] || continue
          if ! found=$(dir_of "$repo"); then
            say "the handover has $repo, which isn't one of this side's volumes"
            return 1
          fi
          IFS='|' read -r dir owner conv <<EOF2
      $found
      EOF2
          restic -r "$base/$repo" restore "$id" --target "$dir" </dev/null
          # A conversion's dump: loaded here (natively), or by its own
          # container after this one (on Kubernetes: it owns it then).
          if [ "$conv" = 1 ] && [ -d "$dir/.nixlab-convert" ] && [ "$has_load" = 1 ]; then
            say "loading the converted data in $dir"
            (cd "$dir" && load_here)
            rm -rf "$dir/.nixlab-convert"
          fi
          own "$dir" "$owner"
        done <<EOF
      $m_snaps
      EOF
        # The marker first: if it can't be written, the run fails, and the
        # next one restores again (the paths are still being restored, not
        # data of their own: no conflict).
        ${
          opt (has "takeover_before") "mark takeover_before \"$m_id\"\n"
          + opt (has "takeover_after") "mark takeover_after \"$m_id\"\n"
        }write_marker "$place" "$m_from" "$m_id" 1 "$m_snaps"
        finish
        report restored "$m_id"
        say "restored handover $m_id"
      }

      # present: the marker says the data lives here (written once, so the
      # other side, if the app goes there, knows to wait for it). The app
      # starts anyway (its data is here), but a marker that can't be
      # written is a failed run (nixlab_handover_failed, a retry file): the
      # next run writes it.
      present() {
        if write_marker "$place" "$place" "$(date -u +%Y%m%dT%H%M%SZ)-$place" 1 ""; then return 0; fi
        say "FAILED: can't write the handover marker (it says where the data lives): starting with the data here, the next run writes it"
        failed=1
        if [ -n "$status_dir" ]; then
          { mkdir -p "$status_dir" && touch "$status_dir/$app.$role.retry"; } 2>/dev/null || true
        fi
        report failed marker-write
        return 1
      }

      # finish: what a restore or a reclaim leaves once its marker is
      # written (if it stopped right after it: the next run, "taken").
      finish() {
        while IFS='|' read -r dir repo owner excl conv; do
          [ -n "$dir" ] || continue
          rm -f "$dir/.nixlab-restoring"
          if [ -n "$m_id" ] && [ -e "$dir/$stampfile" ] && [ "$(cat "$dir/$stampfile")" = "$m_id" ]; then rm -f "$dir/$stampfile"; fi
        done <<EOF
      $paths
      EOF
      }

      # look: what the takeover does now ($act), from the marker and the
      # paths; for "wait", why ($why).
      look() {
        mrc=0
        read_marker || mrc=$?
        classify
        act="" why=""
        if [ "$mrc" = 0 ] && [ "$m_side" = "$place" ] && [ "$m_taken" != 1 ]; then
          if [ "$live" = 1 ]; then act=conflict; else act=restore; fi
        # This place handed it over and it was never taken: keep it here.
        elif [ "$mrc" = 0 ] && [ "$m_side" != "$place" ] && [ "$m_taken" != 1 ] && [ "$stamped" = 1 ] && [ "$stamp_id" = "$m_id" ]; then
          act=reclaim
        elif [ "$live" = 1 ]; then
          if [ "$mrc" = 0 ] && [ "$m_side" != "$place" ]; then act=older; else act=here; fi
        elif [ "$mrc" = 0 ] && [ "$m_side" = "$place" ]; then
          act=taken
        # Empty here: is the app's data somewhere else?
        elif [ "$mrc" = 0 ]; then
          act=wait why=retire-pending
        elif [ "$mrc" = 2 ]; then
          act=wait why=marker-unreadable
        else
          # No marker: its backups (or the old native layout's) mean its
          # data lives elsewhere.
          brc=1
          repos=$(printf '%s' "$paths" | while IFS='|' read -r dir repo owner excl conv; do
            if [ -n "$repo" ]; then printf '%s\n' "$base/$repo"; fi
          done)
          while IFS= read -r r; do
            [ -n "$r" ] || continue
            src=0
            has_snapshots "$r" || src=$?
            if [ "$src" = 0 ]; then brc=0; elif [ "$src" = 2 ] && [ "$brc" = 1 ]; then brc=2; fi
          done <<EOF
      $repos
      $old
      EOF
          case $brc in
            0) act=wait why=backups-without-marker ;;
            2) act=wait why=backups-unreadable ;;
            *) act=new ;;
          esac
        fi
      }

      explain() {
        case $1 in
          retire-pending) echo "the marker says its data is on $m_side, which hasn't handed it over yet" ;;
          marker-unreadable) echo "the handover marker can't be read (S3 unreachable, or wrong keys?)" ;;
          backups-without-marker) echo "it has backups but no marker: its data is likely on $other" ;;
          backups-unreadable) echo "its backups can't be read (S3 unreachable, or wrong keys?)" ;;
          *) echo "$1" ;;
        esac
      }

      takeover() {
        start=$(now) held=0 delay=$poll said=""
        while :; do
          look
          case $act in
            restore)
              waiting=0
              restore
              return 0
              ;;
            conflict)
              conflict=1 waiting=0
              report conflict "$m_id"
              say "CONFLICT: handover $m_id from $m_from is waiting for this side, but its paths already have data of their own: not restoring over it, and not starting. Keep this side's data: delete the other side's (or set fresh). Keep the other side's: empty these paths. (docs: Switching an app between Kubernetes and native)"
              exit 3
              ;;
            reclaim)
              # The marker first, then the stamps go: if it can't be
              # written, the next run reclaims again.
              write_marker "$place" "$place" "$m_id" 1 ""
              finish
              report reclaimed "$m_id"
              say "handover $m_id to $m_side was never taken: keeping the data here"
              return 0
              ;;
            older)
              conflict=1 waiting=0
              report conflict "$m_id"
              say "CONFLICT: its data was handed over to $m_side ($m_id), but this side has data of its own, older than that: not starting on it. Keep the newer data: empty these paths (the other side hands it over). Keep these: delete the marker repository $marker. (docs: Switching an app between Kubernetes and native)"
              exit 3
              ;;
            here)
              if [ "$mrc" = 2 ]; then say "can't read the handover marker: starting with the data here"; fi
              if [ "$mrc" = 1 ] && ! present; then return 0; fi
              report ok
              return 0
              ;;
            taken)
              finish
              report ok "taken $m_id"
              return 0
              ;;
            new)
              waiting=0
              if present; then report ok new; fi
              return 0
              ;;
          esac
          # Wait: never start empty while the data may be elsewhere.
          waiting=1 reason=$why
          if [ "$why" != "$said" ]; then
            if [ "$held" = 1 ]; then report held "$why"; else report waiting "$why"; fi
            say "no data here, and not starting empty: $(explain "$why"). Waiting for it."
            said=$why
          fi
          if [ "$held" = 0 ] && [ $(($(now) - start)) -ge "$wait" ]; then
            held=1
            report held "$why"
            say "HELD after $wait seconds: $(explain "$why"). Not starting the app EMPTY: it starts once its data comes (or with data you restore into these paths, or with apps.<name>.fresh = true). docs: Switching an app between Kubernetes and native"
            if [ "$hold_exit" = 1 ]; then exit 4; fi
          fi
          sleep "$delay"
          if [ "$held" = 1 ] && [ "$delay" -lt 300 ]; then
            delay=$((delay * 2))
            if [ "$delay" -gt 300 ]; then delay=300; fi
          fi
        done
      }

      # keepOldData = false: the retired data goes once the other side has
      # taken it.
      drop_taken() {
        deadline=$(($(now) + delete_wait))
        while :; do
          mrc=0
          read_marker || mrc=$?
          if [ "$mrc" = 0 ] && [ "$m_id" = "$stamp_id" ] && [ "$m_side" != "$place" ] && [ "$m_taken" = 1 ]; then
            while IFS='|' read -r dir repo owner excl conv; do
              if [ -n "$dir" ] && [ -e "$dir/$stampfile" ]; then wipe "$dir" all; rm -f "$dir/$stampfile"; fi
            done <<EOF
      $paths
      EOF
            say "deleted the data handed over in $stamp_id (keepOldData = false)"
            return 0
          fi
          [ "$(now)" -lt "$deadline" ] || return 0
          sleep "$poll"
        done
      }

      retire() {
        if [ "$settle" -gt 0 ]; then sleep "$settle"; fi
        classify
        if [ "$live" = 0 ]; then${opt (here "retire_after") "\n  pending retire_after"}
          if [ "$stamped" = 1 ] && [ "$keep" = 0 ]; then drop_taken; fi
          report ok "''${stamp_id:-nothing here}"
          return 0
        fi
        id="$(date -u +%Y%m%dT%H%M%SZ)-$place"
        snaps=""${opt (here "retire_before") "\nhook_retire_before \"\""}
        while IFS='|' read -r dir repo owner excl conv; do
          [ -n "$dir" ] || continue${opt (hooks' != { }) "\n  rm -f \"$dir\"/.nixlab-hook-*"}
          if ${opt anyLocal "[ -n \"$repo\" ] && "}! is_empty "$dir"; then
            # The conversion's dump, of the data at rest (here, or by its
            # own container before this one: on Kubernetes).
            if [ "$conv" = 1 ] && [ "$has_dump" = 1 ]; then
              say "dumping the data in $dir for its conversion"
              rm -rf "$dir/.nixlab-convert"
              mkdir -p "$dir/.nixlab-convert"
              (cd "$dir" && dump_here)
            fi
            sid=$(snapshot "$dir" "$repo" "$excl")
            snaps="$snaps$repo:$sid
      "
          fi
        done <<EOF
      $paths
      EOF
        write_marker "$handto" "$place" "$id" 0 "$snaps"
        while IFS='|' read -r dir repo owner excl conv; do
          if [ -n "$dir" ] && [ -d "$dir" ]; then
            rm -rf "$dir/.nixlab-convert"
            printf '%s\n' "$id" > "$dir/$stampfile"${opt (has "retire_after") "\n    printf '%s\\n' \"$id\" > \"$dir/.nixlab-hook-retire_after\""}
          fi
        done <<EOF
      $paths
      EOF
        stamp_id=$id
        report retired "$id"
        say "handed over to $handto: $id"${opt (here "retire_after") "\npending retire_after"}
        if [ "$keep" = 0 ]; then drop_taken; fi
      }

      ${hooksBlock}${main}
    '';

  # A hook's environment variable for a volume: VOLUME_<NAME>, its name in
  # capitals, anything not a letter or digit an underscore.
  volumeVar =
    v:
    "VOLUME_"
    + lib.toUpper (lib.stringAsChars (c: if builtins.match "[A-Za-z0-9]" c != null then c else "_") v);
}
