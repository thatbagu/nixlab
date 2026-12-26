# NixOS VM test of the catalog's Nextcloud switched between its native side
# and its chart (apps.nextcloud.kubernetesSide = "chart"), both ways, with
# its data (modules/apps/handover; Nextcloud's own conversion and hooks:
# catalog/nextcloud.nix handover), on a one-node lab with per-app backups
# to S3 (an S3 target on a second machine: s3.nix), without GitOps: each switch is
# what deploying the edited vars.nix does. Checks that:
# - natively, Nextcloud runs from its NixOS module with a file put over
#   WebDAV, a second account made with occ, the admin login (its
#   /run/secrets copy)
# - runtime = "kubernetes": the node's retire step hands its files over
#   (with the database's dump Nextcloud's last stop took), the takeover Job
#   converts them into the chart's layout and loads the database into the
#   chart's own (nixlab.database, kept on Kubernetes meanwhile), and the
#   chart comes up on them as is (no install over them): the file, both
#   accounts, the admin password (the k8s Secret's), its own steps after
#   the switch done (the ops sidecar: its files rescanned)
# - back to runtime = "native": the retire Job dumps the chart's database
#   into the files' volume and hands it over, the node's takeover converts
#   it back and loads the database, config.php is this side's again, and
#   Nextcloud has the file changed on the chart, both accounts and the
#   admin login
#
# Disk: Nextcloud's own image (apache, over 1GB unpacked) and PostgreSQL's
# on top of the platform's: the same /persist sizing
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
          inherit runtime;
          kubernetesSide = "chart";
          # Its own default is "vpn" (the VPN isn't on in this lab): lan,
          # as the chart's own VM test uses.
          exposure = "lan";
        };
      };
    };
  labs = {
    native = labFor "native";
    kubernetes = labFor "kubernetes";
  };
  # VolSync and the snapshot controller (the handover), Nextcloud's image
  # (the chart's, its conversion's) and PostgreSQL's (nixlab.database, its
  # hooks').
  preloaded = builtins.attrValues images.vm-catalog-nextcloud-chart;
  ns = "${k} -n nextcloud";
  # In the chart's pod: its main container (the image has no curl: HTTP
  # goes from the node, below).
  inPod = cmd: "${ns} exec deploy/nextcloud -c nextcloud -- sh -c ${lib.escapeShellArg cmd}";
  # The admin account's password on each side: the k8s Secret (the chart's
  # pods get it from there), natively sops-nix's copy.
  passwordKube = "${ns} get secret nextcloud-admin-account -o jsonpath='{.data.password}' | base64 -d";
  passwordNative = "cat /run/secrets/nixlab-nextcloud-admin-account-password";
  # Natively Nextcloud's own port (nginx, 8380); on the chart its
  # container's (Apache's 80, the chart's nextcloud.containerPort behind its
  # Service's 8080, from the node, as its probes reach it): with the Host
  # header its trusted_domains needs.
  nativeUrl = "-H 'Host: ${host}' http://127.0.0.1:8380";
  podUrl = "-H 'Host: ${host}' http://$(${ns} get pod -l app.kubernetes.io/name=nextcloud,app.kubernetes.io/component=app -o jsonpath='{.items[0].status.podIP}'):80";
  webdavPath = "/remote.php/dav/files/admin/nixlab-roundtrip.txt";
  ocsUser = "/ocs/v2.php/cloud/user?format=json";
  # The admin login (OCS's current user: 200 signed in, 401 not) and the
  # file over WebDAV, natively.
  nativeAdmin = ''curl -fsS -u "admin:$(${passwordNative})" -H 'OCS-APIRequest: true' -o /dev/null ${nativeUrl}${ocsUser}'';
  nativeGet = ''curl -fsS -u "admin:$(${passwordNative})" ${nativeUrl}${webdavPath}'';
  # (PUTs with their length, --data-binary: a chunked one, curl -T - from
  # a pipe, lands as an empty file behind nginx and PHP-FPM.)
  nativePut =
    content:
    ''curl -fsS -u "admin:$(${passwordNative})" -X PUT --data-binary ${lib.escapeShellArg content} ${nativeUrl}${webdavPath}'';
  # The same on the chart, the password the Secret's.
  kubeCurl = args: ''curl -fsS -u "admin:$(${passwordKube})" ${args}'';
  kubeAdmin = kubeCurl "-H 'OCS-APIRequest: true' -o /dev/null ${podUrl}${ocsUser}";
  kubeGet = kubeCurl "${podUrl}${webdavPath}";
  kubePut =
    content: kubeCurl "-X PUT --data-binary ${lib.escapeShellArg content} ${podUrl}${webdavPath}";
  # A second account, made with occ natively (as Nextcloud's user: its
  # wrapper then runs occ itself, the environment kept), with a fixed
  # password: its own login proves the database (not just the files) came
  # along.
  addUser = ''OC_PASS=nixlab-roundtrip setpriv --reuid=nextcloud --regid=nextcloud --init-groups env USER=nextcloud HOME=/var/lib/nextcloud nextcloud-occ user:add --password-from-env --display-name="Round Trip" roundtrip'';
  userLogin =
    url:
    ''curl -fsS -u "roundtrip:nixlab-roundtrip" -H 'OCS-APIRequest: true' -o /dev/null ${url}${ocsUser}'';
  # The mark the takeover.before hook leaves for Nextcloud's own steps
  # after a switch (natively nextcloud-restored, the ops sidecar on the
  # chart): gone once they ran.
  nativeMark = "/var/lib/nextcloud/config/.nixlab-handover";
  # Rows of some of Nextcloud's tables (its accounts, their groups and
  # properties), read from its database on each side: the same before and
  # after each switch (all of it came, nothing lost on the way).
  countsSql = "select (select count(*) from oc_users) || ' ' || (select count(*) from oc_group_user) || ' ' || (select count(*) from oc_accounts)";
  nativeCounts = "setpriv --reuid=postgres --regid=postgres --init-groups psql -X -tA -d nextcloud -c ${lib.escapeShellArg countsSql}";
  kubeCounts = "${ns} exec nextcloud-db-0 -- psql -X -tA -U nextcloud -d nextcloud -c ${lib.escapeShellArg countsSql}";
  sameCounts = counts: file: ''
    now=$(${counts}); was=$(cat ${file})
    echo "rows (users, group members, accounts): before $was, after $now" >&2
    [ -n "$now" ] && [ "$now" = "$was" ]
  '';
  podMark = "/var/www/html/config/.nixlab-handover";
