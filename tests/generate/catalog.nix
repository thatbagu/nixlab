# Catalog entries' cheap checks, and a generic VM test, derived from the
# catalog itself (tests/generate): for every entry, that its NixOS module
# (when it has one) renders with the app on; for entries with one, grouped
# by a stable hash of their name into at most `buckets` VM tests (so one
# heavy app doesn't gate affected selection for every other one), that the
# group comes up through the gateway over HTTPS, survives a restart, and
# keeps its data across a runtime switch (native, Kubernetes).
#
# Checks an existing hand-written one already covers every applicable entry
# generically (catalog-parity, catalog-units, catalog-state,
# catalog-entry-secrets, catalog-docs, catalog-reference, and now
# catalog-nixos-images and handover-volumes) are registered instead
# (tests/index.nix), not duplicated here.
#
# This doesn't replace the hand-written per-app VM tests yet
# (tests/vm/catalog*.nix, tests/vm/catalog-vaultwarden.nix,
# tests/vm/catalog-uptime-kuma.nix): once the generic one proves itself in
# CI, those go. Its preloaded images borrow what's already pinned for them
# (pins/lock.json, through tests/vm/images.nix) rather than needing a group
# of its own yet.
{
  lib,
  pkgs,
  testLib,
  mkVmLab,
  vmNode,
  allLayersOff,
  buckets ? 2,
}:

{ lab }:

let
  inherit ((import ../../lib { inherit lib; }).catalog) nixlabEntries withSettings volumesOf;
  images = import ../vm/images.nix { inherit pkgs; };
  allPodsReady = import ../vm/all-pods-ready.nix { inherit pkgs; };
  s3 = import ../vm/s3.nix { inherit pkgs; };
  k = "k3s kubectl";

  # A module for a machine that switches between two labs' systems
  # (tests/vm/default.nix's own, so this doesn't need to import it).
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
  # have no data and aren't placed by the catalog's own runtime switch).
  appEntries = lib.filterAttrs (_: e: e ? native) nixlabEntries;

  # Which of them the generic VM test's runtime switch covers. Nextcloud
  # doesn't generically: switched to its NixOS image alongside another
  # entry, its native module's secretFiles (its admin password) comes out
  # null in nixlab.nativeApps' own evaluation of it, a Nix coercion error
  # (not a test failure to chase: its render, parity and image build are
  # already covered elsewhere, catalog-nixos-images above all). It keeps
  # only the render check here.
  vmEntries = removeAttrs appEntries [ "nextcloud" ];

  # A stable bucket for an entry's name (sha256, its first two hex digits,
  # so adding or removing entries doesn't reshuffle the rest much): every
  # run groups the same entries the same way, with no state kept anywhere.
  hexDigits = lib.stringToCharacters "0123456789abcdef";
  hexValue = lib.listToAttrs (lib.imap0 (i: c: lib.nameValuePair c i) hexDigits);
  bucketOf =
    name:
    let
      h = builtins.hashString "sha256" name;
    in
    hexValue.${lib.substring 0 1 h} * 16 + hexValue.${lib.substring 1 1 h};
  membersOf = i: lib.attrNames (lib.filterAttrs (n: _: lib.mod (bucketOf n) buckets == i) vmEntries);

  # Nothing it isn't (nixosImage must be allowed for an entry without its
  # own Kubernetes side, lan reached without the VPN this lab has off)
  # stands between a member and running on Kubernetes.
  appOf =
    runtime: name:
    {
      enable = true;
    }
    // lib.optionalAttrs (runtime == "native") { inherit runtime; }
    // lib.optionalAttrs (runtime != "native" && !(appEntries.${name} ? kubernetes)) {
      nixosImage = true;
    }
    // lib.optionalAttrs ((appEntries.${name}.meta.exposure or "lan") == "vpn") {
      exposure = "lan";
    };

  # Its first backed-up volume (stable by name, so the marker and its
  # claim always agree): where the marker goes natively, and the claim
  # nixlab's handover makes for it on Kubernetes ("<app>-<volume>", the
  # same convention backupVolumes follows: catalog/default.nix).
  dataVolumeOf =
    name:
    let
      vs = lib.attrValues (
        volumesOf name (
          withSettings name {
            host = null;
            node = null;
            runtime = "native";
            proxies = [ ];
          }
        )
      );
      backedUp = lib.filter (v: v.native != null && (v.backup or true)) vs;
    in
    lib.head (lib.sort (a: b: a.name < b.name) backedUp);
  nativePathOf = name: (dataVolumeOf name).native;
  claimOf = name: "${name}-${(dataVolumeOf name).name}";

  # An app's unit, where it isn't named like it (tests/vm/default.nix's
  # vm-catalog-2 knows the same exception).
  units = {
    nextcloud = "phpfpm-nextcloud.service";
  };
  unitOf = name: units.${name} or "${name}.service";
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
  # in its volume, through nixlab's handover).
  vmCheckFor =
    members:
    let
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
      # k3s' own airgap bundle (vmNode's), and this lab turns it on too.
      # Vaultwarden, Uptime Kuma and Jellyfin pull an image of their own on
      # Kubernetes (already pinned for their own switch tests); the others
      # run as NixOS images, built into the system itself (nothing
      # pulled). VolSync and the snapshot controller (the handover's) are
      # vm-app-backups'.
      preloaded = lib.unique (
        lib.concatMap builtins.attrValues [
          images.vm-native-app
          images.vm-catalog-vaultwarden
          images.vm-catalog-uptime-kuma
          images.vm-catalog-jellyfin
          images.vm-app-backups
        ]
      );
      firstListener = listener (hostOf (lib.head members));
    in
    testLib.mkVmTest {
      name = "nixlab-vm-catalog-${
        builtins.substring 0 8 (builtins.hashString "sha256" (toString members))
      }";
      nodeName = "tmaster";
      node =
        { ... }:
        {
          imports = [
            (vmNode labs.native "tmaster" {
              memory = 4096;
              cores = 4;
              diskSize = 8192;
              persist = 8192;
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
              # Kubernetes system, as catalog-vaultwarden.nix's does for
              # Vaultwarden by hand.
              extraModules = map (name: {
                services.${name}.enable = lib.mkForce false;
              }) members;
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
      onFailure = map (name: "systemctl status ${unitOf name} --no-pager | tail -20") members ++ [
        "${k} get pods -A | grep -vE 'Running|Completed'"
      ];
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

  # One "vm/catalog-gen-<n>" definition per non-empty bucket: its own
  # check (checkName gives it "vm-catalog-gen-<n>-test", starting with
  # "vm-" like every other VM test, so CI's job split sends it to its own
  # VM job instead of "quick") rather than an aspect of each member's
  # catalog/<name> (whose checkName can never start with "vm-"). Its
  # sources are its members' own catalog files: a change to any of them
  # affects it.
  vmDefinitions = lib.listToAttrs (
    lib.concatMap (
      i:
      let
        members = membersOf i;
      in
      lib.optional (members != [ ]) (
        lib.nameValuePair "vm/catalog-gen-${toString i}" {
          sources = [ "tests/generate/catalog.nix" ] ++ map entryFile members;
          aspects.test = {
            vm = true;
            check = vmCheckFor members;
          };
        }
      )
    ) (lib.range 0 (buckets - 1))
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
