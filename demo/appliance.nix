# The downloadable demo image's "host" side, folded into the same NixOS
# system as the demo lab's node, instead of split across the image and your
# own machine the way tools/install/try.nix's wrapper does it for `sh
# nixlab.sh try`: the local git repository and S3 server it otherwise runs
# on your machine, and the tour (tools/try/tour.py) on the console instead
# of over ssh. Built by tools/install/demo-image.nix; same throwaway-key
# guard as the interactive try (demo/guard.nix: only ever demo/vars.nix and
# its two variants below, never a real lab's).
{
  pkgs,
  vars, # demo/vars.nix, guarded
  masterHostname,
  initialEnv, # nixidyEnv.environmentPackage: uptime-kuma only (served at boot)
  kubernetesEnv, # ... with vaultwarden added (chapter 1's push)
  nativeEnv, # ... + apps.vaultwarden.runtime = "native" (chapter 3's push)
  nativeToplevel, # that variant's own system.build.toplevel (chapter 3's switch)
  # Chapter 5's real error (a misspelled app name) and, for the variant
  # actually running here, that it has none: both evaluated at build time
  # (lab.errors), not inside the image -- the same reason the CI test needs
  # no VM state for this chapter either (tests/vm/try-demo.nix).
  typoError,
  nativeErrors,
}:

let
  inherit (vars) domain username;
  tour = ../tools/try/tour.py;
  # The rendered branch Argo CD reads (vars.nix gitRepository), served from
  # inside this same image instead of your machine: the exact unit
  # tests/vm's own CI test already uses for the same job (rendered-repo.nix).
  repo = import ../tests/vm/rendered-repo.nix {
    inherit pkgs;
    env = initialEnv;
    before = [ "argocd-bootstrap.service" ];
  };
  k = "k3s kubectl";
  stateDir = "/var/lib/nixlab-demo-tour";
  ch2Marker = "${stateDir}/ch2-rebooted";
  refreshArgocd = "${k} -n argocd get applications -o name | xargs -r -I{} ${k} -n argocd annotate {} argocd.argoproj.io/refresh=hard --overwrite";
  serve = render: "${repo.serve}/bin/nixlab-test-serve ${render}";
  vwHost = "vaultwarden.${domain}";
  typoErrorFile = pkgs.writeText "nixlab-demo-typo-error" typoError;
  nativeErrorsFile = pkgs.writeText "nixlab-demo-native-errors" nativeErrors;
  tourWrapper = pkgs.writeShellApplication {
    name = "nixlab-demo-tour";
    runtimeInputs = with pkgs; [
      curl
      iproute2
      gnugrep
      coreutils
      python3
    ];
    text = ''
      mkdir -p ${stateDir}
      ip=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
      cat <<BANNER

      nixlab demo: ${masterHostname} is up.
        From this console: already reachable at https://${vwHost}/ and https://uptime-kuma.${domain}/ (curl -k).
        From your computer: if it can reach this VM directly (bridged networking), add
          ''${ip:-THIS_VM_ADDRESS} uptime-kuma.${domain} ${vwHost}
        to its own /etc/hosts file; behind NAT (VirtualBox, UTM), forward the hypervisor host ports 80 and 443 to this VM first.

      BANNER

      refresh_argocd() { ${refreshArgocd}; }
      export -f refresh_argocd

      export NIXLAB_TRY_STATE="${stateDir}/state"
      export NIXLAB_TRY_CH1_DO="${serve "/etc/nixlab-demo-kubernetes"} && refresh_argocd"
      export NIXLAB_TRY_CH1_CHECK="curl -fsk --resolve ${vwHost}:443:127.0.0.1 https://${vwHost}/alive"

      export NIXLAB_TRY_CH2_DO="[ -f ${ch2Marker} ] || { ${k} -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- sh -c 'echo nothing-drifts > /data/nixlab-try-marker' && ${k} -n vaultwarden delete deployment vaultwarden && sudo rm -f /etc/hostname; }"
      export NIXLAB_TRY_CH2_WAIT="[ -f ${ch2Marker} ] || ${k} -n vaultwarden rollout status deploy/vaultwarden --timeout=5s"
      # then: the first pass through marks itself and reboots for real;
      # tty1's own autologin re-runs this same wrapper on the way back up,
      # where a second pass (the marker already there) just clears it --
      # one real reboot either way, not a command run against itself.
      export NIXLAB_TRY_CH2_THEN="if [ -f ${ch2Marker} ]; then rm -f ${ch2Marker}; else touch ${ch2Marker}; sudo systemctl reboot; fi"
      export NIXLAB_TRY_CH2_CHECK="[ \"\$(hostname)\" = ${masterHostname} ] && ${k} -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- cat /data/nixlab-try-marker | grep -qx nothing-drifts"

      export NIXLAB_TRY_CH3_DO="${serve "/etc/nixlab-demo-native-render"} && refresh_argocd"
      export NIXLAB_TRY_CH3_WAIT="${k} -n vaultwarden get jobs -l nixlab.dev/handover=retire -o jsonpath='{.items[0].status.succeeded}' 2>/dev/null | grep -qx 1"
      export NIXLAB_TRY_CH3_THEN="sudo /etc/nixlab-demo-native/bin/switch-to-configuration test"
      export NIXLAB_TRY_CH3_CHECK="systemctl is-active vaultwarden.service"

      export NIXLAB_TRY_CH4_DO="echo nixlab-try-backup | sudo tee /var/lib/vaultwarden/nixlab-try-marker >/dev/null && sudo systemctl start nixlab-backup-vaultwarden.service"
      export NIXLAB_TRY_CH4_THEN="sudo rm -f /var/lib/vaultwarden/nixlab-try-marker && sudo nixlab-restore-app vaultwarden"
      export NIXLAB_TRY_CH4_CHECK="sudo cat /var/lib/vaultwarden/nixlab-try-marker | grep -qx nixlab-try-backup"

      export NIXLAB_TRY_CH5_DO="cat ${typoErrorFile} >&2; grep -q 'did you mean apps.vaultwarden?' ${typoErrorFile}"
      export NIXLAB_TRY_CH5_THEN="true"
      export NIXLAB_TRY_CH5_CHECK="[ ! -s ${nativeErrorsFile} ]"
      python3 ${tour} run "$@"
    '';
  };
