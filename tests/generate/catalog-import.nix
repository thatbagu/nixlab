# A generated VM test for the catalog import contract (docs/catalog-
# entries-writing.md, "The import section"): a fixture laid out at a
# recognized image's own in-container path (lib/catalog/import.nix's path
# mapping, read from the entry itself here, never a path written by hand),
# copied into nixlab's native volume, then the entry's own native module
# started on it - proving the path mapping an entry declares (or gets by
# default) really is where its data lives. One machine, native only (no
# Kubernetes, no gateway: the app's own port, straight on localhost).
#
# Implemented here for any entry with a NixOS form and exactly one volume
# worth proving this way (an entry with more than one, e.g. Nextcloud's and
# Immich's own PostgreSQL alongside their files: that one, its database
# carried its own way, meta.dbRestore - docs/catalog-entries-writing.md).
# tests/vm/ instantiates it for every entry whose own import recognizes
# more than just its pinned image, or whose default mapping was never
# proven either (PLAN.md Phase M1b): Vaultwarden, Navidrome, Forgejo,
# Jellyfin, Nextcloud, Uptime Kuma, Immich, Home Assistant, Audiobookshelf.
# Signal Proxy and Telegram Proxy have no volumes of their own (nothing to
# import), so neither gets one.
{
  lib,
  pkgs,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
}:

{
  # The catalog entry's name.
  name,
  # Its one volume's name.
  volume,
  # A file already there once the app first answers (relative to the
  # volume's native path), real data of its own (e.g. a key it generates,
  # not a file this test invents): proves the same data, not just a file
  # of the same name, came across the import.
  marker,
  # false when the app itself rewrites the marker's own content at every
  # start (e.g. Immich's own mount-check files, Audiobookshelf's database,
  # ANALYZE'd fresh each time: found in CI, a real byte-for-byte difference
  # with nothing to do with the import), so its hash before and after
  # can't be compared: only that it's still there, not empty, and the
  # entry's own `check` (below), which must do the real proving instead.
  # true (the default): both its presence and its exact hash.
  hashStable ? true,
  # Shell, run once the app answers the second time (after the import),
  # given { base; native; }: base the app's own "http://127.0.0.1:<port>",
  # native the volume's native path. Must fail unless the import really
  # carried the data (not just started a fresh app).
  check,
  # Shell, retried (up to 2min) before the app is stopped to snapshot its
  # fixture, given { base; native; }: must fail until the app's own
  # *background* first-start work (started once health already answers,
  # so the plain health wait above never catches it) has settled. null
  # (the default) skips this - most entries have none. Immich's own
  # reverse-geocoding import is one that does: it drops geodata_places'
  # and naturalearth_countries' primary keys for a fast bulk load and
  # only adds them back once it's done; stopping mid-import (as soon as
  # health answers, well before that finishes) left them missing - the
  # next start's own schema-drift check then (rightly) flags it, and the
  # app never recognizes the imported admin within this test's own retry
  # window either (found in CI).
  settled ? null,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  nixlabLib = import ../../lib {
    inherit lib;
    inherit (nixlabDeps) handover interfaces;
  };
  cat = nixlabLib.catalog;
  entry = cat.entries.${name};
  app0 = cat.withSettings name {
    host = "${name}.example.org";
    node = null;
    runtime = "native";
    proxies = [ ];
  };
  inherit ((cat.volumesOf name app0).${volume}) native;
  imp = cat.importOf name;
  pinned = lib.head imp.images;
  container = pinned.paths.${volume};
  unit = "${entry.native.unit or name}.service";
  inherit (entry.meta) health;
  inherit (entry.native) port;
  base = "http://127.0.0.1:${toString port}";
  fixture = "/tmp/nixlab-import-fixture${container}";
  lab = mkVmLab {
    overrides = nativeSingle // {
      apps.${name} = {
        enable = true;
        exposure = "lan";
      };
    };
    replace.nodes.tmaster = soloMaster "192.168.1.1";
  };
  # tests/generate/catalog.nix's own convention (tests.resources): an
  # entry that needs more than a plain container's own share to come up
  # (PostgreSQL and a Python-heavy startup among them, not this generator's
  # own concern) says so there already, read here instead of guessed at or
  # raised through a longer timeout. This test runs alone (no bucket to
  # pack into): its own declared need, or this generator's own defaults
  # (2048Mi, 2 cores - what every entry without one already got).
  resources = entry.tests.resources or { };
  memory = resources.memoryMi or 2048;
  cores = resources.cores or 2;
  # Its /persist (not the root disk, nor this generator's own concern to
  # size past a floor): vmNode's own default (2048Mi) left Jellyfin's own
  # preflight (it refuses to start under 2GiB free on its data directory's
  # own filesystem) with nothing to spare once the rest of /persist's own
  # use is on it too (found in CI). 4096Mi for every entry; a heavier one
  # (its own extra services, e.g. Nextcloud's and Immich's PostgreSQL,
  # alongside their own data) gets more still, the same floor the
  # hand-written VM tests for these entries already use (tests/vm/catalog-
  # immich.nix, catalog-home-assistant.nix).
  persist = if resources ? memoryMi then 8192 else 4096;