in
mkVmTest {
  name = "nixlab-nextcloud-chart-roundtrip";
  node =
    { ... }:
    {
      imports = [
        (vmNode labs.native "tmaster" {
          memory = 5120;
          cores = 4;
          diskSize = 8192;
          persist = 16384;
          images = preloaded;
        })
        # The same machine with Nextcloud on Kubernetes, from its chart
        # (the second build): that lab's render; Nextcloud's NixOS module
        # (imported natively) off, with its own units (catalog/nextcloud.nix:
        # not gated on services.nextcloud.enable, their scripts reading
        # what the module sets).
        (alsoSystem {
          option = "runtime";
          value = "native";
          lab = labs.native;
          to = {
            value = "kubernetes";
            lab = labs.kubernetes;
          };
          etc = "kubernetes";
          extraModules = [
            {
              services.nextcloud.enable = lib.mkForce false;
              systemd.services = lib.genAttrs [
                "nextcloud-admin-password"
                "nextcloud-dump"
                "nextcloud-final-dump"
                "nextcloud-restore"
                "nextcloud-handover-config"
                "nextcloud-restored"
                "nextcloud-sso"
              ] (_: lib.mkForce { enable = false; });
              systemd.timers.nextcloud-dump.enable = lib.mkForce false;
            }
          ];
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
      name = "natively, Nextcloud runs from its NixOS module, with data and an account";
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
          waitUntil = "curl -fsS ${nativeUrl}/status.php | grep -c '\"installed\":true' >/dev/null";
          timeout = 600;
        }
        {
          desc = "the admin account's password is the generated secret's";
          waitUntil = nativeAdmin;
          timeout = 300;
        }
        {
          desc = "a file over WebDAV";
          succeed = nativePut "from-native";
          timeout = 300;
        }
        { succeed = "${nativeGet} | grep -qx from-native"; }
        {
          desc = "a second account, made with occ, signs in too";
          succeed = addUser;
          timeout = 120;
        }
        { succeed = userLogin nativeUrl; }
        {
          desc = "the chart's database isn't served while Nextcloud runs natively (its claim only)";
          succeed = "[ -z \"$(${ns} get statefulset nextcloud-db -o name --ignore-not-found)\" ] && ${ns} get pvc nextcloud-db-data";
        }
        {
          desc = "its rows, before the switch";
          succeed = "${nativeCounts} > /tmp/counts-native && cat /tmp/counts-native && [ -s /tmp/counts-native ]";
        }
      ];
    }
    {
      name = "runtime = \"kubernetes\": the chart gets its files, converted, and its database";
      steps = [
        {
          desc = "the node switches (Nextcloud's last stop dumps its database; the retire step hands it over)";
          succeed = "/etc/nixlab-test-kubernetes/bin/switch-to-configuration test";
          timeout = 900;
        }
        {
          desc = "the database was dumped as Nextcloud stopped";
          succeed = "[ -e /persist/var/lib/nextcloud-dumps/stopped ] && [ -s /persist/var/lib/nextcloud-dumps/nextcloud.dump ]";
        }
        {
          desc = "the takeover Job restored, converted and loaded it (failing fast if it fails)";
          succeed = takeoverDone "nextcloud";
          timeout = 2400;
        }
        {
          waitUntil = "${ns} rollout status deploy/nextcloud --timeout=10s";
          timeout = 1800;
        }
        {
          desc = "the files are in the chart's layout: the image's Nextcloud in html/, no NixOS remnants";
          succeed = inPod "[ -s /var/www/html/version.php ] && [ ! -e /var/www/html/config/override.config.php ] && [ -s /var/www/html/config/nixlab-chart.config.php ]";
        }
        {
          desc = "Nextcloud's own steps after the switch ran (the ops sidecar: its files rescanned): the mark is gone";
          waitUntil = inPod "[ ! -e ${podMark} ]";
          timeout = 1200;
        }
        {
          desc = "it answers, installed (never its install page: the chart's entrypoint didn't install over it)";
          waitUntil = "curl -fsS ${podUrl}/status.php | grep -c '\"installed\":true' >/dev/null";
          timeout = 600;
        }
        {
          desc = "the admin login, the k8s Secret's password";
          waitUntil = kubeAdmin;
          timeout = 300;
        }
        {
          desc = "the file, as it was natively";
          succeed = "${kubeGet} | grep -qx from-native";
          timeout = 300;
        }
        {
          desc = "and the account made with occ natively (the database came along)";
          succeed = userLogin podUrl;
        }
        {
          desc = "the database's rows, as they were natively";
          succeed = sameCounts kubeCounts "/tmp/counts-native";
        }
        {
          desc = "the node's copy is kept, stamped";
          succeed = "[ -e /persist/var/lib/nextcloud/.nixlab-retired ]";
        }
        {
          desc = "a file changed here, on the chart; native gets it back";
          succeed = kubePut "from-chart";
          timeout = 300;
        }
        { succeed = "${kubeGet} | grep -qx from-chart"; }
        {
          desc = "its rows, before the switch back";
          succeed = "${kubeCounts} > /tmp/counts-kube && cat /tmp/counts-kube && [ -s /tmp/counts-kube ]";
        }
      ];
    }
    {
      name = "and back to native";
      steps = [
        {
          desc = "the node switches back (the retire Job dumps the chart's database and hands it all over)";
          succeed = "$(cat /tmp/native-system)/bin/switch-to-configuration test";
          timeout = 1800;
        }
        {
          desc = "the retire Job handed it over";
          waitUntil = "[ \"$(${ns} get jobs -l nixlab.dev/handover=retire -o jsonpath='{.items[0].status.succeeded}')\" = 1 ]";
          timeout = 1200;
        }
        {
          waitForUnit = "phpfpm-nextcloud.service";
          timeout = 1800;
        }
        {
          waitUntil = "curl -fsS ${nativeUrl}/status.php | grep -c '\"installed\":true' >/dev/null";
          timeout = 600;
        }
        {
          desc = "the files are in the NixOS layout again, config.php this side's";
          succeed = "[ ! -e /var/lib/nextcloud/html ] && [ ! -e /var/lib/nextcloud/config/nixlab-chart.config.php ] && grep -q \"'datadirectory' => '/var/lib/nextcloud/data'\" /var/lib/nextcloud/config/config.php";
        }
        {
          desc = "Nextcloud's own steps after the switch ran (its files rescanned): the mark is gone";
          waitUntil = "[ ! -e ${nativeMark} ]";
          timeout = 600;
        }
        {
          desc = "the admin login, its /run/secrets copy again";
          waitUntil = nativeAdmin;
          timeout = 300;
        }
        {
          desc = "the file as it was changed on the chart";
          succeed = "${nativeGet} | grep -qx from-chart";
          timeout = 300;
        }
        {
          desc = "and the account made with occ";
          succeed = userLogin nativeUrl;
        }
        {
          desc = "the database's rows, as they were on the chart (loaded whole: pg_dump 17's SQL into this PostgreSQL)";
          succeed = sameCounts nativeCounts "/tmp/counts-kube";
        }
        {
          desc = "the chart's database isn't served any more (its claim kept, at rest)";
          waitUntil = "[ -z \"$(${ns} get statefulset nextcloud-db -o name --ignore-not-found)\" ] && [ -z \"$(${ns} get pods -l app.kubernetes.io/name=nextcloud-db -o name)\" ] && ${ns} get pvc nextcloud-db-data";
          timeout = 300;
        }
        {
          desc = "the takeover says it restored the handover";
          succeed = "grep -c restored /run/nixlab/handover/nextcloud.takeover >/dev/null";
        }
      ];
    }
  ];

  onFailure = [
    "journalctl -u nixlab-handover-nextcloud -u nixlab-handover-retire-nextcloud -u nixlab-handover-after-nextcloud -u nextcloud-final-dump -u nextcloud-restore -u nextcloud-handover-config -u nextcloud-setup -u nextcloud-restored -u phpfpm-nextcloud -u postgresql --no-pager | tail -150"
    "${ns} get all,pvc,jobs -o wide 2>&1; ${ns} describe pods | tail -80"
    "${ns} logs -l nixlab.dev/handover --all-containers --tail=80 2>&1"
    "${ns} logs deploy/nextcloud -c nextcloud --tail=60 2>&1; ${ns} logs deploy/nextcloud -c ops --tail=60 2>&1"
    "curl -sv ${podUrl}/status.php 2>&1; echo"
    (inPod "ls -la /var/www/html/config /var/www/html/data; tail -30 /var/www/html/data/nextcloud.log 2>&1")
    "ls -la /var/lib/nextcloud /var/lib/nextcloud/config /var/lib/nextcloud-dumps 2>&1; tail -30 /var/lib/nextcloud/data/nextcloud.log 2>&1"
  ];
}
