# Catalog entries' cheap checks, and a generic VM test, derived from the
# catalog itself (tests/generate): for every entry, that its NixOS module
# (when it has one) renders with the app on; for entries with one, packed
# by weight (each entry's own tests.resources.memoryMi, or a generic
# default: no app named by hand here) into VM tests that each come up
# through the gateway over HTTPS, survive a restart, and keep their data
# across a runtime switch (native, Kubernetes). An entry whose declared
# memory need is over half a bucket's own capacity, or that sets
# tests.isolated = true, always gets a bucket of its own: never guessed at
# from its volumes, which are disk, not memory (sizing a VM's memory off a
# declared volume - Immich's library, nominally ~120Gi - starved the host
# around it instead; those volumes still size the bucket's own disk,
# sparse, so declaring them larger costs nothing real up to its own cap,
# diskCapacityMi below - past it, formatting a disk that big for real
# starves the host the same way).
#
# Checks an existing hand-written one already covers every applicable entry
# generically (catalog-parity, catalog-units, catalog-state,
# catalog-entry-secrets, catalog-docs, catalog-reference, and now
# catalog-nixos-images and handover-volumes) are registered instead
# (tests/index.nix), not duplicated here.
#
# This doesn't replace the hand-written per-app VM tests yet
# (tests/vm/catalog*.nix): once the generic one proves itself in CI, those
# go. Its preloaded images borrow what's already pinned for them
# (pins/lock.json, through tests/vm/images.nix, tests/vm/preloads.nix)
# rather than needing a group of its own yet; an entry whose own Kubernetes
# side pulls a real image (not a NixOS image, built locally) needs its own
# "vm-catalog-<name>" preload group there, the same one its own dedicated
# test would (tests/vm/preloads.nix), or it's left trying to pull it with
# no internet (ImagePullBackOff).
{
  lib,
  pkgs,
  testLib,
  mkVmLab,
  vmNode,
  allLayersOff,
}:

{ lab }:

