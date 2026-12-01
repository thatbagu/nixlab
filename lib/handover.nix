# The declarative runtime switch: how an app's data goes with it when its
# `runtime` changes (docs/catalog-entries.md, "Switching an app between
# Kubernetes and native"). Pure: names and shell scripts, no settings.
#
# Both runtimes keep an app's data in the same restic repositories, one per
# state path, named after its volume on Kubernetes:
# <base>/<namespace>-<app>-<path as name> (VolSync's per-volume repository,
# and natively the same one for the same data). Next to them, a marker
# repository, <base>/<namespace>-<app>.handover, says where the data goes:
# its latest snapshot is one file, /marker, of key=value lines:
#   side=<runtime>     the side it's handed over to
#   from=<runtime>     the side that handed it over
#   id=<time>-<from>   this handover
#   taken=0|1          1 once that side has restored it
#   time=<unix time>
#   snap=<repository>:<snapshot id>   one per state path with data
# (A restic repository rather than a plain object: both sides already have
# restic and its keys, and an append-only key can write it.)
#
# The build can't know an app's history, so both scripts run every time and
# act only when their conditions hold:
#   retire     the side NOT selected, while it still has the app's data: a
#              final snapshot of each path, the marker (side = the other
#              runtime), and a stamp file in each path (.nixlab-retired,
#              holding the handover's id) so it's never handed over twice;
#   takeover   the selected side, before the app starts: with a marker for
#              it not taken yet, restores its snapshots, but only into
#              EMPTY paths (or retired ones: their old data is set aside in
#              .nixlab-retired-<id>/, or deleted with keepOldData = false);
#              live data with a pending marker is a conflict: it refuses to
#              start (exit 3). With empty paths and the data elsewhere (the
#              marker points away, or there are backups but no marker), it
#              waits for the other side's retire, up to `wait` seconds,
#              then starts empty, loudly. With data of its own (or a new
#              app) and no marker, it writes one saying the data lives
#              here (side = this runtime, taken), so the other side knows
#              to wait for it if the app goes there; data of its own while
#              the marker says it went to the other side is a conflict too
#              (it's older than what the other side took).
{ lib }:

let
  names = import ./names.nix { inherit lib; };
