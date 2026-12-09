# The declarative runtime switch: how an app's data goes with it when its
# `runtime` changes (docs/catalog-entries.md, "Switching an app between
# Kubernetes and native"). Pure: names, an app's volumes, the conversions'
# helpers and the shell script, no settings.
#
# An app's data is its volumes: logical, each with its path on either side
# (volumes.<v> = { size; native; kubernetes; }). Both runtimes keep a
# volume's data in the same restic repository, <base>/<namespace>-<app>-<v>
# (VolSync's for its claim, <app>-<v>, on Kubernetes, and natively the same
# one for the same data). Next to them, a marker repository,
# <base>/<namespace>-<app>.handover, says where the data goes: its latest
# snapshot is one file, /marker, of key=value lines:
#   side=<runtime>     the side it's handed over to
#   from=<runtime>     the side that handed it over
#   id=<time>-<from>   this handover
#   taken=0|1          1 once that side has restored it
#   time=<unix time>
#   snap=<repository>:<snapshot id>   one per volume with data
# (A restic repository rather than a plain object: both sides already have
# restic and its keys, and an append-only key can write it.)
#
# The build can't know an app's history, so both scripts run every time and
# act only when their conditions hold:
#   retire     the side NOT selected, while it still has the app's data: a
#              final snapshot of each volume (a conversion's dump first,
#              when it has one), the marker (side = the other runtime), and
#              a stamp file in each volume (.nixlab-retired, holding the
#              handover's id) so it's never handed over twice;
#   takeover   the selected side, before the app starts: with a marker for
#              it not taken yet, restores its snapshots (and loads a
#              conversion's dump), but only into EMPTY volumes (or retired
#              ones: their old data is set aside in .nixlab-retired-<id>/,
#              or deleted with keepOldData = false); live data with a
#              pending marker is a conflict: it refuses to start (exit 3).
#              With empty volumes and the data maybe elsewhere (the marker
#              points away, there are backups but no marker, or the marker
#              or the backups can't be read: S3 down), it waits for the
#              other side's retire, looking again and again. It never
#              starts the app empty then: after `wait` seconds it holds
#              (NixlabHandoverWaiting, with the reason), either exiting 4
#              (holdExit: natively, systemd tries again) or waiting on,
#              less often. With data of its own (or a new app) and no
#              marker, it writes one saying the data lives here (side =
#              this runtime, taken), so the other side knows to wait for it
#              if the app goes there; data of its own while the marker says
#              it went to the other side is a conflict too (it's older than
#              what the other side took).
{ lib }:

let
  names = import ../../../lib/names.nix { inherit lib; };