let
  # What a GitHub-hosted runner gives one VM test job (the standard
  # runner: 16 GB RAM, 4 cores): the one place this generator's own
  # budget (below) and each bucket's own VM (vmCheckFor) both read it
  # from, so neither can ask a runner for more than it has.
  runner = {
    memoryMi = 16 * 1024;
    # What a bucket's VM leaves the runner underneath it: the nix build
    # driving the test, the test driver, and k3s loading its images all
    # still run on the same runner, outside the VM. A bucket capped at
    # the runner's whole memory (hostReserveMi = 0) starved that host
    # instead of just failing its own test: seen in CI, the three buckets
    # that reached the uncapped 16384Mi ceiling each either crashed after
    # tens of minutes or never got their node to Ready, while the one
    # bucket left under it (14336Mi) came up fine.
    hostReserveMi = 4 * 1024;
    cores = 4;
  };
  # Each VM test's entries' combined weight (weightOf, below) stays at or
  # under this: the runner's own memory minus what it keeps for itself
  # (runner.hostReserveMi), so a bucket's VM (vmCheckFor, below) never
  # asks the runner for more than it can give while still running the
  # build and the test driver around it. Packing entries more tightly
  # (fewer, heavier buckets) only matters up to that same ceiling.
  capacityMi = runner.memoryMi - runner.hostReserveMi;
  # A bucket's /persist disk (vmPersistMi, below) never asks for more than
  # this, either: the largest any hand-written VM test here already asks
  # for and gets (tests/vm/bootstrap.nix). Sparse or not, formatting an
  # ext4 filesystem this size is real work on the runner's own disk (its
  # journal and inode tables scale with it, not with what's ever written
  # inside): seen in CI, a bucket sized straight off a declared volume
  # whose default is itself huge (Immich's librarySize, ~100Gi: a setting
  # for real use, not what its VM test actually writes) crashed the whole
  # runner instead of just that bucket's own test, the same way an
  # uncapped vmMemoryMi once did.
  diskCapacityMi = 24576;
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  inherit (nixlabDeps) handover;
  nixlabLib = import ../../lib {
    inherit lib;
    inherit (nixlabDeps) handover interfaces;
  };
  inherit (nixlabLib.catalog)
    nixlabEntries
    kindOf
    withSettings
    volumesOf
    ;
  images = import ../vm/images.nix { inherit pkgs; };
  allPodsReady = import ../vm/all-pods-ready.nix { inherit pkgs; };
  s3 = import ../vm/s3.nix { inherit pkgs; };
  k = "k3s kubectl";

  # A module for a machine that switches between two labs' systems: its own
  # is lab's, and /etc/nixlab-test-<etc> is its system from to.lab, with
  # extraModules (tests/vm/default.nix's own alsoSystem; duplicated here
  # since this generator isn't part of its scope).
  alsoSystem =
    {
      option,
      value,
      lab,
      to,
      etc,
      name ? "tmaster",
      extraModules ? [ ],
    }:
    { config, extendModules, ... }:
    {
      options.nixlabTest.${option} = lib.mkOption {
        type = lib.types.str;
        default = value;
      };
      config = {
        _module.args = lib.mapAttrs (_: lib.mkDefault) (lab.specialArgsFor name);
        environment.etc."nixlab-test-${etc}" = lib.mkIf (config.nixlabTest.${option} == value) {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.${option} = to.value;
                  _module.args = lib.mapAttrs (_: lib.mkForce) (to.lab.specialArgsFor name);
                }
              ]
              ++ extraModules;
            }).config.system.build.toplevel;
        };
      };
    };

  # Entries with a NixOS module of their own: the catalog's regular apps
  # (not the platform's modules, signal-proxy and telegram-proxy, which
  # have no data and aren't placed by the catalog's own runtime switch). An
  # entry can opt out with tests.vmGeneric = false (a reason in a comment
  # next to it); tests.resources and tests.isolated (below) are its other
  # two per-app exceptions this generator reads.
  appEntries = lib.filterAttrs (_: e: e ? native) nixlabEntries;
  vmEntries = lib.filterAttrs (_: e: e.tests.vmGeneric or true) appEntries;

  # A size ("1Gi", "512Mi", ...) in MiB; an unparseable one counts as 1Gi
  # rather than failing the generator.
  sizeToMi =
    s:
    let
      m = builtins.match "([0-9]+)(Gi|Mi|Ki)" s;
    in
    if m == null then
      1024
    else
      let
        n = lib.toInt (lib.elemAt m 0);
        unit = lib.elemAt m 1;
      in
      if unit == "Gi" then
        n * 1024
      else if unit == "Mi" then
        n
      else
        1;

  # An entry's own runtime needs (tests.resources), for packing and for its
  # bucket's VM: a generic default (memoryMi: a plain container's own
  # share, nothing like a database or a model loaded in RAM; cores: the
  # whole runner, until an entry says it needs less) when it doesn't say,
  # never guessed at from what it declares elsewhere (its volumes: disk,
  # summed separately below, only for the bucket's own disk size).
  resourcesOf = name: appEntries.${name}.tests.resources or { };
  memoryMiOf = name: (resourcesOf name).memoryMi or 1024;
  coresOf = name: (resourcesOf name).cores or runner.cores;

  # Whether an entry always gets a bucket of its own: its own declared need
  # already over half a bucket's whole capacity (nothing else could join it
  # without risking the same starving this replaces), or it says so itself
  # (tests.isolated = true: e.g. one entry's startup cost alone, not its
  # steady memory, contending badly enough with a co-tenant's own health
  # check to fail it).
  isolatedOf = name: memoryMiOf name > capacityMi / 2 || (appEntries.${name}.tests.isolated or false);

  # Every volume an entry declares, summed (MiB): disk only (the bucket's
  # own persisted disk, below), never memory (an entry's own tests.vmWeight
  # used to size memory from this too; replaced by tests.resources above).
  volumesMiOf =
    name:
    lib.foldl' (total: v: total + sizeToMi v.size) 0 (
      lib.attrValues (
        volumesOf name {
          host = null;
          node = null;
          runtime = "native";
          proxies = [ ];
        }
      )
    );

  # First-fit-decreasing bin packing over non-isolated entries: heaviest
  # (memoryMiOf) first, each into the first VM test with room, else a new
  # one. Deterministic (no state kept between runs): the same entries
  # always pack the same way.
  placeInto =
    name: w: buckets:
    if buckets == [ ] then
      [
        {
          members = [ name ];
          total = w;
        }
      ]
    else
      let
        b = lib.head buckets;
        rest = lib.tail buckets;
      in
      if b.total + w <= capacityMi then
        [
          (
            b
            // {
              members = b.members ++ [ name ];
              total = b.total + w;
            }
          )
        ]
        ++ rest
      else
        [ b ] ++ placeInto name w rest;
  byWeightThenName =
    names:
    lib.sort (
      a: b:
      let
        wa = memoryMiOf a;
        wb = memoryMiOf b;
      in
      if wa != wb then wa > wb else a < b
    ) names;
  sortedNames = byWeightThenName (lib.attrNames vmEntries);
  isolatedNames = lib.filter isolatedOf sortedNames;
  packableNames = lib.filter (n: !isolatedOf n) sortedNames;
  packed =
    map (name: {
      members = [ name ];
      total = memoryMiOf name;
    }) isolatedNames
    ++ lib.foldl' (buckets: name: placeInto name (memoryMiOf name) buckets) [ ] packableNames;

  # Nothing it isn't (an entry without a Kubernetes side of its own, or
  # one whose side is opt-in and not asked for, runs on Kubernetes as a
  # NixOS image, allowed per app; a VPN-only app, lan reached without the
  # VPN this lab has off) stands between a member and running on
  # Kubernetes.
  appOf =
    runtime: name:
    let
      base = {
        enable = true;
      }
      // lib.optionalAttrs (runtime == "native") { inherit runtime; }
      // lib.optionalAttrs ((appEntries.${name}.meta.exposure or "lan") == "vpn") {
        exposure = "lan";
      };
      kind = kindOf name (
        withSettings name (
          base
          // {
            host = null;
            node = null;
            proxies = [ ];
          }
        )
      );
    in
    # Both sides agree it's allowed (apps.<name>.nixosImage), not only the
    # Kubernetes one: lib/catalog/catalog.nix's bothSides reads it from
    # *this* lab's own app config too, so leaving it off the native side
    # makes the native lab think there's nothing to carry over (fresh =
    # true) while the Kubernetes lab (which does set it) still renders the
    # takeover expecting real data - the two sides' own manifests then
    # disagree about owning the app's namespace, and Kubernetes' own
    # watcher tears down what the other side just put there once it
    # notices. The roundtrip test (tests/vm/nextcloud-nixos-image-roundtrip.nix,
    # kept at a244ba81) sets it on both of its labs for the same reason.
    base // lib.optionalAttrs (kind == "nixos-image") { nixosImage = true; };

  # Its first backed-up volume (stable by name, so the marker and its claim
  # always agree): where the marker goes natively, and the claim nixlab's
  # handover makes for it on Kubernetes (handover.claimOf).
  dataVolumeOf =
    name:
    let
      vs = lib.attrValues (
        volumesOf name {
          host = null;
          node = null;
          runtime = "native";
          proxies = [ ];
        }
      );
      backedUp = lib.filter (v: v.native != null && (v.backup or true)) vs;
    in
    lib.head (lib.sort (a: b: a.name < b.name) backedUp);
  nativePathOf = name: (dataVolumeOf name).native;
  claimOf = name: handover.claimOf name (dataVolumeOf name).name;

  # An app's unit, from its entry's own native.unit (lib/native-state.nix's
  # unitOf reads the same field; this generator doesn't need the rest of
  # its logic, only the name an entry gives its own unit, e.g.
  # Nextcloud's phpfpm-nextcloud).
  unitOf = name: "${nixlabEntries.${name}.native.unit or name}.service";
  listener = host: "https-${lib.replaceStrings [ "." ] [ "-" ] host}";
  hostOf = name: "${name}.yourdomain.example.com";

  # A standalone pod reading a file from an app's volume (the claim nixlab
  # made for it), as runtime-switch.nix and catalog-vaultwarden.nix do.
  onVolume =
    {
      namespace,
      claim,
      cmd,
    }:
    let
      overrides = builtins.toJSON {
        spec = {
          containers = [
            {
              name = "reader";
              image = images.vm-app-backups.alpine.ref;
              command = [
                "sh"
                "-c"
                cmd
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
    in
    ''
      ${k} -n ${namespace} delete pod reader --ignore-not-found --wait >/dev/null
      ${k} -n ${namespace} run reader --image=${images.vm-app-backups.alpine.ref} --restart=Never --overrides=${lib.escapeShellArg overrides} >/dev/null
      phase=""
      for _ in $(seq 150); do
        phase=$(${k} -n ${namespace} get pod reader -o jsonpath='{.status.phase}')
        case "$phase" in Succeeded | Failed) break ;; esac
        sleep 2
      done
      if [ "$phase" != Succeeded ]; then
        echo "pod reader (${namespace}): $phase" >&2
        ${k} -n ${namespace} describe pod reader >&2 || true
      fi
      ${k} -n ${namespace} logs reader'';

  bucketOverrides = allLayersOff // {
    metallb.enable = true;
    ingress.enable = true;
    certManager.enable = true;
    nodes.tmaster.address = "192.168.1.2";
    backups = {
      target = "s3://homelab-backup@us-east-1/apps";
      s3Endpoint = "http://192.168.1.1:9000";
      apps.enable = true;
    };
  };

  # The VM test for one bucket's members (a group of catalog entries): up
  # through the gateway over HTTPS, surviving a restart (natively), then
  # switched to Kubernetes with the data it made natively (the marker file
  # in its volume, through nixlab's handover). Its VM's memory scales with
  # total (the bucket's own packed weight, memoryMiOf summed): a floor for
  # the platform around every bucket (the gateway, cert-manager, the rest
  # of the cluster) plus what its members themselves declared to need
  # (tests.resources), never past capacityMi (a heavy entry alone gets the
  # most a runner can spare rather than starving the host around it: the
  # bug this replaces, seen in CI). Its disk (persisted, where k3s and
  # every member's data live) scales the same way from what its members
  # declared instead (their volumes, volumesMiOf: disk, not memory), with
  # its own floor and its own cap (diskCapacityMi): sparse, so a generous
  # size costs nothing real up to that cap, but a volume's declared size is
  # a setting for real use (Immich's librarySize, ~100Gi), not a budget for
  # what its VM test actually writes, and formatting a disk that big for
  # real is what the cap is for. Its cores are every member's own declared
  # need, summed, same cap as memory.
  vmCheckFor =
    members: total:
    let
      vmMemoryMi = lib.min capacityMi (4096 + total);
      diskTotal = lib.foldl' (acc: m: acc + volumesMiOf m) 0 members;
      vmPersistMi = lib.min diskCapacityMi (lib.max 16384 (4096 + diskTotal));
      vmCores = lib.min runner.cores (lib.foldl' (acc: m: acc + coresOf m) 0 members);
      labFor =
        runtime:
        mkVmLab {
          overrides = bucketOverrides // {
            apps = lib.genAttrs members (appOf runtime);
          };
        };
      labs = {
        native = labFor "native";
        kubernetes = labFor "kubernetes";
      };
      # The gateway stack (Traefik, cert-manager, MetalLB; vm-native-app's
      # lab already runs it, so its images are pinned there) isn't part of
      # k3s' own airgap bundle, and this lab turns it on too. Every entry
      # with its own Kubernetes image or chart pulls one of its own
      # (each already pinned for its own switch test, group
      # "vm-catalog-<app>*" in tests/vm/preloads.nix: its workload image
      # and, when an entry's handover hooks run in an image of their own
      # (entry.hooks.image, e.g. Nextcloud's database tool) rather than
      # the handover's own default, that one too); an entry without one
      # runs as a NixOS image, built into the system itself (nothing
      # pulled). VolSync and the snapshot controller (the handover's, its
      # default hooks image among them) are vm-app-backups'. Every
      # "vm-catalog-" group is pulled in regardless of which apps this
      # bucket actually packs (no app named here by hand): cheap next to
      # the lab itself, and right wherever the bins land.
      preloaded = lib.unique (
        lib.concatMap builtins.attrValues (
          [
            images.vm-native-app
            images.vm-app-backups
          ]
          ++ lib.attrValues (lib.filterAttrs (n: _: lib.hasPrefix "vm-catalog-" n) images)
        )
      );
      firstListener = listener (hostOf (lib.head members));
      # A NixOS-image member's image (the catalog's fallback for an entry
      # without its own chart or image): mk-nixlab.nix only puts one in
      # services.k3s.images for the lab that actually runs it on
      # Kubernetes (labs.kubernetes), computed fresh for that lab the same
      # way mk-nixlab.nix's own imagesFor does. alsoSystem's "to" system
      # reuses this node's own module list with labs.kubernetes' special
      # args laid over it (extendModules), not a lab of its own built
      # through vmNode/modulesFor, so it never gets this: built here and
      # added to the "to" system's own extraModules below (never the
      # native build this node actually boots as, which has no business
      # building an image it doesn't run).
      kubernetesImages =
        lib.mapAttrsToList
          (
            name: a:
            nixlabLib.oci.image {
              inherit pkgs name;
              inherit (a) nixos tag;
            }
          )
          (
            lib.filterAttrs (
              _: a:
              lib.elem a.node [
                null
                "tmaster"
              ]
            ) labs.kubernetes.catalogApps.nixosImages
          );
    in
    testLib.mkVmTest {
      name = "nixlab-vm-catalog-gen-${
        builtins.substring 0 8 (builtins.hashString "sha256" (toString members))
      }";
      nodeName = "tmaster";
      node =
        { ... }:
        {
          imports = [
            (vmNode labs.native "tmaster" {
              memory = vmMemoryMi;
              cores = vmCores;
              diskSize = 8192;
              # /persist (not the root disk) holds k3s' own datastore and
              # imported images: more than one member's images and a
              # runtime switch filled 8192 before (DiskPressure), as
              # tests/vm/catalog-nextcloud-chart.nix found too; vmPersistMi
              # grows past its own floor for members with real data to
              # carry over (volumesMiOf), sparse so declaring it costs
              # nothing that isn't actually written.
              persist = vmPersistMi;
              images = preloaded;
            })
            (alsoSystem {
              option = "runtime";
              value = "native";
              lab = labs.native;
              to = {
                value = "kubernetes";
                lab = labs.kubernetes;
              };
              etc = "kubernetes";
              # Every member's native module (services.<name>, by the
              # catalog's own naming convention) stays imported for this
              # node whichever side it runs on; force it off for the
              # Kubernetes system, as the per-app hand-written tests do by
              # hand for their one app.
              extraModules =
                map (name: {
                  services.${name}.enable = lib.mkForce false;
                }) members
                ++ [ { services.k3s.images = kubernetesImages; } ];
            })
          ];
          modules.k8s.stripImageDigests = true;
          system.switch.enable = true;
          environment.systemPackages = [ pkgs.curl ];
        };
      # The S3 target (s3.nix), up and set up before tmaster boots (its
      # per-app backups, and so the runtime switch's retire/takeover):
      # tmaster is the second machine on the test network (.2), the s3
      # machine the first (.1), as bucketOverrides' address expects.
      extraNodes.s3 = s3.node;
      startFirst = s3.ready;
      subtests = [
        {
          name = "the gateway and its certificates come up";
          steps = [
            { waitForUnit = "k3s.service"; }
            {
              waitUntil = "${k} get nodes | grep -w Ready";
              timeout = 900;
            }
            {
              waitUntil = "${k} -n gateway-system rollout status deploy/traefik --timeout=10s";
              timeout = 600;
            }
            {
              waitUntil = "${k} -n gateway-system wait --for=condition=Ready ${
                lib.concatMapStringsSep " " (n: "certificate/${listener (hostOf n)}") members
              } --timeout=10s";
              timeout = 900;
            }
            {
              desc = "its certificate's Secret has the CA (a moment behind the certificate's own Ready)";
              waitUntil = "${k} -n gateway-system get secret ${firstListener} -o jsonpath='{.data.ca\\.crt}' | base64 -d > /tmp/ca.crt && [ -s /tmp/ca.crt ]";
              timeout = 60;
            }
          ];
        }
      ]
      ++ map (name: {
        name = "${name}: up through the gateway, and again after a restart";
        steps = [
          {
            waitForUnit = unitOf name;
            timeout = 600;
          }
          {
            desc = "${name} answers at https://${hostOf name}${appEntries.${name}.meta.health}";
            waitUntil = "[ \"$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${hostOf name}:443:192.168.1.193 https://${hostOf name}${appEntries.${name}.meta.health} -o /dev/null -w '%{http_code}')\" -lt 400 ]";
            timeout = 300;
          }
          { succeed = "echo from-native > ${nativePathOf name}/.nixlab-vm-catalog-marker"; }
          { succeed = "systemctl restart ${unitOf name}"; }
          {
            desc = "${name} answers again after a restart";
            waitUntil = "[ \"$(curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${hostOf name}:443:192.168.1.193 https://${hostOf name}${appEntries.${name}.meta.health} -o /dev/null -w '%{http_code}')\" -lt 400 ]";
            timeout = 300;
          }
        ];
      }) members
      ++ [
        (allPodsReady { })
        {
          name = "switching to Kubernetes: the retire step hands each one's data over";
          steps = [
            {
              succeed = "/etc/nixlab-test-kubernetes/bin/switch-to-configuration test";
              timeout = 1800;
            }
          ]
          ++ lib.concatMap (name: [
            {
              desc = "the pod's takeover restores ${name} before it starts";
              waitUntil = "${k} -n ${name} rollout status deploy/${name} --timeout=10s";
              timeout = 1800;
            }
            {
              desc = "${name}'s native side is gone";
              fail = "systemctl is-active ${unitOf name}";
            }
          ]) members;
        }
        (allPodsReady { })
      ]
      ++ map (name: {
        name = "${name}: its data went along";
        steps = [
          {
            succeed = onVolume {
              namespace = name;
              claim = claimOf name;
              cmd = "cat /data/.nixlab-vm-catalog-marker";
            };
            timeout = 400;
          }
        ];
      }) members;
      onFailure =
        map (name: "systemctl status ${unitOf name} --no-pager | tail -20") members
        ++ [ "${k} get pods -A | grep -vE 'Running|Completed'" ]
        ++ lib.concatMap (name: [
          "${k} -n ${name} get events --sort-by=.lastTimestamp"
          "${k} -n ${name} describe deploy,pod"
          "${k} -n ${name} get pods -o name | xargs -r -I{} ${k} -n ${name} logs {} --all-containers --tail=100 --prefix"
          # The takeover Job specifically (modules/apps/handover/app.nix's
          # restoreObjects): its own label, not this app's name, since a
          # chart's pods aren't labelled with it.
          "${k} -n ${name} logs -l nixlab.dev/handover=take-over --all-containers --tail=200 --prefix --ignore-errors"
        ]) members;
    }
    // {
      passthru = {
        entries = map (n: "catalog/${n}") members;
        images = preloaded;
      };
    };

  entryFile =
    name:
    if builtins.pathExists (../../catalog + "/${name}.nix") then
      "catalog/${name}.nix"
    else
      "catalog/${name}/";

  # One "vm/catalog-gen-<n>" definition per bucket (checkName gives it
  # "vm-catalog-gen-<n>-test", starting with "vm-" like every other VM
  # test, so CI's job split sends it to its own VM job instead of "quick")
  # rather than an aspect of each member's catalog/<name> (whose checkName
  # can never start with "vm-"). Its sources are its members' own catalog
  # files: a change to any of them affects it.
  vmDefinitions = lib.listToAttrs (
    lib.imap0 (
      i: b:
      lib.nameValuePair "vm/catalog-gen-${toString i}" {
        sources = [ "tests/generate/catalog.nix" ] ++ map entryFile b.members;
        aspects.test = {
          vm = true;
          check = vmCheckFor b.members b.total;
        };
      }
    ) packed
  );
in
lib.mapAttrs' (
  name: e:
  let
    labName = "catalog-entry-${name}";
  in
  lib.nameValuePair "catalog/${name}" {
    sources = [ "tests/generate/catalog.nix" ];
    labs.${labName} = {
      overrides = {
        # A native app needs a fixed address: the gateway reaches it there.
        nodes.tmaster.address = "192.168.1.10";
        apps.${name} = {
          enable = true;
        }
        // lib.optionalAttrs (e ? native) { runtime = "native"; };
      };
    };
    aspects.render.check = pkgs.runCommand "catalog-${name}-render" {
      r = (lab labName).nixidyEnv.environmentPackage;
    } "touch $out";
  }
) nixlabEntries
// vmDefinitions
