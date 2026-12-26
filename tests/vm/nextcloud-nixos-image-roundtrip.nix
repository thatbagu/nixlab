# NixOS VM test of the catalog's Nextcloud on both runtimes, and the
# runtime switch between them with its data (modules/apps/handover): on
# Kubernetes as a NixOS image (lib/oci.nix, apps.nextcloud.nixosImage,
# kubernetesSide's own default: Nextcloud has no chart or image of its
# own), natively from its NixOS module (/var/lib/nextcloud, PostgreSQL
# alongside it), on a one-node lab with per-app backups to S3 (an S3 target on a
# second machine: s3.nix). Unlike the chart (converted:
# tests/vm/nextcloud-chart-roundtrip.nix), a NixOS image is Nextcloud as it
# already is natively, so its volumes go as they are; its hooks
# (catalog/nextcloud.nix handover) still leave the mark for Nextcloud's own
# steps after a switch (nextcloud-restored, on both sides: the same NixOS
# module: its file cache reconciled with the files that came).
#
# Kubernetes is the primary build here (not native, as most of this
# catalog's own runtime-switch tests boot): Nextcloud's NixOS image is
# built on the node and added to services.k3s.images only for the lab
# that's actually passed to vmNode (lib/build/mk-nixlab.nix); grafting the
# native system on as the alt build (extraModules, as tests/vm/runtime-switch.nix
# does for its own native alt) leaves that baked in, where force-disabling
# Nextcloud's native module for an alt build the other way around would
# leave the image out of services.k3s.images for the Kubernetes side.
#
# Checks, each side (through a file over WebDAV, its own occ, Nextcloud's
# admin account):
# - on Kubernetes: it boots under systemd in the pod (as tests/vm/nixos-images.nix
#   checks in full; not repeated here), its install page is never open,
#   the generated admin password signs in, a file over WebDAV, a second
#   account made with occ
# - runtime = "native": the node's retire step hands the data over (the
#   pod's own files, and its local PostgreSQL alongside them: no
#   conversion, the same layout on both sides) before Nextcloud starts,
#   with the file, both accounts and the admin password (now its
#   /run/secrets copy) all there, Nextcloud's own steps after the switch
#   done (its files rescanned: the mark gone)
# - back to Kubernetes: the retire Job hands it back (changed natively),
#   the pod's takeover restores it before Nextcloud starts, with
#   everything still there
#
# Disk: Nextcloud's own image (apache, over 1GB unpacked) and its
# PostgreSQL, on top of the platform's images: the same /persist sizing
# tests/vm/catalog-nextcloud-chart.nix ended at (16384) after hitting
# DiskPressure smaller.
{
  pkgs,
  images,
  k,
  alsoSystem,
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
    kubernetes = labFor "kubernetes";
    native = labFor "native";
  };
  # The app's NixOS module, on the native system (as runtime-switch.nix's
  # own native alt build gets it).
  nativeModules = map (a: a.nixos) (
    lib.filter (a: a.node == "tmaster" && a.nixos != null) (
      lib.attrValues labs.native.nixidyEnv.config.nixlab.nativeApps
    )
  );
  # The platform's images (Nextcloud's own image is built on the node:
  # mkNixlab adds it, as tests/vm/nixos-images.nix does), VolSync and the
  # snapshot controller for the handover, and PostgreSQL's (its hooks'
  # image on Kubernetes).
  preloaded =
    builtins.attrValues images.vm-native-app
    ++ map (n: images.vm-app-backups.${n}) [
      "volsync"
      "snapshot-controller"
    ]
    ++ [ images.vm-catalog-nextcloud-chart.postgres ];
  # The mark the takeover.before hook leaves for Nextcloud's own steps
  # after a switch (nextcloud-restored): gone once they ran.
  handedMark = "/var/lib/nextcloud/config/.nixlab-handover";
  # Rows of some of Nextcloud's tables (its accounts, their groups and
  # properties), from its database on each side (natively, and in the
  # pod: the same PostgreSQL as Nextcloud's own module runs): the same
  # before and after each switch.
  countsSql = "select (select count(*) from oc_users) || ' ' || (select count(*) from oc_group_user) || ' ' || (select count(*) from oc_accounts)";
  counts = "setpriv --reuid=postgres --regid=postgres --init-groups psql -X -tA -d nextcloud -c ${lib.escapeShellArg countsSql}";
  sameCounts = now: file: ''
    now=$(${now}); was=$(cat ${file})
    echo "rows (users, group members, accounts): before $was, after $now" >&2
    [ -n "$now" ] && [ "$now" = "$was" ]
  '';
  ns = "${k} -n nextcloud";
  inPod = cmd: "${ns} exec deploy/nextcloud -- sh -c ${lib.escapeShellArg cmd}";
  # The admin account's password where Nextcloud's own module always reads
  # it from (app.secretFiles, lib/catalog.nix): the Secret nixlab mounts in
  # the pod on Kubernetes (the same file a NixOS image's occ wrapper,
  # catalog/nextcloud.nix, reads as root), sops-nix's copy natively.
  passwordPod = "cat /nixlab/secrets/admin-account/password";
  passwordNative = "cat /run/secrets/nixlab-nextcloud-admin-account-password";
  # curl, with the Host header Nextcloud's trusted_domains needs (no
  # gateway in this test: status.php and the WebDAV endpoint are reached
  # on its own port, 8380, directly, as the catalog's other image/chart VM
  # tests reach their apps' own ports).
  curlArgs = "-H 'Host: ${host}' http://127.0.0.1:8380";
  status = "curl -fsS ${curlArgs}/status.php";
  webdavPath = "/remote.php/dav/files/admin/nixlab-roundtrip.txt";
  webdavGet = passwordCmd: ''curl -fsS -u "admin:$(${passwordCmd})" ${curlArgs}${webdavPath}'';
  # A PUT with its length (--data-binary): a chunked one (curl -T -,
  # from a pipe) lands as an empty file behind nginx and PHP-FPM, natively
  # and in its NixOS image: what read back empty here before, its upload,
  # not the switch.
  webdavPut =
    passwordCmd: content:
    ''curl -fsS -u "admin:$(${passwordCmd})" -X PUT --data-binary ${lib.escapeShellArg content} ${curlArgs}${webdavPath}'';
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
    { ... }:
    {
      imports = [
        (vmNode labs.kubernetes "tmaster" {
          memory = 5120;
          cores = 4;
          diskSize = 8192;
          persist = 16384;
          images = preloaded;
        })
        # The same machine with Nextcloud native (the second build): that
        # lab's render and settings, and the app's NixOS module.
        (alsoSystem {
          option = "runtime";
          value = "kubernetes";
          lab = labs.kubernetes;
          to = {
            value = "native";
            lab = labs.native;
          };
          etc = "native";
          extraModules = nativeModules;
        })
      ];
      modules.k8s.stripImageDigests = true;
      system.switch.enable = true;
      environment.systemPackages = [ pkgs.curl ];
    };

  extraNodes.s3 = s3.node;
  startFirst = s3.ready;

  subtests = [
    {
      name = "on Kubernetes, Nextcloud runs as a NixOS image, with data and an account";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        { succeed = "readlink -f /run/current-system > /tmp/kubernetes-system"; }
        {
          waitUntil = "${ns} rollout status deploy/nextcloud --timeout=10s";
          timeout = 1800;
        }
        {
          desc = "systemd is PID 1 in the pod, under its RuntimeClass (its full boot: tests/vm/nixos-images.nix)";
          succeed = "[ \"$(${ns} get pod -l app.kubernetes.io/name=nextcloud -o jsonpath='{.items[0].spec.runtimeClassName}')\" = nixlab-systemd ] && [ \"$(${inPod "/run/current-system/sw/bin/systemctl is-system-running"})\" = running ]";
        }
        {
          desc = "it answers; its install page was never open (status.php says installed, not just that it answers)";
          waitUntil = inPod status;
          timeout = 600;
        }
        { succeed = inPod "${status} | grep -c '\"installed\":true' >/dev/null"; }
        {
          desc = "the admin account's password is the generated secret's (the mounted Secret); a wrong one doesn't sign in";
          waitUntil = inPod (webdavPut passwordPod "from-kubernetes");
          timeout = 300;
        }
        {
          desc = "the file reads back here";
          succeed = inPod (webdavGet passwordPod) + " | grep -qx from-kubernetes";
        }
        { succeed = inPod wrongLogin; }
        {
          desc = "a second account, made with occ, signs in too";
          succeed = inPod addUser;
          timeout = 120;
        }
        { succeed = inPod userLogin; }
        {
          desc = "its rows, before the switch";
          succeed = "${inPod counts} > /tmp/counts-kube && cat /tmp/counts-kube && [ -s /tmp/counts-kube ]";
        }
      ];
    }
    {
      name = "runtime = \"native\": the data (and both accounts) go along";
      steps = [
        {
          desc = "the node switches to its native system (its takeover waits for the retire Job)";
          succeed = "/etc/nixlab-test-native/bin/switch-to-configuration test";
          timeout = 1800;
        }
        {
          desc = "the retire Job handed the volumes over (its own files, and its local PostgreSQL, unconverted)";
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
          desc = "Nextcloud's own steps after the switch ran (its files rescanned): the mark is gone";
          waitUntil = "[ ! -e ${handedMark} ] && systemctl show -p Result --value nextcloud-restored.service | grep -qx success";
          timeout = 600;
        }
        {
          desc = "with the file, as it was on Kubernetes";
          succeed = "${webdavGet passwordNative} | grep -qx from-kubernetes";
          timeout = 300;
        }
        {
          desc = "and both accounts: the admin's generated password (its /run/secrets copy again), and the second account made with occ";
          succeed = userLogin;
        }
        {
          desc = "the database's rows, as they were on Kubernetes";
          succeed = sameCounts counts "/tmp/counts-kube";
        }
        {
          desc = "a file put here, natively; Kubernetes gets it back";
          succeed = webdavPut passwordNative "from-native";
          timeout = 300;
        }
        { succeed = "${webdavGet passwordNative} | grep -qx from-native"; }
        {
          desc = "its rows, before the switch back";
          succeed = "${counts} > /tmp/counts-native && cat /tmp/counts-native && [ -s /tmp/counts-native ]";
        }
      ];
    }
    {
      name = "and back to Kubernetes";
      steps = [
        {
          desc = "the node switches back (its retire step hands the data over)";
          succeed = "$(cat /tmp/kubernetes-system)/bin/switch-to-configuration test";
          timeout = 900;
        }
        {
          desc = "the takeover Job restores it (failing fast if it fails)";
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
          desc = "Nextcloud's own steps after the switch ran in the pod too: the mark is gone";
          waitUntil = inPod "[ ! -e ${handedMark} ]";
          timeout = 600;
        }
        {
          desc = "the file as it was natively, and both accounts (no reset, nothing to race: the Secret is the same value sops-nix kept)";
          waitUntil = inPod (webdavGet passwordPod) + " | grep -qx from-native";
          timeout = 300;
        }
        {
          desc = "the database's rows, as they were natively";
          succeed = sameCounts (inPod counts) "/tmp/counts-native";
        }
        { succeed = inPod userLogin; }
        {
          desc = "the takeover says it restored the handover";
          succeed = "grep -c restored /run/nixlab/handover/nextcloud.takeover >/dev/null";
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u nixlab-handover-nextcloud -u nixlab-handover-retire-nextcloud -u phpfpm-nextcloud -u postgresql -u nextcloud-restore -u nextcloud-handover-config -u nextcloud-setup -u nextcloud-restored --no-pager | tail -120"
    "${ns} get all,pvc,jobs -o wide 2>&1; ${ns} describe pods | tail -80"
    "${ns} logs -l nixlab.dev/handover=retire --tail=60 2>&1; ${ns} logs deploy/nextcloud --all-containers --tail=60 2>&1"
    (inPod "curl -s ${curlArgs}/status.php; echo; /run/current-system/sw/bin/systemctl --failed --no-pager")
  ];
}
