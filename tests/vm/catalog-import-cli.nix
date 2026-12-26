# Drives the real `nixlab import data` CLI end to end (PLAN.md Phase M2),
# reusing tests/generate/catalog-import.nix's own fixture-staging approach
# (a fixture laid out at the recognized image's own path, from the entry's
# live data): instead of a hand-written cp/chown, the built CLI tool does
# it. One node, so "the workstation" (where the tool normally runs, over
# SSH) and "the node" are the same machine: its SSH relay is stubbed to
# just run the command here, for real (fakeSsh below) - the tool's own
# logic (jq, staging, stop/clear/copy/chown/start) all runs unstubbed.
# Native, file-only (Vaultwarden: its sqlite database is a plain file,
# carried with its volume, so `nixlab import data` takes no --db-dump
# here); a database app natively (tests/vm/catalog-import-cli-db.nix) and
# a file-only app on Kubernetes (tests/vm/catalog-import-cli-kubernetes.nix)
# are its siblings.
{
  lib,
  pkgs,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
  mkTools,
}:

let
  name = "vaultwarden";
  volume = "data";
  # Its own key, made at its first start (never regenerated once there):
  # the same hash after the import proves the same data came across.
  marker = "rsa_key.pem";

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
  volumes = cat.volumesOf name app0;
  inherit (volumes.${volume}) native;
  imp = cat.importOf name;
  pinned = lib.head imp.images;
  container = pinned.paths.${volume};
  unit = "${entry.native.unit or name}.service";
  inherit (entry.meta) health;
  inherit (entry.native) port;
  base = "http://127.0.0.1:${toString port}";
  fixtureRoot = "/tmp/nixlab-import-fixture";
  fixture = "${fixtureRoot}${container}";

  lab = mkVmLab {
    overrides = nativeSingle // {
      apps.${name} = {
        enable = true;
        exposure = "lan";
      };
    };
    replace.nodes.tmaster = soloMaster "192.168.1.1";
  };

  # The real CLI tool: its vars.nix only needs to type-check here (its own
  # node addressing doesn't matter: the SSH relay is stubbed below, to the
  # same machine, whatever host string it's given). NIXLAB_APPS_DATA/
  # NIXLAB_IMPORT_CONTRACT/NIXLAB_IMPORT_PLAN (below) stand in for a real
  # render and the flake's legacyPackages.<system>.nixlabVersions.
  importTool = (mkTools { vars = import ../../template/vars.nix; }).import;

  appsData = {
    native.${name} = {
      inherit name unit;
      node = "tmaster";
      module = true;
    };
    kubernetes = { };
    workloads = { };
    catalog.${name}.volumes = volumes;
  };
  appsDataFile = pkgs.writeText "nixlab-import-cli-apps.json" (builtins.toJSON appsData);
  contractFile = pkgs.writeText "nixlab-import-cli-contract.json" (
    builtins.toJSON {
      ${name} = {
        inherit (imp) images after database;
        versionCommand = imp.version.command;
        # Same shape as lib/build/versions.nix's importOf: whether images'
        # first entry is the entry's own pinned image (then it's the
        # default, unconditionally - Vaultwarden's own alternative,
        # ghcr.io/dani-garcia/vaultwarden, is the same layout as its pin,
        # so asking the fixture which it's laid out like would be
        # genuinely ambiguous).
        pinned = cat.versionOf name != null;
      };
    }
  );
  planFile = pkgs.writeText "nixlab-import-cli-plan.json" (builtins.toJSON { });
  # A stand-in ssh (tests/lib.nix's own sshCommand/fishSsh do the same for
  # the sandbox tests): this lab is one node, so reaching it "over SSH"
  # and running directly here are the same thing. Real ssh joins every
  # argument after its destination into one command line for the remote
  # shell: either the tools' own wrapper (remote_line: one self-decoding
  # string) or, from rsync's own -e, several words ("sudo rsync --server
  # ..."), so this does the same joining, then runs it again, locally - as
  # root (machine.succeed already is), its own "sudo" calls are no-ops.
  fakeSsh = pkgs.writeShellScript "nixlab-import-cli-fake-ssh" ''
    # rsync's own -e invocation splits "user@host" back into "-l user
    # host" (not one "user@host" word), ahead of its "sudo rsync
    # --server ..." words: -o/-l/-p/-i/-F (and the generic ssh flags that
    # take a value) skip two, any other flag one, then the destination
    # itself (the first word left that isn't a flag) is one more.
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -o | -l | -p | -i | -F) shift 2 ;;
        -*) shift ;;
        *) break ;;
      esac
    done
    shift # the destination
    exec bash -c "$*"
  '';
  env = "NIXLAB_APPS_DATA=${appsDataFile} NIXLAB_IMPORT_CONTRACT=${contractFile} NIXLAB_IMPORT_PLAN=${planFile} NIXLAB_SSH=${fakeSsh}";
  # The tools find their repository from the current directory upward
  # (tools/default.nix): a stand-in one, same as the sandbox tests'.
  repo = "mkdir -p /root/repo && cd /root/repo && touch flake.nix vars.nix &&";

  resources = entry.tests.resources or { };
  memory = resources.memoryMi or 2048;
  cores = resources.cores or 2;
  persist = if resources ? memoryMi then 8192 else 4096;
in
mkVmTest {
  name = "nixlab-catalog-import-cli-${name}";
  inherit lab;
  node = {
    imports = [ (vmNode lab "tmaster" { inherit cores memory persist; }) ];
    environment.systemPackages = [
      pkgs.curl
      importTool
    ];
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
      name = "a fixture laid out at ${pinned.ref}'s own path, imported through nixlab import data";
      steps = [
        {
          desc = "stopped (settled), its data laid out where ${pinned.ref} keeps it, started again";
          succeed = ''
            systemctl stop ${unit}
            md5sum ${native}/${marker} | cut -d' ' -f1 > /tmp/nixlab-import-hash-before
            mkdir -p ${fixture}
            cp -a ${native}/. ${fixture}/
            systemctl start ${unit}
          '';
          timeout = 300;
        }
        {
          waitUntil = "curl -fsS ${base}${health}";
          timeout = 300;
        }
        {
          desc = "nixlab import data: dry run first, changes nothing";
          succeed = ''
            ${repo} ${env} nixlab-import data ${name} ${fixtureRoot} >/tmp/nixlab-import-dry 2>&1
            grep -q 'dry run' /tmp/nixlab-import-dry
            grep -q ${lib.escapeShellArg volume} /tmp/nixlab-import-dry
            systemctl is-active ${unit}
          '';
        }
        {
          desc = "--apply: stops it, replaces its data (through the catalog's import contract alone), starts it again";
          succeed = "${repo} ${env} nixlab-import data ${name} ${fixtureRoot} --apply";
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
      ];
    }
  ];
  onFailure = [
    "journalctl -u ${unit} --no-pager | tail -60"
    "cat /tmp/nixlab-import-dry 2>&1"
  ];
}
