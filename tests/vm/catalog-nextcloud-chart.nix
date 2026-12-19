# NixOS VM test of the catalog's Nextcloud from its official nextcloud/helm
# chart on Kubernetes (apps.nextcloud.kubernetesSide = "chart", opt-in: its
# NixOS image stays the default). No runtime switch (its data carried
# between the two: tests/vm/nextcloud-chart-roundtrip.nix): a fresh
# install, apps.nextcloud.fresh = true. Checks that it comes up through
# the gateway over HTTPS with a certificate, the admin account (its
# generated secret) signs in with the install page never open, and a
# restart keeps its data.
{
  pkgs,
  mkVmLab,
  mkVmTest,
  vmNode,
  allLayersOff,
  s3,
}:

let
  inherit (pkgs) lib;
  host = "nextcloud.yourdomain.example.com";
  listener = "https-${lib.replaceStrings [ "." ] [ "-" ] host}";
  lab = mkVmLab {
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      certManager.enable = true;
      nodes.tmaster.address = "192.168.1.2";
      apps.nextcloud = {
        enable = true;
        kubernetesSide = "chart";
        fresh = true;
        # Its own default is "vpn" (the VPN isn't on in this lab): lan,
        # as Forgejo's and Jellyfin's own chart/image VM tests use.
        exposure = "lan";
      };
    };
  };
  images = import ./images.nix { inherit pkgs; };
  # The gateway stack's images: vm-gateway's lab is the same shape as
  # this one's (allLayersOff with metallb, ingress and certManager on),
  # so its images are pinned there already. Not vm-native-app's (a much
  # bigger lab: Argo CD, Longhorn, Pi-hole, the VPN, monitoring, none of
  # which this one runs) or vm-app-backups' (VolSync, the snapshot
  # controller: this test has no runtime switch, fresh = true): preloading images nothing here pulls wasted disk space,
  # which is what hit DiskPressure before, not the lack of room for
  # Nextcloud's own (large) image and nixlab.database's postgres.
  preloaded = lib.unique (
    lib.concatMap builtins.attrValues [
      images.vm-gateway
      images.vm-catalog-nextcloud-chart
    ]
  );
  k = "k3s kubectl";
  ns = "${k} -n nextcloud";
  inPod = cmd: "${ns} exec deploy/nextcloud -c nextcloud -- sh -c ${lib.escapeShellArg cmd}";
  inOps = cmd: "${ns} exec deploy/nextcloud -c ops -- sh -c ${lib.escapeShellArg cmd}";
  # What status.php itself answers (its body, not just the HTTP code),
  # Nextcloud's own log, the admin account's own state (occ user:info,
  # which doesn't need its password) and who can write where: from the
  # main container if it's up to exec into, the ops sidecar (the same
  # image) otherwise.
  diagnoseScript = "curl -s localhost:8080/status.php; echo; tail -50 /var/www/html/data/nextcloud.log 2>/dev/null; php occ user:info admin 2>&1; ls -la /var/www/html /var/www/html/config";
  curlArgs = "--cacert /tmp/ca.crt --resolve ${host}:443:192.168.1.193";
  # status.php is public (it answers anyone), so logins go to an endpoint
  # that needs one: OCS's current user (200 logged in, 401 otherwise).
  whoami = "-H 'OCS-APIRequest: true' -o /dev/null https://${host}/ocs/v2.php/cloud/user?format=json";
  login = passwordExpr: ''curl -fsS ${curlArgs} -u "admin:${passwordExpr}" ${whoami}'';
  # The password as the chart's pods get it: the Secret. On the Kubernetes
  # side the native app's /run/secrets file doesn't exist on the node.
  adminPassword = ''"$(${ns} get secret nextcloud-admin-account -o jsonpath='{.data.password}' | base64 -d)"'';
  wrongLogin = ''! curl -fsS ${curlArgs} -u "admin:wrong" ${whoami}'';
