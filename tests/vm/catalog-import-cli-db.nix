# Drives the real `nixlab import data` CLI end to end (PLAN.md Phase M2
# follow-up to tests/vm/catalog-import-cli.nix): a database app, natively,
# through its entry's own handover load path (meta.dbRestore:
# dbRestore.dumpFile, nextcloud-restore), via --db-dump - not just its
# files. The same one-node, SSH-loopback-stub machinery as catalog-import-
# cli.nix (fakeSsh below): "the workstation" and "the node" are the same
# machine, so the tool's own logic (jq, staging, stop/clear/copy/chown/
# start, the database's dump copied in and its units cycled) all runs
# unstubbed.
#
# Nextcloud is the only catalog entry with a database load path today
# (Immich declares import.database = "postgres" nowhere yet: no
# meta.dbRestore of its own - docs/catalog-entries-writing.md, "The
# import section"), so it's the one proving this path, not a lighter
# alternative.
#
# A user made through Nextcloud's own occ, only in the fixture's dump (its
# live database has it deleted again before the import, so a login that
# works again afterwards proves the dump really loaded, not that nothing
# changed): the same marker-through-the-app's-own-tools style as tests/vm/
# nextcloud-chart-roundtrip.nix's own addUser/userLogin.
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
  name = "nextcloud";
  volume = "var-lib-nextcloud";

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
  filesDir = volumes.${volume}.native;
  # Its recognized image's own path mapping (lib/catalog/catalog.nix
  # importDefaultApp: the official chart's own web root, kubernetesSide =
  # "chart" there, picked for recognition alone, never what this lab
  # actually runs): the fixture is laid out there, imported into the
  # native volume above, the same as tests/vm/catalog-import-nextcloud.nix.
  imp = cat.importOf name;
  pinned = lib.head imp.images;
  container = pinned.paths.${volume};
  unit = "${entry.native.unit or name}.service";
  inherit (entry.meta) health;
  inherit (entry.native) port;
  base = "http://127.0.0.1:${toString port}";
  fixtureRoot = "/tmp/nixlab-import-fixture";
  fixture = "${fixtureRoot}${container}";
  dumpFixture = "/tmp/nixlab-import-fixture.dump";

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
  # node addressing doesn't matter: the SSH relay is stubbed below).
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
  appsDataFile = pkgs.writeText "nixlab-import-cli-db-apps.json" (builtins.toJSON appsData);
  contractFile = pkgs.writeText "nixlab-import-cli-db-contract.json" (
    builtins.toJSON {
      ${name} = {
        inherit (imp) images after database;
        versionCommand = imp.version.command;
        pinned = cat.versionOf name != null;
      };
    }
  );
  planFile = pkgs.writeText "nixlab-import-cli-db-plan.json" (builtins.toJSON { });
  # The same stand-in ssh as tests/vm/catalog-import-cli.nix (one node, so
  # reaching it "over SSH" and running directly here are the same thing).
  fakeSsh = pkgs.writeShellScript "nixlab-import-cli-db-fake-ssh" ''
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
  repo = "mkdir -p /root/repo && cd /root/repo && touch flake.nix vars.nix &&";

  resources = entry.tests.resources or { };
  memory = resources.memoryMi or 2048;
  cores = resources.cores or 2;
  persist = if resources ? memoryMi then 8192 else 4096;

  # occ as Nextcloud's user, from a root unit (catalog/nextcloud.nix's own
  # occAs, for the same reason: nextcloud-occ only drops privilege itself
  # when run as root in a container).
  occAs =
    cmd:
    "setpriv --reuid=nextcloud --regid=nextcloud --init-groups env USER=nextcloud HOME=${filesDir} nextcloud-occ ${cmd}";
  addUser = "OC_PASS=nixlab-import ${occAs ''user:add --password-from-env --display-name="Import Fixture" fixtureuser''}";
  delUser = occAs "user:delete fixtureuser";
  ocsUser = "/ocs/v2.php/cloud/user?format=json";
  userLogin = ''curl -fsS -u "fixtureuser:nixlab-import" -H 'OCS-APIRequest: true' -o /dev/null ${base}${ocsUser}'';
in
mkVmTest {
  name = "nixlab-catalog-import-cli-${name}-db";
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
          timeout = 600;
        }
        {
          waitUntil = "curl -fsS ${base}${health}";
          timeout = 300;
        }
      ];
    }
    {
      name = "a fixture with a user only its dump has, its files at ${pinned.ref}'s own path, imported through nixlab import data";
      steps = [
        {
          desc = "a user, made only in the fixture, through its own occ";
          succeed = addUser;
          timeout = 180;
        }
        {
          desc = "stopped (settled), its files laid out where ${pinned.ref} keeps them, its database dumped the way its own catalog page describes (pg_dump --format=custom), started again";
          succeed = ''
            systemctl stop ${unit}
            mkdir -p ${fixture}
            cp -a ${filesDir}/. ${fixture}/
            setpriv --reuid=postgres --regid=postgres --init-groups pg_dump --format=custom nextcloud > ${dumpFixture}
            systemctl start ${unit}
          '';
          timeout = 300;
        }
        {
          waitUntil = "curl -fsS ${base}${health}";
          timeout = 300;
        }
        {
          desc = "the fixture's user removed again: only the dump has it now";
          succeed = delUser;
          timeout = 180;
        }
        {
          desc = "its login fails now (really gone, not just never checked)";
          fail = userLogin;
        }
        {
          desc = "nixlab import data: dry run first, names the exact file its load path expects, changes nothing";
          succeed = ''
            ${repo} ${env} nixlab-import data ${name} ${fixtureRoot} --db-dump ${dumpFixture} >/tmp/nixlab-import-dry 2>&1
            grep -q 'dry run' /tmp/nixlab-import-dry
            grep -q postgres /tmp/nixlab-import-dry
            grep -q nextcloud.dump /tmp/nixlab-import-dry
            systemctl is-active ${unit}
          '';
        }
        {
          desc = "--apply: stops it, replaces its files and loads its database (through the catalog's import contract and its handover load path alone), starts it again";
          succeed = "${repo} ${env} nixlab-import data ${name} ${fixtureRoot} --db-dump ${dumpFixture} --apply";
          timeout = 600;
        }
        {
          waitUntil = "curl -fsS ${base}${health}";
          timeout = 600;
        }
        {
          desc = "the fixture's user, only in the dump, signs in again";
          succeed = userLogin;
          timeout = 180;
        }
      ];
    }
  ];
  onFailure = [
    "journalctl -u ${unit} -u postgresql -u nextcloud-restore -u nextcloud-setup --no-pager | tail -120"
    "cat /tmp/nixlab-import-dry 2>&1"
  ];
}
