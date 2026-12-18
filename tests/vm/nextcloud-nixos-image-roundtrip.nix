# NixOS VM test of the catalog's Nextcloud on both runtimes, and the
# runtime switch between them with its data (lib/handover.nix): natively
# from its NixOS module (/var/lib/nextcloud, PostgreSQL alongside it), on
# Kubernetes as a NixOS image (lib/oci.nix, apps.nextcloud.nixosImage,
# kubernetesSide's own default: Nextcloud has no chart or image of its
# own), on a one-node lab with per-app backups to S3 (MinIO on a second
# machine: s3.nix). Unlike the chart (tests/vm/catalog-nextcloud-chart.nix,
# move.enable = false: a fresh install, not carried), a NixOS image is
# Nextcloud as it already is natively, so its handover is the plain one
# (movable, lib/catalog.nix: an entry with no Kubernetes side of its own is
# always movable, whatever its handover overrides say about the chart's).
# Checks, each side (through a file over WebDAV, its own occ, Nextcloud's
# admin account):
# - natively, Nextcloud's install page is never open and the generated
#   admin password signs in
# - runtime = "kubernetes": the node's retire step hands the data over
#   (its NixOS module's own files, and its local PostgreSQL alongside it:
#   no conversion, the same layout on both sides), the pod's takeover
#   restores it before Nextcloud starts, under systemd in the pod, and a
#   file put there over WebDAV, a second account made with occ, and the
#   admin account (its password now the Kubernetes Secret's, mounted
#   where the module always reads it) are all there
# - back to native: the retire Job hands it back (changed on Kubernetes),
#   the node's takeover restores it, and Nextcloud starts with it (the
#   file, both accounts, the admin password its /run/secrets copy again)
#
# Disk: Nextcloud's own image (apache, over 1GB unpacked) and its
# PostgreSQL, on top of the platform's images: the same /persist sizing
# tests/vm/catalog-nextcloud-chart.nix ended at (16384) after hitting
# DiskPressure smaller.
{
  pkgs,
  images,
  k,
  mkVmLab,
  mkVmTest,
  vmNode,
  allLayersOff,
  s3,
  takeoverDone,
}:

let
  inherit (pkgs) lib;
  host = "nextcloud.yourdomain.example.com";
  labFor =
    runtime:
    mkVmLab {
      overrides = allLayersOff // {
        nodes.tmaster.address = "192.168.1.2";
        backups = {
          target = "s3://homelab-backup@us-east-1/apps";
          s3Endpoint = "http://192.168.1.1:9000";
          apps.enable = true;
        };
        apps.nextcloud = {
          enable = true;
          nixosImage = true;
          # Its own default is "vpn" (the VPN isn't on in this lab): lan,
          # as the chart's own VM test and the plain nixos-images.nix test use.
          exposure = "lan";
        }
        // lib.optionalAttrs (runtime == "native") { inherit runtime; };
      };
    };
  labs = {
    native = labFor "native";
    kubernetes = labFor "kubernetes";
  };
  # The platform's images (Nextcloud's own image is built on the node:
  # mkNixlab adds it, as tests/vm/nixos-images.nix does), and VolSync and
  # the snapshot controller for the handover.
  preloaded =
    builtins.attrValues images.vm-native-app
    ++ map (n: images.vm-app-backups.${n}) [
      "volsync"
      "snapshot-controller"
    ];
  ns = "${k} -n nextcloud";
  inPod = cmd: "${ns} exec deploy/nextcloud -- sh -c ${lib.escapeShellArg cmd}";
  # The admin account's password where Nextcloud's own module always reads
  # it from (app.secretFiles, lib/catalog.nix): sops-nix's copy natively,
  # the Secret nixlab mounts in the pod on Kubernetes (the same file a
  # NixOS image's occ wrapper, catalog/nextcloud.nix, reads as root).
  passwordNative = "cat /run/secrets/nixlab-nextcloud-admin-account-password";
  passwordPod = "cat /nixlab/secrets/admin-account/password";
  # curl, with the Host header Nextcloud's trusted_domains needs (no
  # gateway in this test: status.php and the WebDAV endpoint are reached
  # on its own port, 8380, directly, as the catalog's other image/chart VM
  # tests reach their apps' own ports).
  curlArgs = "-H 'Host: ${host}' http://127.0.0.1:8380";
  status = "curl -fsS ${curlArgs}/status.php";
  webdavPath = "/remote.php/dav/files/admin/nixlab-roundtrip.txt";
  webdavGet = passwordCmd: ''curl -fsS -u "admin:$(${passwordCmd})" ${curlArgs}${webdavPath}'';
  webdavPut =
    passwordCmd: content:
    ''printf '%s' ${lib.escapeShellArg content} | curl -fsS -u "admin:$(${passwordCmd})" -T - ${curlArgs}${webdavPath}'';
  wrongLogin = ''! curl -fsS -u "admin:wrong" ${curlArgs}${webdavPath}'';
  # A second account, made with occ (nextcloud-occ: catalog/nextcloud.nix,
  # root goes through setpriv in a NixOS image, directly natively), with a
  # fixed password; its own login proves the account (not just the file)
  # came along too.
  addUser = ''OC_PASS=nixlab-roundtrip nextcloud-occ user:add --password-from-env --display-name="Round Trip" roundtrip'';
  userLogin = ''curl -fsS -u "roundtrip:nixlab-roundtrip" ${curlArgs}/ocs/v2.php/cloud/user?format=json -H 'OCS-APIRequest: true' -o /dev/null'';
