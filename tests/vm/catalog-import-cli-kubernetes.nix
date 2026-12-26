# Drives the real `nixlab import data` CLI end to end (PLAN.md Phase M2
# follow-up to tests/vm/catalog-import-cli.nix): a file-only app
# (Vaultwarden, its sqlite database a plain file in its volume, no
# --db-dump) on Kubernetes - scaled to 0, a short-lived helper pod clears
# and fills its claim, scaled back up (tools/data/import.nix's own
# Kubernetes apply, untested until now). The same SSH-loopback-stub
# machinery as catalog-import-cli.nix (fakeSsh below): one node, so "the
# workstation" and "the master" are the same machine, and every `kubectl`
# the tool runs is real.
#
# The fixture, as in the native test: a copy of the app's own current
# data (its generated key, a file next to it), taken while it runs on
# Kubernetes (through a throwaway alpine pod on the same claim, the same
# approach tests/vm/catalog-vaultwarden.nix's own onVolume uses to read
# it); its live data is then changed, so a data check only the fixture
# can satisfy proves the import really replaced it.
{
  lib,
  pkgs,
  images,
  mkVmLab,
  mkVmTest,
  vmNode,
  allLayersOff,
  mkTools,
}:

let
  name = "vaultwarden";
  volume = "data";
  marker = "rsa_key.pem";

  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  nixlabLib = import ../../lib {
    inherit lib;
    inherit (nixlabDeps) handover interfaces;
  };
  cat = nixlabLib.catalog;
  app0 = cat.withSettings name {
    host = "${name}.example.org";
    node = null;
    runtime = "kubernetes";
    proxies = [ ];
  };
  volumes = cat.volumesOf name app0;
  imp = cat.importOf name;
  pinned = lib.head imp.images;
  container = pinned.paths.${volume};

  # One machine, no others on its vlan (tests/vm/minimal.nix's own
  # convention): no fixed node address, so k3s finds its own real
  # interface instead of one nothing here actually has (catalog-
  # vaultwarden.nix's "192.168.1.2" is its second machine, its S3 target
  # booting first as "192.168.1.1" - not a address this one-node test
  # could reuse).
  lab = mkVmLab {
    overrides = allLayersOff // {
      apps.${name} = {
        enable = true;
        exposure = "lan";
      };
    };
  };

  # nixlab.webApp's own claim naming (lib/apps/web-app.nix claimOf):
  # "<app>-<volume>", a DNS label (already one here) - the same claim
  # tests/vm/catalog-vaultwarden.nix's own test names by hand
  # ("vaultwarden-data"). Its namespace defaults to its name (webApp's own
  # `namespace ? name`), as every plain-image catalog app's does.
  claim = "${name}-${volume}";
  appsData = {
    native = { };
    kubernetes.${name} = {
      namespace = name;
      volumes = [
        {
          path = container;
          inherit claim;
        }
      ];
    };
    workloads.${name} = {
      namespace = name;
      kind = "deploy";
      inherit name;
      container = name;
    };
    catalog.${name}.volumes = volumes;
  };
  appsDataFile = pkgs.writeText "nixlab-import-cli-k8s-apps.json" (builtins.toJSON appsData);

  contractFile = pkgs.writeText "nixlab-import-cli-k8s-contract.json" (
    builtins.toJSON {
      ${name} = {
        inherit (imp) images after database;
        versionCommand = imp.version.command;
        pinned = cat.versionOf name != null;
      };
    }
  );
  planFile = pkgs.writeText "nixlab-import-cli-k8s-plan.json" (builtins.toJSON { });

  # This lab's own vars (not template/vars.nix's: its nodes are commented
  # out, so masters=() and first_master, which only the Kubernetes apply
  # calls, finds none). The master's own address doesn't matter either
  # (the SSH relay is stubbed below, to the same machine, whatever host
  # string it's given).
  importTool = (mkTools { inherit (lab) vars; }).import;
  fakeSsh = pkgs.writeShellScript "nixlab-import-cli-k8s-fake-ssh" ''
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

  # The group's own alpine (used below, for the throwaway reader pod) is
  # pinned separately from lib/images.nix's canonical images.alpine (the
  # one tools/data/import.nix's own helper pod pulls, by digest, baked in
  # at build time: no NIXLAB_* override for it) and has drifted from it
  # (pins/lock.json: 3.22 here, 3.25 there) - so the helper pod's pull
  # never resolves from this group's own preloaded alpine alone. Borrowed
  # from another group whose alpine is the current, canonical one
  # (vm-sso's, the smallest with it), rather than touching pins/lock.json
  # to refresh this group's.
  preloaded = builtins.attrValues images.vm-catalog-vaultwarden ++ [ images.vm-sso.alpine ];
  alpineRef = images.vm-catalog-vaultwarden.alpine.ref;
  k = "k3s kubectl";
  ns = "${k} -n ${name}";
  inPod = cmd: "${ns} exec deploy/${name} -c ${name} -- sh -c ${lib.escapeShellArg cmd}";
  fixtureRoot = "/tmp/nixlab-import-fixture";
  fixture = "${fixtureRoot}${container}";
  # Through a throwaway alpine pod mounting the same claim (base64:
  # `kubectl logs`, unlike a raw binary pipe, is text-safe for it): the
  # same approach tests/vm/catalog-vaultwarden.nix's own onVolume uses to
  # read it, for a whole directory instead of one command's output.
  readerOverrides = builtins.toJSON {
    spec = {
      containers = [
        {
          name = "reader";
          image = alpineRef;
          command = [
            "sh"
            "-c"
            "tar -C /data -cf - . | base64"
          ];
          volumeMounts = [
            {
              name = "data";
              mountPath = "/data";
            }
          ];
        }
      ];
      volumes = [
        {
          name = "data";
          persistentVolumeClaim.claimName = claim;
        }
      ];
    };
  };
  takeFixture = ''
    mkdir -p ${fixture}
    ${ns} delete pod reader --ignore-not-found --wait >/dev/null
    ${ns} run reader --image=${alpineRef} --restart=Never --overrides=${lib.escapeShellArg readerOverrides} >/dev/null
    phase=""
    for _ in $(seq 150); do
      phase=$(${ns} get pod reader -o jsonpath='{.status.phase}')
      case "$phase" in Succeeded | Failed) break ;; esac
      sleep 2
    done
    if [ "$phase" != Succeeded ]; then
      echo "reader pod: $phase" >&2
      ${ns} describe pod reader >&2 || true
    fi
    ${ns} logs reader | base64 -d | tar -C ${fixture} -xf -
    ${ns} delete pod reader --wait
  '';