in
mkVmTest {
  name = "nixlab-catalog-import-${name}";
  inherit lab;
  node = {
    imports = [ (vmNode lab "tmaster" { inherit cores memory persist; }) ];
    environment.systemPackages = [ pkgs.curl ];
  };
  subtests = [
    {
      name = "${name} starts fresh, with its own data";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        {
          waitForUnit = unit;
          timeout = 300;
        }
        {
          waitUntil = "curl -fsS ${base}${health}";
          timeout = 300;
        }
      ];
    }
    {
      name = "a fixture laid out at ${pinned.ref}'s own path, imported into its native volume";
      steps =
        lib.optionals (settled != null) [
          {
            desc = "its own background first-start work has settled too, not just its health";
            succeed = ''
              for _ in $(seq 1 60); do
                (${settled { inherit base native; }}) && exit 0
                sleep 2
              done
              exit 1
            '';
            timeout = 150;
          }
        ]
        ++ [
          {
            desc = "stopped (settled, a database's WAL checkpointed), its data laid out where ${pinned.ref} keeps it";
            # ${fixture} is made first, a real directory: its native path may
            # itself be a symlink (a DynamicUser's own StateDirectory, /var/
            # lib/<name> -> private/<name>, relative); copying that straight
            # (cp -a native fixture, native a symlink argument) copies the
            # symlink itself, not what it points to - harmless here, but
            # broken once it's somewhere else (its own relative target no
            # longer resolves). ${native}/. forces through it either way.
            succeed = ''
              systemctl stop ${unit}
              md5sum ${native}/${marker} | cut -d' ' -f1 > /tmp/nixlab-import-hash-before
              stat -c %u:%g ${native} > /tmp/nixlab-import-owner
              mkdir -p ${fixture}
              cp -a ${native}/. ${fixture}/
            '';
          }
          {
            desc = "imported: the recognized image's own path mapping, nothing else";
            # Its native path may be a persisted bind mount (impermanence):
            # its contents are cleared and replaced, never the directory
            # itself (rm -rf on it: "Device or resource busy").
            succeed = ''
              find ${native} -mindepth 1 -delete
              cp -a ${fixture}/. ${native}/
              chown -R "$(cat /tmp/nixlab-import-owner)" ${native}
            '';
          }
          {
            desc = "it starts with the imported data";
            succeed = "systemctl start ${unit}";
            timeout = 300;
          }
          {
            waitUntil = "curl -fsS ${base}${health}";
            timeout = 300;
          }
          {
            desc = "the same data, not a fresh one's";
            succeed =
              if hashStable then
                "[ \"$(md5sum ${native}/${marker} | cut -d' ' -f1)\" = \"$(cat /tmp/nixlab-import-hash-before)\" ]"
              else
                "[ -s ${native}/${marker} ]";
          }
          {
            # Retried (up to 3min), not a bare succeed: the health check
            # above answers once the app is listening at all, not once
            # every route is registered, nor once an entry's own async
            # admin-creation unit (e.g. Immich's, Jellyfin's: polls the
            # app itself before it can make one) has had its turn - no
            # existing timeout raised, just this one step's own patience,
            # where it had none.
            desc = "its own check";
            # A subshell, not `if ...; then`: some of these (their own ''...''
            # ends with a newline before the check's last line) would leave
            # a bare `; then` on its own line - a syntax error - were this
            # spliced straight into an if's condition.
            succeed = ''
              for _ in $(seq 1 90); do
                (
                  ${check { inherit base native; }}
                ) && exit 0
                sleep 2
              done
              exit 1
            '';
          }
        ];
    }
  ];
  onFailure = [ "journalctl -u ${unit} --no-pager | tail -60" ];
}
