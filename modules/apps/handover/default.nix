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
#
# Split by concern: volumes.nix (names, an app's volumes), convert.nix
# (conversions and their helpers, the per-volume convert script), script.nix
# (the takeover/retire shell script), validate.nix (a chart's claims).
{ lib, names }:

let
  volumes = import ./volumes.nix { inherit lib names; };

  # How long a takeover waits for the other side, by default.
  waitSeconds = 1800;
  # The file a retired path is stamped with.
  stamp = ".nixlab-retired";

  convert = import ./convert.nix { inherit lib stamp; };
  validate = import ./validate.nix { inherit lib; };
  scriptLib = import ./script.nix { inherit lib stamp waitSeconds; };
in
volumes
// convert
// validate
// {
  inherit waitSeconds stamp;
}
// scriptLib
