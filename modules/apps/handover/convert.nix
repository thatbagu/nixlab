# Conversions: an override's `convert`, for an app's data that isn't the
# same files on both sides (modules/apps/handover).
{ lib, stamp }:

rec {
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
  #   toKubernetes, toNative, "<from>-><to>" (a switch: "native->chart")
  #             { dump; load; exclude; }: one direction's (or switch's) own,
  #             over the ones above (toKubernetes: dumped natively, loaded
  #             on Kubernetes); a switch's wins over its direction's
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
  # A conversion as one switch runs it ("native->chart": pairOf): its
  # own dump, load and exclude, else its direction's, else the shared ones
  # (none: "", [ ]).
  convertFor =
    convert: pair:
    if convert == null then
      null
    else
      let
        to = if lib.hasSuffix "->native" pair then "toNative" else "toKubernetes";
        d = convert.${pair} or convert.${to} or { };
      in
      convert
      // {
        dump = d.dump or convert.dump or "";
        load = d.load or convert.load or "";
        exclude = d.exclude or convert.exclude or [ ];
        packages = convert.packages or (_: [ ]);
      };

  # An app's hooks (an override's `hooks`) as one side runs them:
  # { retire_before = "<shell>"; ... }, those it has there. A hook is a
  # string (both sides) or { native; kubernetes; }.
  hookPoints = [
    "retire_before"
    "retire_after"
    "takeover_before"
    "takeover_after"
  ];
  hooksOn =
    side: hooks:
    let
      at =
        p:
        let
          parts = lib.splitString "_" p;
          v = (hooks.${lib.head parts} or { }).${lib.last parts} or "";
        in
        if builtins.isString v then
          v
        else if lib.isDerivation v then
          toString v
        else
          toString (v.${side} or "");
    in
    if hooks == null then { } else lib.filterAttrs (_: s: s != "") (lib.genAttrs hookPoints at);

  # The helpers an override file gets as `handover` (handover.sqlite { ... },
  # handover.postgres { ... }). `images`: nixlab's pinned images.
  helpers = images: {
    # SQLite databases (their files, relative to the volume's data
    # directory) as SQL: the same database on both sides, whatever the
    # file's format or version. On Kubernetes an image with sqlite3 is
    # needed (`image`; none is pinned yet).
    sqlite =
      {
        volume,
        files,
        image ?
          images.sqlite or (throw "handover.sqlite: give an image with sqlite3 for Kubernetes (image = ...)"),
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
              ${lib.optionalString (
                (d.owner or "") != "" && d.owner != "systemd"
              ) ''chown -R ${e d.owner} "$d"''}
            fi
          ''
      ) dirs}
    '';
}