in
{
  imports = [ repo.module ];

  # The local S3 (per-app backups): MinIO, root creds and bucket only --
  # exactly tools/install/try.nix's own setup, just run as a NixOS service
  # here instead of a plain process on your machine. The node's own backups
  # module decrypts the matching secret and talks to it as it would any
  # real S3 target.
  services.minio = {
    enable = true;
    # Marked insecure (known vulnerabilities, upstream gone source-only):
    # fine for this throwaway demo, never reachable from outside this one
    # image (tests/vm/s3.nix's own test fixture does the same).
    package = pkgs.minio.overrideAttrs (o: {
      meta = o.meta // {
        knownVulnerabilities = [ ];
      };
    });
    rootCredentialsFile = pkgs.writeText "nixlab-demo-minio-root" ''
      MINIO_ROOT_USER=minio-admin
      MINIO_ROOT_PASSWORD=minio-admin-secret
    '';
  };
  systemd.services.nixlab-demo-minio-setup = {
    wantedBy = [ "multi-user.target" ];
    after = [ "minio.service" ];
    requires = [ "minio.service" ];
    # mc finds its config directory through the home directory (getent),
    # which a unit's PATH doesn't have by default (tests/vm/s3.nix's own
    # setup needs the same).
    path = [
      pkgs.minio-client
      pkgs.getent
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      for _ in $(seq 60); do
        mc --config-dir /var/lib/nixlab-demo-mc alias set root http://127.0.0.1:9000 minio-admin minio-admin-secret && break
        sleep 1
      done
      mc --config-dir /var/lib/nixlab-demo-mc mb --ignore-existing root/homelab-backup
    '';
  };

  # vars.nix's gitRepository and backups.s3Endpoint point at 10.0.2.2:
  # QEMU/VirtualBox usermode networking's own NAT gateway address, the
  # address your machine answers on for `sh nixlab.sh try`. Here the git
  # server and S3 are this same node, not your machine: alias that address
  # onto whichever interface actually carries this node's own route (not
  # loopback, which confuses k3s' CNI into treating "lo" as a usable
  # external interface, and not a hardcoded interface name, which varies
  # by hypervisor) so the identical vars.nix (demo/guard.nix checks it)
  # reaches them either way.
  systemd.services.nixlab-demo-host-alias = {
    description = "Alias 10.0.2.2 onto this node's own interface (vars.nix's gitRepository, backups.s3Endpoint)";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    before = [
      "k3s.service"
      "minio.service"
      "rendered-repo.service"
    ];
    path = [
      pkgs.iproute2
      pkgs.gawk
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      iface=""
      for _ in $(seq 30); do
        iface=$(ip -o route get 1.1.1.1 2>/dev/null | awk '{print $5; exit}')
        [ -n "$iface" ] || iface=$(ip -o link show up | awk -F': ' '$2 != "lo" {print $2; exit}')
        [ -n "$iface" ] && break
        sleep 1
      done
      ip addr add 10.0.2.2/32 dev "$iface"
    '';
  };
  networking.firewall.allowedTCPPorts = [
    8000
    9000
  ];

  # The pre-rendered pushes chapters 1 and 3 serve (no internet needed
  # inside the image to re-render them live, the same reason the CI test
  # bakes them in: tests/vm/try-demo.nix).
  environment.etc."nixlab-demo-kubernetes".source = kubernetesEnv;
  environment.etc."nixlab-demo-native-render".source = nativeEnv;
  environment.etc."nixlab-demo-native".source = nativeToplevel;

  environment.systemPackages = [ tourWrapper ];

  # The tour on the console: autologin on tty1, then the wrapper above --
  # same engine (tools/try/tour.py) as `sh nixlab.sh try` and the CI test,
  # local commands instead of ssh. Re-logging in (or a reboot) just resumes
  # it: tour.py skips whatever's already marked done in its own state file.
  services.getty.autologinUser = username;
  environment.interactiveShellInit = ''
    if [ "$(id -un)" = "${username}" ] && [ "$(tty 2>/dev/null)" = /dev/tty1 ]; then
      nixlab-demo-tour || true
    fi
  '';
}