in
rec {
  # A state path's volume claim on Kubernetes (webApp's: "<app>-<path as
  # name>", as a DNS label), and its restic repository in both runtimes,
  # given the path as it is on Kubernetes.
  claimOf = name: path: names.dnsLabel "${name}-${names.pathName path}";
  repoOf =
    {
      namespace,
      name,
      path,
    }:
    "${namespace}-${claimOf name path}";
  # The marker repository, next to them (a dot: no volume's repository is
  # named so).
  markerOf = { namespace, name }: "${namespace}-${name}.handover";
  # Natively, before per-path repositories: one per app, every path in it
  # (their absolute paths). Still read: its snapshots count as the app's
  # data being somewhere (takeover waits for it).
  oldRepoOf = { namespace, name }: "${namespace}-${name}";

  # How long a takeover waits for the other side, by default.
  waitSeconds = 1800;
  # The file a retired path is stamped with.
  stamp = ".nixlab-retired";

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
      # [ { dir; repo; } ]: each state path here, and its repository.
      paths,
      # The old native layout's repository (oldRepoOf), or null.
      oldRepo ? null,
      keepOldData ? true,
      wait ? waitSeconds,
      # Between two looks at the marker.
      poll ? 15,
      # retire: seconds to wait first (on Kubernetes the app's pod may
      # still be stopping), and with keepOldData = false how long to wait
      # for the takeover before leaving the data (a later run deletes it).
      settle ? 0,
      deleteWait ? 0,
      # What a restored path is given to: "" (as restored), "systemd" (the
      # directory to root, so systemd hands a StateDirectory= to its
      # service recursively, a DynamicUser's too), or "<user>:<group>"
      # (chown -R).
      owner ? "",
      # Where to write textfile metrics (handover-<app>-<role>.prom) and a
      # status line (<app>.<role>), or "".
      metricsDir ? "",
      statusDir ? "",
    }:
    let
      other = if side == "native" then "kubernetes" else "native";
      e = lib.escapeShellArg;
    in
    assert lib.elem role [
      "retire"
      "takeover"
    ];
    ''
      set -eu
      app=${e app} side=${e side} other=${e other} role=${e role}
      base=${e base}
      marker="$base"/${e marker}
      old=${e (if oldRepo == null then "" else "${base}/${oldRepo}")}
      keep=${if keepOldData then "1" else "0"} wait=${toString wait} poll=${toString poll}
      settle=${toString settle} delete_wait=${toString deleteWait}
      owner=${e owner} metrics=${e metricsDir} status_dir=${e statusDir}
      stampfile=${e stamp}
      # Each state path here and its repository.
      paths=${e (lib.concatMapStrings (p: "${p.dir}|${p.repo}\n") paths)}
      host=volsync

      say() { printf 'nixlab handover %s %s (%s): %s\n' "$role" "$app" "$side" "$*" >&2; }
      now() { date +%s; }

      waiting=0 conflict=0 timedout=0
      # report <state> [<detail>]: the status line and the metrics.
      report() {
        if [ -n "$status_dir" ]; then
          mkdir -p "$status_dir"
          printf '%s %s %s %s\n' "$app" "$role" "$1" "''${2:-}" > "$status_dir/$app.$role"
        fi
        if [ -n "$metrics" ]; then
          mkdir -p "$metrics"
          l="app=\"$app\",side=\"$side\",role=\"$role\""
          {
            echo "nixlab_handover_waiting{$l} $waiting"
            echo "nixlab_handover_conflict{$l} $conflict"
            echo "nixlab_handover_timeout{$l} $timedout"
            echo "nixlab_handover_last_run_timestamp_seconds{$l} $(now)"
          } > "$metrics/handover-$app-$role.prom.tmp"
          mv "$metrics/handover-$app-$role.prom.tmp" "$metrics/handover-$app-$role.prom"
        fi
      }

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

      # repo_exists <repo>: 0 it does, 1 it doesn't, 2 can't tell (S3 down,
      # wrong keys).
      repo_exists() {
        rc=0
        err=$(restic -r "$1" cat config 2>&1 >/dev/null </dev/null) || rc=$?
        if [ "$rc" = 0 ]; then return 0; fi
        case "$rc:$err" in 10:* | *"does not exist"* | *"Is there a repository"*) return 1 ;; esac
        printf '%s\n' "$err" >&2
        return 2
      }
      ensure_repo() {
        rc=0
        repo_exists "$1" || rc=$?
        if [ "$rc" = 1 ]; then restic -r "$1" init </dev/null >/dev/null; rc=0; fi
        [ "$rc" = 0 ]
      }
      has_snapshots() {
        out=$(restic -r "$1" snapshots --json </dev/null 2>/dev/null) || return 1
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
          if has_snapshots "$marker"; then return 2; fi
          return 1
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

      # snapshot <dir> <repo>: its id. Its contents at the snapshot's root,
      # as VolSync's (so either side, and nixlab-restore, restores it).
      snapshot() {
        ensure_repo "$base/$2" || return 1
        out=$(cd "$1" && restic -r "$base/$2" backup --host "$host" --tag nixlab-handover --json . </dev/null) || return 1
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
        while IFS='|' read -r dir repo; do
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
        while IFS='|' read -r dir repo; do
          if [ -n "$dir" ] && [ "$repo" = "$1" ]; then
            printf '%s\n' "$dir"
            return 0
          fi
        done <<EOF
      $paths
      EOF
        return 1
      }

      own() {
        case $owner in
          "") ;;
          systemd) chown 0:0 "$1" ;;
          *) chown -R "$owner" "$1" ;;
        esac
      }

      # The marker's snapshots into the (empty or retired) paths here; the
      # marker taken.
      restore() {
        say "restoring handover $m_id from $m_from"
        while IFS='|' read -r dir repo; do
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
          if ! dir=$(dir_of "$repo"); then
            say "the handover has $repo, which isn't one of this side's paths"
            return 1
          fi
          restic -r "$base/$repo" restore "$id" --target "$dir" </dev/null
          own "$dir"
        done <<EOF
      $m_snaps
      EOF
        while IFS='|' read -r dir repo; do
          if [ -n "$dir" ]; then rm -f "$dir/.nixlab-restoring"; fi
        done <<EOF
      $paths
      EOF
        write_marker "$side" "$m_from" "$m_id" 1 "$m_snaps"
        report restored "$m_id"
        say "restored handover $m_id"
      }

      # present: the marker says the data lives here (written once, so the
      # other side, if the app goes there, knows to wait for it).
      present() {
        if ! write_marker "$side" "$side" "$(date -u +%Y%m%dT%H%M%SZ)-$side" 1 ""; then
          say "can't write the handover marker (it says where the data lives)"
        fi
      }

      takeover() {
        mrc=0
        read_marker || mrc=$?
        classify
        if [ "$mrc" = 0 ] && [ "$m_side" = "$side" ] && [ "$m_taken" != 1 ]; then
          if [ "$live" = 1 ]; then
            conflict=1
            report conflict "$m_id"
            say "CONFLICT: handover $m_id from $m_from is waiting for this side, but its paths already have data of their own: not restoring over it, and not starting. Keep this side's data: delete the other side's (or set fresh). Keep the other side's: empty these paths. (docs: Switching an app between Kubernetes and native)"
            exit 3
          fi
          restore
          return 0
        fi
        # This side handed it over and it was never taken: keep it here.
        if [ "$mrc" = 0 ] && [ "$m_side" = "$other" ] && [ "$m_taken" != 1 ] && [ "$stamped" = 1 ] && [ "$stamp_id" = "$m_id" ]; then
          while IFS='|' read -r dir repo; do
            if [ -n "$dir" ]; then rm -f "$dir/$stampfile"; fi
          done <<EOF
      $paths
      EOF
          write_marker "$side" "$side" "$m_id" 1 ""
          report reclaimed "$m_id"
          say "handover $m_id to $other was never taken: keeping the data here"
          return 0
        fi
        if [ "$live" = 1 ]; then
          if [ "$mrc" = 0 ] && [ "$m_side" = "$other" ]; then
            conflict=1
            report conflict "$m_id"
            say "CONFLICT: its data was handed over to $other ($m_id), but this side has data of its own, older than that: not starting on it. Keep the newer data: empty these paths (the other side hands it over). Keep these: delete the marker repository $marker. (docs: Switching an app between Kubernetes and native)"
            exit 3
          fi
          if [ "$mrc" = 2 ]; then say "can't read the handover marker: starting with the data here"; fi
          if [ "$mrc" = 1 ]; then present; fi
          report ok
          return 0
        fi
        if [ "$mrc" = 0 ] && [ "$m_side" = "$side" ]; then
          report ok "taken $m_id"
          return 0
        fi
        # Empty here: is the app's data somewhere else?
        expect=0
        if [ "$mrc" != 1 ]; then
          expect=1
        else
          while IFS='|' read -r dir repo; do
            if [ -n "$repo" ] && has_snapshots "$base/$repo"; then expect=1; fi
          done <<EOF
      $paths
      EOF
          if [ -n "$old" ] && has_snapshots "$old"; then expect=1; fi
        fi
        if [ "$expect" = 0 ]; then
          present
          report ok new
          return 0
        fi
        waiting=1
        report waiting
        say "no data here, and the app's data is elsewhere: waiting up to $wait seconds for the other side to hand it over"
        deadline=$(($(now) + wait))
        while [ "$(now)" -lt "$deadline" ]; do
          sleep "$poll"
          mrc=0
          read_marker || mrc=$?
          if [ "$mrc" = 0 ] && [ "$m_side" = "$side" ] && [ "$m_taken" != 1 ]; then
            waiting=0
            restore
            return 0
          fi
        done
        waiting=0 timedout=1
        report timeout
        say "TIMED OUT: no handover came within $wait seconds: starting EMPTY (the data stays on the other side and in its backups; docs: Switching an app between Kubernetes and native)"
      }

      # keepOldData = false: the retired data goes once the other side has
      # taken it.
      drop_taken() {
        deadline=$(($(now) + delete_wait))
        while :; do
          mrc=0
          read_marker || mrc=$?
          if [ "$mrc" = 0 ] && [ "$m_id" = "$stamp_id" ] && [ "$m_side" = "$other" ] && [ "$m_taken" = 1 ]; then
            while IFS='|' read -r dir repo; do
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
        if [ "$live" = 0 ]; then
          if [ "$stamped" = 1 ] && [ "$keep" = 0 ]; then drop_taken; fi
          report ok "''${stamp_id:-nothing here}"
          return 0
        fi
        id="$(date -u +%Y%m%dT%H%M%SZ)-$side"
        snaps=""
        while IFS='|' read -r dir repo; do
          [ -n "$dir" ] || continue
          if ! is_empty "$dir"; then
            sid=$(snapshot "$dir" "$repo")
            snaps="$snaps$repo:$sid
      "
          fi
        done <<EOF
      $paths
      EOF
        write_marker "$other" "$side" "$id" 0 "$snaps"
        while IFS='|' read -r dir repo; do
          if [ -n "$dir" ] && [ -d "$dir" ]; then printf '%s\n' "$id" > "$dir/$stampfile"; fi
        done <<EOF
      $paths
      EOF
        stamp_id=$id
        report retired "$id"
        say "handed over to $other: $id"
        if [ "$keep" = 0 ]; then drop_taken; fi
      }

      "$role"
    '';
}
