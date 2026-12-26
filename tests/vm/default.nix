# NixOS VM tests: each boots real machines and runs a test from this directory.
# CI runs each in its own job (.github/workflows/ci.yml lists them by name).
# A test file asks for what it needs by name (tests/default.nix, and the
# VM tests' own names below); the args here are what differs between two
# tests from one file.
{
  baseVars,
  callTest,
  pkgs,
  testLib,
  variants,
}@scope:

let
  inherit (pkgs) lib;
  # What a VM test file can ask for by name, besides tests/default.nix's.
  vmScope = {
    # A subtest: every pod in the cluster comes up (all-pods-ready.nix), for
    # tests whose cluster runs a whole render.
    allPodsReady = import ./all-pods-ready.nix { inherit pkgs; };
    # The VM tests' images by group (images.nix).
    images = import ./images.nix { inherit pkgs; };
    k = "k3s kubectl";
    # The S3 target machine, set up before the other machines boot
    # (s3.nix).
    s3 = import ./s3.nix { inherit pkgs; };
    # Waits for an app's takeover Job (modules/apps/handover/app.nix) in
    # namespace ns to complete, failing at once instead when it fails
    # (its init container restarted 3 times: a conflict, a restore error)
    # or when none appears within 5 minutes, with its logs.
    takeoverDone = ns: ''
      k="k3s kubectl -n ${ns}"
      sel="-l nixlab.dev/handover=take-over"
      for i in $(seq 360); do
        [ "$($k get jobs $sel -o jsonpath='{.items[0].status.succeeded}' 2>/dev/null)" = 1 ] && exit 0
        if [ -z "$($k get jobs $sel -o name 2>/dev/null)" ] && [ "$i" -ge 60 ]; then
          echo "no takeover Job in ${ns} after 5 minutes" >&2; $k get all,jobs,pvc >&2; exit 1
        fi
        restarts=$($k get pods $sel -o jsonpath='{.items[*].status.initContainerStatuses[0].restartCount}' 2>/dev/null)
        for r in $restarts; do
          if [ "$r" -ge 3 ]; then
            echo "the takeover in ${ns} keeps failing" >&2; $k logs $sel -c nixlab-handover --tail=40 >&2; exit 1
          fi
        done
        sleep 5
      done
      echo "the takeover in ${ns} didn't finish in 30 minutes" >&2; $k logs $sel -c nixlab-handover --tail=40 >&2; exit 1
    '';
    # testLib.mkVmTest with tmaster as the main machine and, given lab, its
    # specialArgs for tmaster.
    mkVmTest =
      {
        lab ? null,
        ...
      }@args:
      testLib.mkVmTest (
        {
          nodeName = "tmaster";
        }
        // lib.optionalAttrs (lab != null) { specialArgs = lab.specialArgsFor "tmaster"; }
        // removeAttrs args [ "lab" ]
      );
    # A module for a machine that switches between two labs' systems: its
    # own is lab's (nixlabTest.<option> = value), and /etc/nixlab-test-<etc>
    # is its system from to.lab (nixlabTest.<option> = to.value), with
    # extraModules.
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
  };
  # tests/default.nix's callTest, with vmScope's names too.
  callTest =
    file: args:
    scope.callTest file (builtins.intersectAttrs (builtins.functionArgs (import file)) vmScope // args);
in
{
  # NixOS VM test: the real master boots, runs k3s, pushes secrets, installs
  # Argo CD and runs an app (tests/vm/cluster.nix).
  vm-cluster = callTest ./cluster.nix { };
  # NixOS VM test: every layer off; k3s alone deploys an app (tests/vm/minimal.nix).
  vm-minimal = callTest ./minimal.nix { };
  # NixOS VM test: single sign-on end to end, with a WireGuard client VM
  # (tests/vm/sso.nix).
  vm-sso = callTest ./sso.nix { };
  vm-sso-authelia = callTest ./sso-authelia.nix { };
  # NixOS VM test: three masters, no mDNS, losing one (tests/vm/ha.nix).
  vm-ha = callTest ./ha.nix { };
  # A master and a worker: cross-node pod traffic, Services, DNS, kubelet.
  vm-multinode = callTest ./multinode.nix { };
  # nixlab promote two workers, then nixlab remove-node them again, etcd's
  # members checked each way (tests/vm/node-lifecycle.nix).
  vm-node-lifecycle = callTest ./node-lifecycle.nix { };
  # NixOS VM test: a Longhorn backup to NFS, restored into a new volume
  # (tests/vm/longhorn.nix).
  vm-longhorn = callTest ./longhorn.nix { };
  # NixOS VM test: `nix run .#install` installs a blank machine over SSH
  # (tests/vm/install.nix).
  vm-install = callTest ./install.nix { };
  # The same, for an encrypted node on a machine with a TPM.
  vm-install-encrypted = callTest ./install.nix { encrypted = true; };
  # NixOS VM test: HTTPS through the gateway (Traefik, Gateway API), with a
  # cert-manager certificate, behind the edge proxy (tests/vm/gateway.nix).
  vm-gateway = callTest ./gateway.nix { };
  # A fresh cluster bootstrapping every layer through Argo CD, from git.
  vm-bootstrap = callTest ./bootstrap.nix {
    inherit (variants.bootstrap-vm) overrides extraAppModules;
  };
  vm-status-page = callTest ./status-page.nix { };
  vm-native-monitoring = callTest ./native-monitoring.nix { };
  # Moving a native app between two native nodes, no Kubernetes
  # (tests/vm/native-move.nix).
  vm-native-move = callTest ./native-move.nix { };
  # One machine (profile = "single", no Kubernetes) grown into a cluster
  # without reinstalling it: it becomes the first master, a second machine
  # joins, and its app moves onto Kubernetes with its data (tests/vm/grow.nix).
  vm-grow = callTest ./grow.nix { };
  vm-auth = callTest ./auth.nix { };
  vm-tunnel = callTest ./tunnel.nix { };
  vm-native-vpn = callTest ./native-vpn.nix { };
  vm-no-kubernetes = callTest ./no-kubernetes.nix { };
  vm-native-auth = callTest ./native-auth.nix { };
  vm-sso-authelia-native = callTest ./sso-authelia-native.nix { };
  vm-devices = callTest ./devices.nix { };
  vm-compose-native = callTest ./compose-native.nix { };
  # The app catalog, in groups (tests/vm/catalog.nix).
  vm-catalog-1 = callTest ./catalog.nix {
    name = "catalog-1";
    apps = [
      "jellyfin"
      "vaultwarden"
      "uptime-kuma"
      "forgejo"
    ];
  };
  # Nextcloud (its database, Redis, the web server, PHP and their setup) on
  # its own: the heaviest.
  vm-catalog-2 = callTest ./catalog.nix {
    name = "catalog-2";
    apps = [ "nextcloud" ];
    memory = 4096;
    units.nextcloud = "phpfpm-nextcloud.service";
    answersWith.nextcloud = ''"installed":true'';
  };
  vm-compose-app = callTest ./compose-app.nix { };
  vm-nas-app = callTest ./nas-app.nix { };
  vm-no-kubernetes-multi = callTest ./no-kubernetes-multi.nix { };
  vm-exposure = callTest ./exposure.nix { };
  vm-native-app = callTest ./native-app.nix { };
  # A catalog app as a NixOS image on k3s: real systemd in an unprivileged
  # pod (tests/vm/nixos-images.nix).
  vm-nixos-images = callTest ./nixos-images.nix { };
  # Switching the gateway on a running cluster, both ways (tests/vm/gateway-switch.nix).
  vm-gateway-switch = callTest ./gateway-switch.nix { };
  # Switching GitOps engines on a running cluster, both ways (tests/vm/gitops-switch.nix).
  vm-gitops-switch = callTest ./gitops-switch.nix { };
  vm-flux-bootstrap = callTest ./bootstrap.nix {
    inherit (variants.flux-bootstrap-vm) overrides extraAppModules;
    engine = "flux";
  };
  vm-cilium-bootstrap = callTest ./bootstrap.nix {
    inherit (variants.cilium-bootstrap-vm) overrides extraAppModules;
    name = "vm-cilium-bootstrap";
  };
  # Upgrading from the previous release: its render, then the current one over it.
  vm-upgrade = callTest ./upgrade.nix { };
  # NixOS VM test: the UPS shuts the cluster down in order (tests/vm/power.nix).
  vm-power = callTest ./power.nix { };
  # NixOS VM test: remote access over Tailscale (against Headscale), the LAN
  # reached through the master (tests/vm/tailscale.nix).
  vm-tailscale = callTest ./tailscale.nix { };
  # NixOS VM test: the NAS (ZFS mirror, SMB, NFS, snapshots) (tests/vm/nas.nix).
  vm-nas = callTest ./nas.nix { };
  # NixOS VM test: a per-app backup to S3 (tests/vm/s3.nix), append-only
  # (a key that can't delete; the master prunes), a restore, an etcd
  # snapshot off-site (tests/vm/app-backups.nix).
  vm-app-backups = callTest ./app-backups.nix { };
  # NixOS VM test: an app's runtime switched both ways (Kubernetes, native,
  # Kubernetes), its data handed over each time through S3 (tests/vm/s3.nix)
  # (tests/vm/runtime-switch.nix).
  vm-runtime-switch = callTest ./runtime-switch.nix { };
  vm-handover-chart = callTest ./handover-chart.nix { };
  # The declarative runtime switch, killed mid-restore and resumed on its
  # own, with no help from GitOps or a human (tests/vm/handover-resume.nix).
  vm-handover-resume = callTest ./handover-resume.nix { };
  # The catalog's Vaultwarden natively and from its image on Kubernetes,
  # switched between the two with its data (tests/vm/catalog-vaultwarden.nix).
  vm-catalog-vaultwarden = callTest ./catalog-vaultwarden.nix { };
  # The catalog's Uptime Kuma the same way, its admin account made at the
  # first start on each side (tests/vm/catalog-uptime-kuma.nix).
  vm-catalog-uptime-kuma = callTest ./catalog-uptime-kuma.nix { };
  # The catalog's Jellyfin the same way, its admin account made at the
  # first start on each side (tests/vm/catalog-jellyfin.nix).
  vm-catalog-jellyfin = callTest ./catalog-jellyfin.nix { };
  # The catalog's Forgejo the same way, from its chart on Kubernetes
  # (tests/vm/catalog-forgejo.nix).
  vm-catalog-forgejo = callTest ./catalog-forgejo.nix { };
  # The catalog's Nextcloud from its chart on Kubernetes, opt-in
  # (apps.nextcloud.kubernetesSide = "chart"): up through the gateway, the
  # admin account, a restart. A fresh install, no runtime switch
  # (tests/vm/catalog-nextcloud-chart.nix).
  vm-catalog-nextcloud-chart = callTest ./catalog-nextcloud-chart.nix { };
  # The catalog's Immich natively: up through the gateway, its admin
  # account, uploading one photo through its own API, a restart
  # (tests/vm/catalog-immich.nix). The generic VM test
  # (tests/generate/catalog.nix) already covers it natively and as a
  # NixOS image on Kubernetes (its default there); this one adds the
  # authenticated API call that one never makes for any entry.
  vm-catalog-immich = callTest ./catalog-immich.nix { };
  # The catalog's Home Assistant natively: up through the gateway, its
  # onboarding API, a restart (tests/vm/catalog-home-assistant.nix). The
  # generic VM test (tests/generate/catalog.nix) also covers it, natively
  # and as its own image on Kubernetes, always in a bucket of its own
  # (catalog/home-assistant.nix, tests.isolated: its startup cost, not its
  # steady memory, once contended for a shared bucket's cores badly enough
  # to fail a neighbour's own health check); this one adds its onboarding
  # API, which the generic one never checks for any entry.
  vm-catalog-home-assistant = callTest ./catalog-home-assistant.nix { };
  # The catalog import contract (tests/generate/catalog-import.nix): a
  # fixture laid out at a recognized image's own path, imported into the
  # entry's own native volume, then it started on it. Every entry with a
  # NixOS form and one volume worth proving this way gets one (PLAN.md
  # Phase M1b); Nextcloud's and Immich's PostgreSQL stays untouched, in a
  # volume of its own (their own files above). Signal Proxy and Telegram
  # Proxy have no volumes at all: nothing to import, so neither gets one.
  vm-catalog-import-vaultwarden = callTest ./catalog-import-vaultwarden.nix { };
  vm-catalog-import-navidrome = callTest ./catalog-import-navidrome.nix { };
  vm-catalog-import-forgejo = callTest ./catalog-import-forgejo.nix { };
  vm-catalog-import-jellyfin = callTest ./catalog-import-jellyfin.nix { };
  vm-catalog-import-uptime-kuma = callTest ./catalog-import-uptime-kuma.nix { };
  vm-catalog-import-audiobookshelf = callTest ./catalog-import-audiobookshelf.nix { };
  vm-catalog-import-home-assistant = callTest ./catalog-import-home-assistant.nix { };
  vm-catalog-import-nextcloud = callTest ./catalog-import-nextcloud.nix { };
  vm-catalog-import-immich = callTest ./catalog-import-immich.nix { };
  # `nixlab import data`, driving the real CLI end to end (PLAN.md Phase
  # M2): the same fixture-staging approach as the generic test above, but
  # imported through the built tool instead of a hand-written cp/chown
  # (tests/vm/catalog-import-cli.nix). Native, file-only.
  vm-catalog-import-cli = callTest ./catalog-import-cli.nix { };
  # The same CLI, natively, through a database app's own handover load
  # path (--db-dump; Nextcloud: the only entry with one today,
  # tests/vm/catalog-import-cli-db.nix).
  vm-catalog-import-cli-db = callTest ./catalog-import-cli-db.nix { };
  # The same CLI, on Kubernetes (a file-only app: scaled to 0, a helper
  # pod fills its claim, scaled back up, tests/vm/catalog-import-cli-
  # kubernetes.nix).
  vm-catalog-import-cli-kubernetes = callTest ./catalog-import-cli-kubernetes.nix { };
  # Nextcloud native -> its chart on Kubernetes -> native, with data (a file
  # over WebDAV, an account made with occ, the admin login): its files
  # converted, its database dumped and loaded by its hooks
  # (tests/vm/nextcloud-chart-roundtrip.nix).
  vm-nextcloud-chart-roundtrip = callTest ./nextcloud-chart-roundtrip.nix { };
  # Nextcloud native -> its NixOS image on Kubernetes -> native, with data
  # (a file over WebDAV, an account made with occ, the admin login), on
  # both switches (tests/vm/nextcloud-nixos-image-roundtrip.nix).
  vm-nextcloud-nixos-image-roundtrip = callTest ./nextcloud-nixos-image-roundtrip.nix { };
  # The ready-made installer's pairing (tools/install/installer-pairing.nix), what
  # `nixlab start` relies on: found by mDNS, the code on screen, keys only after.
  vm-pairing = import ./pairing.nix { inherit pkgs; };
  # The ready-made installer's USB image builds (its own CI job: it's big).
  installer-iso = import ../../tools/install/installer-iso.nix { inherit pkgs; };
  vm-netboot = callTest ./netboot.nix { vars = baseVars; };
  vm-cold-restore = callTest ./cold-restore.nix { };
  # NixOS VM test: the platform on one machine (profile = "single"), and
  # what it uses (tests/vm/single.nix).
  vm-single = callTest ./single.nix { };
  # NixOS VM test of the demo lab (sh nixlab.sh try), run through the real
  # tour engine, scripted, chapters 1 and 3 (tests/vm/try-demo.nix).
  vm-try-demo = callTest ./try-demo.nix { };
  # NixOS VM test: Blocky as the lab's DNS (dns.provider = "blocky"), on
  # Kubernetes (tests/vm/dns-blocky.nix) and natively
  # (tests/vm/dns-blocky-native.nix), and switching to it and back natively
  # (tests/vm/dns-provider-switch.nix).
  vm-dns-blocky = callTest ./dns-blocky.nix { };
  vm-dns-blocky-native = callTest ./dns-blocky-native.nix { };
  # NixOS VM test: AdGuard Home as the lab's DNS (dns.provider = "adguard"),
  # on Kubernetes (tests/vm/dns-adguard.nix) and natively
  # (tests/vm/dns-adguard-native.nix).
  vm-dns-adguard = callTest ./dns-adguard.nix { };
  vm-dns-adguard-native = callTest ./dns-adguard-native.nix { };
  # NixOS VM test: Technitium DNS Server as the lab's DNS
  # (dns.provider = "technitium"), on Kubernetes
  # (tests/vm/dns-technitium.nix) and natively
  # (tests/vm/dns-technitium-native.nix).
  vm-dns-technitium = callTest ./dns-technitium.nix { };
  vm-dns-technitium-native = callTest ./dns-technitium-native.nix { };
  vm-dns-provider-switch = callTest ./dns-provider-switch.nix { };
  # NixOS VM test: monitoring on the real master, alerts delivered to a
  # stand-in webhook (tests/vm/monitoring.nix).
  vm-monitoring = callTest ./monitoring.nix { };
  vm-monitoring-full = callTest ./monitoring.nix { flavor = "full"; };
}