in
mkVmTest {
  name = "nixlab-catalog-nextcloud-chart";
  inherit lab;
  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 4;
        # /persist (not the root disk) holds k3s' datastore, its
        # imported images and the local-path volumes: Nextcloud's own
        # image (over 1GB, unpacked twice by containerd) and
        # nixlab.database's postgres, on top of the gateway stack, filled
        # 8192 (DiskPressure evictions, then k3s' own "no space left on
        # device"). diskSize only sizes the root disk.
        diskSize = 8192;
        persist = 16384;
        images = preloaded;
      })
    ];
    # Preloaded images keep only their tag (no internet to resolve
    # digests), as Forgejo's and Jellyfin's own chart/image VM tests do.
    modules.k8s.stripImageDigests = true;
  };
  extraNodes.s3 = s3.node;
  startFirst = s3.ready;
  subtests = [
    {
      name = "the gateway and its certificate come up";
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
          waitUntil = "${k} -n gateway-system wait --for=condition=Ready certificate/${listener} --timeout=10s";
          timeout = 900;
        }
        {
          desc = "its certificate's Secret has the CA";
          waitUntil = "${k} -n gateway-system get secret ${listener} -o jsonpath='{.data.ca\\.crt}' | base64 -d > /tmp/ca.crt && [ -s /tmp/ca.crt ]";
          timeout = 60;
        }
      ];
    }
    {
      name = "the chart comes up through the gateway, over HTTPS";
      steps = [
        {
          waitUntil = "${ns} rollout status deploy/nextcloud --timeout=10s";
          timeout = 1800;
        }
        {
          desc = "it answers at https://${host}/status.php";
          waitUntil = "curl -fsS ${curlArgs} -o /dev/null https://${host}/status.php";
          timeout = 600;
        }
        {
          desc = "it runs as www-data (uid 33), no capability held";
          succeed = "[ \"$(${inPod "id -u"})\" = 33 ] && ${inPod "grep -qE '^CapEff:[[:space:]]+0+$' /proc/1/status"}";
        }
        {
          # Before this, not after: logging in before the reset is done
          # means logging in with the chart's own throwaway password,
          # which fails (a 401, correctly) - but Nextcloud's bruteforce
          # protection then throttles that IP/account for minutes
          # regardless of how many more attempts follow, including ones
          # with the now-correct password: a `login` waitUntil started
          # before this line polls through the reset at roughly 1/s and
          # racks up exactly those attempts (seen in CI: hundreds of 401s
          # across the whole timeout, "Successfully reset password for
          # admin" long since logged by the ops sidecar, the run still
          # losing the race against its own throttle). Waiting for the
          # sidecar's own line first means the first login attempt below
          # is also the first attempt against this account altogether.
          desc = "the ops sidecar has reset the admin account's password to the secret's";
          waitUntil = "${ns} logs deploy/nextcloud -c ops 2>/dev/null | grep -c 'Successfully reset password for admin' >/dev/null";
          timeout = 600;
        }
        {
          desc = "the admin account's password is the declared secret's";
          waitUntil = login adminPassword;
          timeout = 60;
        }
        { succeed = wrongLogin; }
      ];
    }
    {
      name = "a restart keeps its data";
      steps = [
        {
          succeed = inPod "echo from-chart > /var/www/html/data/.nixlab-vm-marker";
        }
        { succeed = "${k} -n nextcloud delete pod -l app.kubernetes.io/name=nextcloud"; }
        {
          waitUntil = "${ns} rollout status deploy/nextcloud --timeout=10s";
          timeout = 1800;
        }
        {
          waitUntil = "curl -fsS ${curlArgs} -o /dev/null https://${host}/status.php";
          timeout = 600;
        }
        {
          desc = "the marker is still there";
          succeed = "[ \"$(${inPod "cat /var/www/html/data/.nixlab-vm-marker"})\" = from-chart ]";
        }
        {
          waitUntil = login adminPassword;
          timeout = 300;
        }
      ];
    }
  ];
  onFailure = [
    "${ns} get all,pvc -o wide 2>&1; ${ns} describe pods | tail -80"
    "${ns} logs deploy/nextcloud -c nextcloud --tail=80 2>&1"
    # The ops sidecar's own output (its password-reset attempts, or
    # "couldn't reset its password yet"), separately: --all-containers'
    # single stream drowns it in the main container's access log.
    "${ns} logs deploy/nextcloud -c ops --tail=80 2>&1"
    "${inPod diagnoseScript} 2>&1 || ${inOps diagnoseScript} 2>&1"
    # Whether the host's copy of the admin password (sops-nix, read by
    # the login steps above) and the Secret's own copy (what the ops
    # sidecar resets "admin" to) actually agree - never the password
    # itself, only its hash.
    ''
      echo "host /run/secrets copy: $(sha256sum /run/secrets/nixlab-nextcloud-admin-account-password 2>&1 | cut -d' ' -f1)"
      echo "Secret's own copy:      $(${ns} get secret nextcloud-admin-account -o jsonpath='{.data.password}' 2>&1 | base64 -d | sha256sum | cut -d' ' -f1)"
    ''
    # Whether the account's password is the Secret's from inside the pod
    # itself, over plain HTTP (no gateway, no TLS, no bruteforce-triggering
    # history on the way in): isolates a login the gateway/host-side curl
    # above can't reach from one Nextcloud itself is refusing.
    (inOps "curl -s -o /dev/null -w 'in-pod login (the Secrets own copy): %{http_code}\\n' -u \"admin:$(cat /nixlab/secrets/admin-account/password)\" -H 'OCS-APIRequest: true' http://localhost:8080/ocs/v2.php/cloud/user?format=json")
  ];
}