in
mkVmTest {
  name = "nixlab-catalog-import-cli-${name}-kubernetes";
  inherit lab;
  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 4;
        diskSize = 8192;
        persist = 8192;
        images = preloaded;
      })
    ];
    # Preloaded images keep only their tag (no internet in the VM to
    # resolve digests): the same as every other VM test with preloaded
    # images (tests/vm/catalog-vaultwarden.nix, catalog-uptime-kuma.nix, ...).
    modules.k8s.stripImageDigests = true;
    environment.systemPackages = [
      pkgs.curl
      importTool
    ];
  };
  subtests = [
    {
      name = "${name} starts fresh, on Kubernetes, with its own data";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        {
          waitUntil = "${ns} rollout status deploy/${name} --timeout=10s";
          timeout = 900;
        }
        {
          waitUntil = inPod "curl -fsS http://127.0.0.1:8222/alive";
          timeout = 300;
        }
        {
          desc = "its own key, made at its first start, and a file next to it";
          succeed = inPod "test -s /data/${marker} && echo original > /data/hello";
        }
      ];
    }
    {
      name = "a fixture laid out at ${pinned.ref}'s own path (its claim), imported through nixlab import data";
      steps = [
        {
          desc = "the fixture: a copy of its current claim, read out through a throwaway pod";
          succeed = ''
            ${inPod "sha256sum /data/${marker} | cut -d' ' -f1"} > /tmp/nixlab-import-hash-before
            ${takeFixture}
          '';
          timeout = 400;
        }
        {
          desc = "its live data changed: what the import must replace, not keep as it is";
          succeed = ''
            ${inPod "rm -f /data/${marker}"}
            ${inPod "echo changed-after-fixture > /data/hello"}
          '';
        }
        {
          desc = "nixlab import data: dry run first, changes nothing";
          succeed = ''
            ${repo} ${env} nixlab-import data ${name} ${fixtureRoot} >/tmp/nixlab-import-dry 2>&1
            grep -q 'dry run' /tmp/nixlab-import-dry
            grep -q ${lib.escapeShellArg volume} /tmp/nixlab-import-dry
            ${ns} rollout status deploy/${name} --timeout=10s
          '';
        }
        {
          desc = "--apply: scales it to 0, a helper pod clears its claim and copies the fixture in, scales it back up";
          succeed = "${repo} ${env} nixlab-import data ${name} ${fixtureRoot} --apply";
          timeout = 600;
        }
        {
          waitUntil = "${ns} rollout status deploy/${name} --timeout=10s";
          timeout = 900;
        }
        {
          waitUntil = inPod "curl -fsS http://127.0.0.1:8222/alive";
          timeout = 300;
        }
        {
          desc = "the data arrived in the claim: the fixture's key, not the live one's, and its file";
          succeed = ''
            [ "$(${inPod "sha256sum /data/${marker} | cut -d' ' -f1"})" = "$(cat /tmp/nixlab-import-hash-before)" ]
            [ "$(${inPod "cat /data/hello"})" = original ]
          '';
        }
      ];
    }
  ];
  onFailure = [
    "${ns} get all,pvc -o wide 2>&1; ${ns} describe pods | tail -80"
    "cat /tmp/nixlab-import-dry 2>&1"
  ];
}
