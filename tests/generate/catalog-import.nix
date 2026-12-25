# A generated VM test for the catalog import contract (docs/catalog-
# entries-writing.md, "The import section"): a fixture laid out at a
# recognized image's own in-container path (lib/catalog/import.nix's path
# mapping, read from the entry itself here, never a path written by hand),
# copied into nixlab's native volume, then the entry's own native module
# started on it - proving the path mapping an entry declares (or gets by
# default) really is where its data lives. One machine, native only (no
# Kubernetes, no gateway: the app's own port, straight on localhost).
#
# Implemented here for any entry with a NixOS form and exactly one volume;
# tests/vm/ instantiates it for two of today's eleven (Vaultwarden, with a
# database; Navidrome, without) to keep CI light for now - PLAN.md Phase
# M1b lists the rest (Forgejo, Jellyfin, Nextcloud, Uptime Kuma, Immich,
# Home Assistant, Audiobookshelf) as a follow-up.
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
  # Shell, run once the app answers the second time (after the import),
  # given { base; native; }: base the app's own "http://127.0.0.1:<port>",
  # native the volume's native path. Must fail unless the import really
  # carried the data (not just started a fresh app).
  check,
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
in
mkVmTest {
  name = "nixlab-catalog-import-${name}";
  inherit lab;
  node = {
    imports = [ (vmNode lab "tmaster" { cores = 2; }) ];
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
        {
          desc = "a hash of its own data, made at its first start (not written by this test)";
          succeed = "md5sum ${native}/${marker} | cut -d' ' -f1 > /tmp/nixlab-import-hash-before";
        }
      ];
    }
    {
      name = "a fixture laid out at ${pinned.ref}'s own path, imported into its native volume";
      steps = [
        {
          desc = "stopped, its data laid out where ${pinned.ref} keeps it";
          succeed = ''
            systemctl stop ${unit}
            stat -c %u:%g ${native} > /tmp/nixlab-import-owner
            mkdir -p "$(dirname ${fixture})"
            cp -a ${native} ${fixture}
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
          succeed = "[ \"$(md5sum ${native}/${marker} | cut -d' ' -f1)\" = \"$(cat /tmp/nixlab-import-hash-before)\" ]";
        }
        {
          desc = "its own check";
          succeed = check { inherit base native; };
        }
      ];
    }
  ];
  onFailure = [ "journalctl -u ${unit} --no-pager | tail -60" ];
}