in
rec {
  # A volume's claim on Kubernetes ("<app>-<volume>", as a DNS label), and
  # its restic repository in both runtimes.
  claimOf = name: volume: names.dnsLabel "${name}-${volume}";
  repoOf =
    {
      namespace,
      name,
      volume,
    }:
    "${namespace}-${claimOf name volume}";
  # The marker repository, next to them (a dot: no volume's repository is
  # named so).
  markerOf = { namespace, name }: "${namespace}-${name}.handover";
  # Natively, before per-volume repositories: one per app, every path in it
  # (their absolute paths). Still read: its snapshots count as the app's
  # data being somewhere (takeover waits for it).
  oldRepoOf = { namespace, name }: "${namespace}-${name}";

  # An app's volumes with their defaults filled in, from what an entry (or a
  # nixlab.app) says, its overrides' `volumes` merged over them:
  #   size        on Kubernetes, its claim's
  #   native      its path natively (null: none, it runs only on Kubernetes)
  #   kubernetes  its path on Kubernetes (default: native's)
  #   backup      false: kept but left out of per-app backups (a database's
  #               live files, backed up as its dumps)
  #   subPath     { native; kubernetes; }: where its data is inside the
  #               volume on each side ("": the volume itself); on Kubernetes
  #               an image's container mounts that directory
  #   owner       { native; kubernetes; }: who restored data is given to
  #               (null: the default, the service's user natively, the
  #               pod's runAsUser on Kubernetes; "systemd": its
  #               StateDirectory=, to root, for systemd to give it;
  #               "<uid>:<gid>": chown -R)
  #   exclude     paths in it left out of a handover's snapshot (caches,
  #               transcodes)
  volumesOf =
    {
      volumes,
      overrides ? { },
    }:
    lib.mapAttrs (
      v: d:
      let
        o = lib.recursiveUpdate d (overrides.${v} or { });
      in
      {
        name = v;
        size = o.size or (throw "volumes.${v}: needs a size (\"1Gi\")");
        native = o.native or null;
        kubernetes = o.kubernetes or o.native or (throw "volumes.${v}: needs a path (native, kubernetes)");
        backup = o.backup or true;
        subPath = {
          native = o.subPath.native or "";
          kubernetes = o.subPath.kubernetes or "";
        };
        owner = {
          native = o.owner.native or null;
          kubernetes = o.owner.kubernetes or null;
        };
        exclude = o.exclude or [ ];
      }
    ) volumes;
  # A directory and a subPath in it.
  under = dir: sub: if sub == "" then dir else "${dir}/${sub}";
  # A volume's name from a path, for a migration from state paths: the
  # name its claim had ("/data" -> "data", "/var/lib/x" -> "var-lib-x").
  inherit (names) pathName;

  # Conversions (an override's `convert`): for data that isn't the same files
  # on both sides. The side it leaves dumps it (in the volume's directory,
  # the app stopped) into .nixlab-convert/, which its snapshot carries in
  # place of `exclude`; the side it reaches loads it from there after the
  # restore, before the app starts, and removes it.
  #   volumes   the volumes it applies to
  #   dump      shell, in the volume's data directory
  #   load      shell, in the volume's data directory
  #   exclude   what the dump replaces (left out of the snapshot)
  #   packages  pkgs -> natively, what dump and load need on PATH
  #   image     on Kubernetes, an image with them (and /bin/sh)
  convertOf =
    {
      volumes,
      dump,
      load,
      exclude ? [ ],
      packages ? _: [ ],
      image,
    }:
    {
      inherit
        volumes
        dump
        load
        exclude
        packages
        image
        ;
    };
  # The helpers an override file gets as `handover` (handover.sqlite { ... },
  # handover.postgres { ... }). `images`: nixlab's pinned images.
  helpers =
    images:
    {
      # SQLite databases (their files, relative to the volume's data
      # directory) as SQL: the same database on both sides, whatever the
      # file's format or version. On Kubernetes an image with sqlite3 is
      # needed (`image`; none is pinned yet).
      sqlite =
        {
          volume,
          files,
          image ? images.sqlite or (throw "handover.sqlite: give an image with sqlite3 for Kubernetes (image = ...)"),
        }:
        convertOf {
          volumes = [ volume ];
          inherit image;
          exclude = lib.concatMap (f: [
            f
            "${f}-wal"
            "${f}-shm"
            "${f}-journal"
          ]) files;
          packages = pkgs: [ pkgs.sqlite ];
          dump = lib.concatMapStrings (f: ''
            if [ -e ${lib.escapeShellArg f} ]; then
              mkdir -p "$(dirname .nixlab-convert/${lib.escapeShellArg f})"
              sqlite3 ${lib.escapeShellArg f} .dump > .nixlab-convert/${lib.escapeShellArg f}.sql
            fi
          '') files;
          load = lib.concatMapStrings (f: ''
            if [ -e .nixlab-convert/${lib.escapeShellArg f}.sql ]; then
              rm -f ${lib.escapeShellArg f} ${lib.escapeShellArg f}-wal ${lib.escapeShellArg f}-shm ${lib.escapeShellArg f}-journal
              sqlite3 ${lib.escapeShellArg f} < .nixlab-convert/${lib.escapeShellArg f}.sql
            fi
          '') files;
        };
      # A PostgreSQL data directory as pg_dumpall's SQL: a server is started
      # on it for the dump (as `user`, on a socket only), and a new cluster
      # is made for the load, so the two sides may run different major
      # versions or layouts. On Kubernetes, nixlab's PostgreSQL image.
      postgres =
        {
          volume,
          # Who owns the data directory on each side (the server refuses
          # to run as root).
          user ? "postgres",
          image ? images.postgres,
        }:
        convertOf {
          volumes = [ volume ];
          inherit image;
          exclude = [ "*" ];
          packages = pkgs: [
            pkgs.postgresql
            pkgs.util-linux
          ];
          dump = ''
            if [ -e PG_VERSION ]; then
              d=$(pwd) s=$(mktemp -d)
              chown ${lib.escapeShellArg user} "$s"
              as() { if command -v setpriv >/dev/null; then setpriv --reuid=${lib.escapeShellArg user} --regid=${lib.escapeShellArg user} --init-groups "$@"; else su-exec ${lib.escapeShellArg user} "$@"; fi; }
              as pg_ctl -D "$d" -w -o "-k $s -c listen_addresses=" start
              as pg_dumpall -h "$s" > .nixlab-convert/all.sql || { as pg_ctl -D "$d" -w stop; exit 1; }
              as pg_ctl -D "$d" -w stop
            fi
          '';
          load = ''
            if [ -e .nixlab-convert/all.sql ]; then
              d=$(pwd) s=$(mktemp -d)
              find . -mindepth 1 -maxdepth 1 ! -name .nixlab-convert -exec rm -rf {} +
              chown -R ${lib.escapeShellArg user} "$d" "$s"
              as() { if command -v setpriv >/dev/null; then setpriv --reuid=${lib.escapeShellArg user} --regid=${lib.escapeShellArg user} --init-groups "$@"; else su-exec ${lib.escapeShellArg user} "$@"; fi; }
              mv .nixlab-convert "$s/convert"
              as initdb -D "$d" >/dev/null
              as pg_ctl -D "$d" -w -o "-k $s -c listen_addresses=" start
              as psql -X -q -h "$s" -d postgres -f "$s/convert/all.sql" || { as pg_ctl -D "$d" -w stop; exit 1; }
              as pg_ctl -D "$d" -w stop
              mkdir .nixlab-convert
            fi
          '';
        };
    };

  # On Kubernetes, a conversion in a container of its own (its image has
  # its tools, VolSync's has restic): "dump" before the retire step (after
  # `settle`), in each of its volumes with live data (not retired, not a
  # restore that didn't finish); "load" after the takeover, in each with a
  # dump, then given to its owner. dirs: [ { dir; owner ? ""; } ].
  convertScript =
    {
      role,
      convert,
      dirs,
      settle ? 0,
    }:
    let
      e = lib.escapeShellArg;
    in
    assert lib.elem role [
      "dump"
      "load"
    ];
    ''
      set -eu
      ${lib.optionalString (settle > 0) "sleep ${toString settle}"}
      live() {
        for f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
          [ -e "$f" ] || [ -L "$f" ] || continue
          case ''${f##*/} in lost+found | .nixlab-retired-* | .nixlab-convert) continue ;; esac
          return 0
        done
        return 1
      }
      dump_here() {
        :
        ${convert.dump}
      }
      load_here() {
        :
        ${convert.load}
      }
      ${lib.concatMapStrings (
        d:
        if role == "dump" then
          ''
            d=${e d.dir}
            if [ -d "$d" ] && [ ! -e "$d/${stamp}" ] && [ ! -e "$d/.nixlab-restoring" ] && live "$d"; then
              echo "nixlab handover: dumping the data in $d for its conversion" >&2
              rm -rf "$d/.nixlab-convert"
              mkdir -p "$d/.nixlab-convert"
              (cd "$d" && dump_here)
            fi
          ''
        else
          ''
            d=${e d.dir}
            if [ -d "$d/.nixlab-convert" ]; then
              echo "nixlab handover: loading the converted data in $d" >&2
              (cd "$d" && load_here)
              rm -rf "$d/.nixlab-convert"
              ${lib.optionalString ((d.owner or "") != "" && d.owner != "systemd") ''chown -R ${e d.owner} "$d"''}
            fi
          ''
      ) dirs}
    '';

  # What's wrong with a chart app's render (its objects): its workloads must
  # mount nixlab's claims (claims: their names), and the chart make no
  # claim of its own (one ignoring the value that takes nixlab's would keep
  # its data out of backups and of the runtime switch). nixlab's claims are
  # labelled nixlab.dev/volume; a StatefulSet's volumeClaimTemplates count
  # as the names they generate for its pod 0.
  chartClaimErrors =
    {
      name,
      objects,
      claims,
    }:
    let
      workloads = lib.filter (
        o:
        lib.elem o.kind [
          "Deployment"
          "StatefulSet"
          "DaemonSet"
        ]
      ) objects;
      mountedBy =
        w:
        map (v: v.persistentVolumeClaim.claimName) (
          lib.filter (v: v ? persistentVolumeClaim) (w.spec.template.spec.volumes or [ ])
        )
        ++ map (t: "${t.metadata.name}-${w.metadata.name}-0") (w.spec.volumeClaimTemplates or [ ]);
      mounted = lib.unique (lib.concatMap mountedBy workloads);
      own = lib.filter (
        o: o.kind == "PersistentVolumeClaim" && !((o.metadata.labels or { }) ? "nixlab.dev/volume")
      ) objects;
    in
    map (c: "${name}: no workload of its chart mounts nixlab's claim ${c} (does the chart take it through the value its claims.<volume> names?)") (
      lib.subtractLists mounted claims
    )
    ++ map (c: "${name}: its chart mounts the claim ${c}, which isn't nixlab's (give it a volume, and the value that takes it: claims.<volume>)") (
      lib.subtractLists claims mounted
    )
    ++ map (o: "${name}: its chart makes a claim of its own, ${o.metadata.name} (nixlab makes an app's claims: give the chart nixlab's through claims.<volume>)") own;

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
      # [ { dir; repo; owner ? ""; exclude ? [ ]; convert ? false; } ]:
      # each volume's data directory here, its repository, who restored
      # data is given to ("": as restored; "systemd": the directory to
      # root, so systemd hands a StateDirectory= to its service
      # recursively, a DynamicUser's too; "<user>:<group>": chown -R), what
      # its snapshot leaves out, and whether the conversion is its.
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
            "${p.dir}|${p.repo}|${p.owner or ""}|${toString (p.exclude or [ ])}|${
              if p.convert or false then "1" else "0"
            }\n"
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
        write_marker "$side" "$m_from" "$m_id" 1 "$m_snaps"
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
        if write_marker "$side" "$side" "$(date -u +%Y%m%dT%H%M%SZ)-$side" 1 ""; then return 0; fi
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
        if [ "$mrc" = 0 ] && [ "$m_side" = "$side" ] && [ "$m_taken" != 1 ]; then
          if [ "$live" = 1 ]; then act=conflict; else act=restore; fi
        # This side handed it over and it was never taken: keep it here.
        elif [ "$mrc" = 0 ] && [ "$m_side" = "$other" ] && [ "$m_taken" != 1 ] && [ "$stamped" = 1 ] && [ "$stamp_id" = "$m_id" ]; then
          act=reclaim
        elif [ "$live" = 1 ]; then
          if [ "$mrc" = 0 ] && [ "$m_side" = "$other" ]; then act=older; else act=here; fi
        elif [ "$mrc" = 0 ] && [ "$m_side" = "$side" ]; then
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
          retire-pending) echo "the marker says its data is on $other, which hasn't handed it over yet" ;;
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
              write_marker "$side" "$side" "$m_id" 1 ""
              finish
              report reclaimed "$m_id"
              say "handover $m_id to $other was never taken: keeping the data here"
              return 0
              ;;
            older)
              conflict=1 waiting=0
              report conflict "$m_id"
              say "CONFLICT: its data was handed over to $other ($m_id), but this side has data of its own, older than that: not starting on it. Keep the newer data: empty these paths (the other side hands it over). Keep these: delete the marker repository $marker. (docs: Switching an app between Kubernetes and native)"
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
          if [ "$mrc" = 0 ] && [ "$m_id" = "$stamp_id" ] && [ "$m_side" = "$other" ] && [ "$m_taken" = 1 ]; then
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
        if [ "$live" = 0 ]; then
          if [ "$stamped" = 1 ] && [ "$keep" = 0 ]; then drop_taken; fi
          report ok "''${stamp_id:-nothing here}"
          return 0
        fi
        id="$(date -u +%Y%m%dT%H%M%SZ)-$side"
        snaps=""
        while IFS='|' read -r dir repo owner excl conv; do
          [ -n "$dir" ] || continue
          if ! is_empty "$dir"; then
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
        write_marker "$other" "$side" "$id" 0 "$snaps"
        while IFS='|' read -r dir repo owner excl conv; do
          if [ -n "$dir" ] && [ -d "$dir" ]; then
            rm -rf "$dir/.nixlab-convert"
            printf '%s\n' "$id" > "$dir/$stampfile"
          fi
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