in
mkVmTest {
  name = "nixlab-nextcloud-nixos-image-roundtrip";
  node =
    { config, extendModules, ... }:
    {
      imports = [
        (vmNode labs.native "tmaster" {
          memory = 5120;
          cores = 4;
          diskSize = 8192;
          persist = 16384;
          images = preloaded;
        })
      ];
      options.nixlabTest.runtime = lib.mkOption {
        type = lib.types.str;
        default = "native";
      };
      config = {
        _module.args = lib.mapAttrs (_: lib.mkDefault) (labs.native.specialArgsFor "tmaster");
        modules.k8s.stripImageDigests = true;
        system.switch.enable = true;
        environment.systemPackages = [ pkgs.curl ];

        # The same machine with Nextcloud on Kubernetes (the second
        # build): that lab's render and settings; its NixOS module
        # (imported natively, as part of the primary build above) off, so
        # the alt build doesn't try to run Nextcloud both ways at once.
        environment.etc."nixlab-test-kubernetes" = lib.mkIf (config.nixlabTest.runtime == "native") {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.runtime = "kubernetes";
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.kubernetes.specialArgsFor "tmaster");
                  services.nextcloud.enable = lib.mkForce false;
                  # catalog/nextcloud.nix's own units (nextcloud-admin-password
                  # and friends) aren't gated on services.nextcloud.enable
                  # (nothing in nixlab ever needs that: a lab either imports
                  # Nextcloud's NixOS module, running, or doesn't): with it
                  # forced off for this alt build, their scripts reference
                  # config the (disabled) module no longer sets (its nginx
                  # vhost's webroot), so they're forced off too.
                  systemd.services = lib.genAttrs [
                    "nextcloud-admin-password"
                    "nextcloud-dump"
                    "nextcloud-restore"
                    "nextcloud-restored"
                    "nextcloud-sso"
                  ] (_: lib.mkForce { enable = false; });
                }
              ];
            }).config.system.build.toplevel;
        };
      };
    };

  extraNodes.s3 = s3.node;
  startFirst = s3.ready;

  subtests = [
    {
      name = "natively, Nextcloud runs from its NixOS module";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        { succeed = "readlink -f /run/current-system > /tmp/native-system"; }
        {
          waitForUnit = "phpfpm-nextcloud.service";
          timeout = 1200;
        }
        {
          waitUntil = status;
          timeout = 600;
        }
        {
          desc = "its install page was never open: INSTALL_LOCK is the NixOS module's own default (status.php says installed, not just that it answers)";
          succeed = "${status} | grep -c '\"installed\":true' >/dev/null";
        }
        {
          desc = "the admin account's password is the generated secret's; a wrong one doesn't sign in";
          waitUntil = webdavPut passwordNative "from-native";
          timeout = 300;
        }
        { succeed = wrongLogin; }
        {
          desc = "a second account, made with occ, signs in too";
          succeed = addUser;
          timeout = 120;
        }
        { succeed = userLogin; }
      ];
    }
    {
      name = "runtime = \"kubernetes\": the data (and both accounts) go along";
      steps = [
        {
          desc = "the node switches to the system with Nextcloud on Kubernetes (its retire step hands the data over: its own files and its local PostgreSQL, unconverted)";
          succeed = "/etc/nixlab-test-kubernetes/bin/switch-to-configuration test";
          timeout = 1800;
        }
        {
          desc = "the pod's takeover restores it before Nextcloud starts (failing fast if it fails)";
          succeed = takeoverDone "nextcloud";
          timeout = 2400;
        }
        {
          waitUntil = "${ns} rollout status deploy/nextcloud --timeout=10s";
          timeout = 1200;
        }
        {
          desc = "the native side is gone";
          fail = "systemctl is-active phpfpm-nextcloud.service";
        }
        {
          desc = "systemd is PID 1 in the pod, under its RuntimeClass (lib/oci.nix), and the system is up";
          succeed = "[ \"$(${ns} get pod -l app.kubernetes.io/name=nextcloud -o jsonpath='{.items[0].spec.runtimeClassName}')\" = nixlab-systemd ] && [ \"$(${inPod "/run/current-system/sw/bin/systemctl is-system-running"})\" = running ]";
        }
        {
          desc = "it answers, with the file from before (over WebDAV, as it was written)";
          waitUntil = inPod status;
          timeout = 600;
        }
        {
          desc = "the admin account signs in with the same generated password (the Secret nixlab mounts here is the same value sops-nix kept natively: no reset, nothing to race), and the file is the one written before the switch";
          waitUntil = inPod (webdavGet passwordPod) + " | grep -qx from-native";
          timeout = 300;
        }
        {
          desc = "the second account (made with occ, before the switch) is still there and signs in";
          succeed = inPod userLogin;
        }
        {
          desc = "a file put here, over WebDAV; the native side gets it back";
          succeed = inPod (webdavPut passwordPod "from-kubernetes");
          timeout = 300;
        }
      ];
    }
    {
      name = "and back natively";
      steps = [
        {
          desc = "the node switches back (its takeover waits for the retire Job)";
          succeed = "$(cat /tmp/native-system)/bin/switch-to-configuration test";
          timeout = 1800;
        }
        {
          desc = "the retire Job handed the volumes over";
          waitUntil = "[ \"$(${ns} get jobs -l nixlab.dev/handover=retire -o jsonpath='{.items[0].status.succeeded}')\" = 1 ]";
          timeout = 900;
        }
        {
          waitForUnit = "phpfpm-nextcloud.service";
          timeout = 1200;
        }
        {
          waitUntil = status;
          timeout = 600;
        }
        {
          desc = "the file as it was on Kubernetes";
          succeed = webdavGet passwordNative + " | grep -qx from-kubernetes";
          timeout = 300;
        }
        {
          desc = "and the account (made with occ on Kubernetes)";
          succeed = userLogin;
        }
        {
          desc = "the admin password is the secret's again (its own copy, /run/secrets)";
          succeed = webdavGet passwordNative + " >/dev/null";
        }
        {
          desc = "the takeover says it restored the handover";
          succeed = "grep -c restored /run/nixlab/handover/nextcloud.takeover >/dev/null";
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u nixlab-handover-nextcloud -u nixlab-handover-retire-nextcloud -u phpfpm-nextcloud -u postgresql --no-pager | tail -80"
    "${ns} get all,pvc,jobs -o wide 2>&1; ${ns} describe pods | tail -80"
    "${ns} logs -l nixlab.dev/handover=retire --tail=60 2>&1; ${ns} logs deploy/nextcloud --all-containers --tail=60 2>&1"
    (inPod "curl -s ${curlArgs}/status.php; echo; /run/current-system/sw/bin/systemctl --failed --no-pager")
  ];
}
