# NixOS VM test of the demo lab (sh nixlab.sh try), run through the real
# tour engine (tools/try/tour.py), scripted, so neither can rot: chapter 1
# ("one line adds an app") pushes a render with Vaultwarden added into the
# machine's own served git repository (like gitops.nix's bootstrapVm;
# rendered-repo.nix), and Argo CD deploys it; chapter 2 ("nothing drifts")
# deletes that Deployment and deletes /etc/hostname by hand, both without
# touching vars.nix -- Argo CD's self-heal (tour.py's wait_check) puts the
# Deployment back on its own, and a real reboot (the test driver's
# shutdown/start, not a command run on the guest: it can't wait for itself to
# come back) proves the machine rebuilds from the declared config too, data
# on its volume kept throughout; chapter 3 ("runtime switch, with data")
# pushes a render with it taken off Kubernetes (runtime = "native") and
# switches the node to a pre-built system with its native module -- a real
# lab instead runs `nixlab upgrade` there to rebuild itself from the pushed
# main branch (what `sh nixlab.sh try` actually does; this VM has no internet
# to do that itself); chapter 4 ("restore from a backup") backs Vaultwarden's
# (now native) data up and restores it, the same per-app backup and restore
# a real lab's own commands trigger; chapter 5 ("typed config catches a
# typo") needs no VM state: a misspelled app name's real error (evaluated
# outside the guest, labs.typo below) is the same one `nix flake check`
# throws, before anything reaches a real machine.
{
  allPodsReady,
  pkgs,
  images,
  k,
  mkVmLab,
  testLib,
  vmNode,
  allLayersOff,
  soloMaster,
  s3,
}:

let
  inherit (pkgs) lib;
  domain = "yourdomain.example.com"; # baseVars' own (template/vars.nix)
  ip = "192.168.1.2";
  tour = ../../tools/try/tour.py;
  base = allLayersOff // {
    profile = "single"; # one node: k3s' own load balancer, no MetalLB needed
    gitops.enable = true;
    gitRepository = "http://${ip}:8000/rendered.git";
    ingress.enable = true;
    certManager.enable = true;
    backups = {
      target = "s3://homelab-backup@us-east-1/apps";
      s3Endpoint = "http://192.168.1.1:9000";
      apps.enable = true;
    };
  };
  labs = {
    # Before chapter 1: Uptime Kuma only (what the demo VM serves itself at boot).
    initial = mkVmLab {
      overrides = base // {
        apps.uptime-kuma.enable = true;
      };
      replace.nodes.tmaster = soloMaster ip;
    };
    # After chapter 1: Vaultwarden added, on Kubernetes (the default).
    kubernetes = mkVmLab {
      overrides = base // {
        apps = {
          uptime-kuma.enable = true;
          vaultwarden = {
            enable = true;
            exposure = "lan"; # VPN-only by default: this lab has no VPN
          };
        };
      };
      replace.nodes.tmaster = soloMaster ip;
    };
    # After chapter 3: Vaultwarden off Kubernetes (runtime = "native").
    native = mkVmLab {
      overrides = base // {
        apps = {
          uptime-kuma.enable = true;
          vaultwarden = {
            enable = true;
            exposure = "lan";
            runtime = "native";
          };
        };
      };
      replace.nodes.tmaster = soloMaster ip;
    };
    # Chapter 5's typo: the same apps as `kubernetes`, plus a misspelled
    # app name -- never built or booted, only evaluated, for its real
    # error (lab.errors: lib/build/mk-nixlab.nix), the same one `nix flake
    # check` (or any other nix command against this flake) would throw.
    typo = mkVmLab {
      overrides = base // {
        apps = {
          uptime-kuma.enable = true;
          vaultwarden = {
            enable = true;
            exposure = "lan";
          };
          vualtwarden.enable = true;
        };
      };
      replace.nodes.tmaster = soloMaster ip;
    };
  };
  # Chapter 5's real error (the unknown app, naming the closest one) and,
  # for the fixed side, that the currently-running lab has none: both
  # evaluation only, so the chapter needs no VM state and no nix run inside
  # the guest (which has no internet to evaluate its own flake with).
  typoError = lib.concatStringsSep "\n" labs.typo.errors;
  nativeErrors = lib.concatStringsSep "\n" labs.native.errors;
  # The rendered branch, served by the node itself (gitRepository, above).
  repo = import ./rendered-repo.nix {
    inherit pkgs;
    env = labs.initial.nixidyEnv.environmentPackage;
    before = [ "argocd-bootstrap.service" ];
  };
  notDone = "${repo.argoApps} | grep -v 'Synced *Healthy'";
  # The declared hostname (vars.nix, like local-vm.nix's own master lookup):
  # chapter 2 checks the machine comes back as this, not a hand-edited one.
  masterHostname = labs.initial.vars.nodes.tmaster.hostname;
  # Every image any of the three renders uses (no internet to pull them).
  preloaded =
    builtins.attrValues images.vm-bootstrap
    ++ builtins.attrValues images.vm-catalog-uptime-kuma
    ++ builtins.attrValues images.vm-catalog-vaultwarden;
  vwHost = "vaultwarden.${domain}";
  # Argo CD polls on its own schedule; nudge it right after a push instead
  # of waiting out that schedule (every app, including the per-app
  # backup credentials' own one: modules/k8s/platform/core/secrets.nix).
  refreshArgocd = "${k} -n argocd get applications -o name | xargs -r -I{} ${k} -n argocd annotate {} argocd.argoproj.io/refresh=hard --overwrite";
  # The tour's chapters, scripted: real commands against this network,
  # the same shape tools/install/try.nix sets up for a real run (there:
  # ssh and a real git push; here: the node's own shell, nixlab-test-serve
  # standing in for the push CI would otherwise render).
  tourRun = chapter: extraEnv: ''
    env ${
      lib.concatStringsSep " " (lib.mapAttrsToList (n: v: "${n}=${lib.escapeShellArg v}") extraEnv)
    } \
      NIXLAB_TRY_SCRIPTED=1 python3 ${tour} run --chapters ${toString chapter}
  '';
in
testLib.mkVmTest {
  name = "nixlab-try-demo";
  nodeName = "tmaster";
  node =
    { config, extendModules, ... }:
    {
      imports = [
        # labs.native, not labs.initial: a lab's native modules are baked
        # into its own modulesFor at this point, not reachable later by
        # extendModules' _module.args (which only userVars/derived read
        # dynamically) -- like catalog-vaultwarden.nix, Vaultwarden's
        # native module is imported either way, off below at boot, on in
        # the pre-built alternate.
        (vmNode labs.native "tmaster" {
          memory = 4096;
          cores = 4;
          diskSize = 8192;
          # Chapter 2's reboot is real work on top of chapters 1 and 3's own
          # (a full boot cycle, the extra Deployment churn): 12288 (plenty
          # before chapter 2 existed) left the image filesystem stuck at the
          # 93% kubelet gives up on freeing anything; 16384, like
          # cluster.nix/longhorn.nix's own single-node k3s labs, isn't.
          persist = 16384;
          images = preloaded;
        })
        repo.module
      ];
      # Whether this evaluation IS the pre-built alternate (below), so it
      # doesn't try to build another one of itself (infinite extendModules).
      options.nixlabTest.alt = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      config = {
        _module.args = lib.mapAttrs (_: lib.mkDefault) (labs.initial.specialArgsFor "tmaster");
        # Boots with it off (labs.initial/labs.kubernetes never run it
        # natively); mkIf, not a plain mkForce, so the pre-built
        # alternate (nixlabTest.alt) isn't stuck with this definition too.
        services.vaultwarden.enable = lib.mkIf (!config.nixlabTest.alt) (lib.mkForce false);
        # Preloaded images keep only their tag (no internet to resolve digests).
        modules.k8s.stripImageDigests = true;
        system.switch.enable = true;
        # documentation.doc.enable (on by default) pulls in every
        # systemPackage's own "doc" output it can find, including
        # pkgs.python3's (its Sphinx build, broken upstream right now):
        # off here the same way the installer images already turn it off,
        # since nothing here reads man pages or html docs either.
        documentation.enable = lib.mkForce false;
        environment.systemPackages = [
          pkgs.curl
          pkgs.python3
        ];
        # Chapter 3's native side, pre-built (like catalog-vaultwarden.nix):
        # the node's own system with Vaultwarden's NixOS module, so the
        # switch doesn't need this VM's (nonexistent) internet access.
        environment.etc."nixlab-try-native" = lib.mkIf (!config.nixlabTest.alt) {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.alt = true;
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.native.specialArgsFor "tmaster");
                }
              ];
            }).config.system.build.toplevel;
        };
      };
    };

  # The S3 target (s3.nix), up before tmaster boots: per-app backups carry
  # the runtime switch's data through it.
  extraNodes.s3 = s3.node;
  startFirst = s3.ready;

  subtests = [
    {
      name = "the cluster comes up and Argo CD bootstraps the initial render";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          waitUntil = "${k} get nodes | grep -w Ready";
          timeout = 1800;
        }
        { waitForUnit = "rendered-repo.service"; }
        { waitUntil = "curl -sf http://${ip}:8000/rendered.git/info/refs | grep -c k8s-rendered"; }
        {
          waitForUnit = "argocd-bootstrap.service";
          timeout = 1800;
        }
        {
          desc = "Uptime Kuma is up; Vaultwarden isn't there yet";
          waitUntil = "[ -z \"$(${notDone})\" ]";
          timeout = 1800;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "the tour, chapter 1: one line adds Vaultwarden";
      steps = [
        {
          succeed = tourRun 1 {
            NIXLAB_TRY_CH1_DO = "${repo.serve}/bin/nixlab-test-serve ${labs.kubernetes.nixidyEnv.environmentPackage} && ${refreshArgocd}";
            NIXLAB_TRY_CH1_CHECK = "curl -fsk --resolve ${vwHost}:443:${ip} https://${vwHost}/alive";
          };
          # Covers tour.py's own CHECK_TRIES (default 120 * 5s = 600s) with
          # margin: Argo CD's per-app backup credentials (a separate
          # Application) and the app itself converge on their own schedule.
          timeout = 1200;
        }
      ];
    }
    {
      name = "the tour, chapter 2: nothing drifts";
      steps = [
        {
          waitUntil = "${k} -n vaultwarden rollout status deploy/vaultwarden --timeout=10s";
          timeout = 300;
        }
        {
          succeed = tourRun 2 {
            # /etc/hostname is deleted, not overwritten: it (like most of
            # environment.etc) is a symlink into the Nix store, read-only --
            # a hand edit on a real lab would just as likely be "rm" (a
            # package's config, deleted by mistake) as an overwrite.
            NIXLAB_TRY_CH2_DO = "${k} -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- sh -c 'echo nothing-drifts > /data/nixlab-try-marker' && ${k} -n vaultwarden delete deployment vaultwarden && rm -f /etc/hostname";
            # Argo CD's self-heal, not a push: nothing was committed, so
            # there's nothing for it to notice but the live state no longer
            # matching what it last applied.
            NIXLAB_TRY_CH2_WAIT = "${k} -n vaultwarden rollout status deploy/vaultwarden --timeout=5s";
            NIXLAB_TRY_CH2_CHECK = "${k} -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- cat /data/nixlab-try-marker | grep -qx nothing-drifts";
            # No NIXLAB_TRY_CH2_THEN here: the reboot that proves the machine
            # side comes next, as the test driver's own shutdown/start, not a
            # `reboot` run from inside this chapter -- tour.py runs on the
            # guest itself when scripted, so it can't wait for a machine it
            # just rebooted out from under itself (tools/install/try.nix's
            # real run instead reboots over ssh, from the host, and can).
          };
          # Argo CD's controller watches the cluster directly, not only git,
          # so self-heal is usually quick; covers tour.py's own WAIT_TRIES +
          # CHECK_TRIES (180 * 5s + 120 * 5s = 1500s) with margin.
          timeout = 1500;
        }
        {
          desc = "the machine really is broken right now, before the reboot that fixes it";
          succeed = "[ ! -e /etc/hostname ]";
        }
        { shutdown = true; }
        { start = true; }
        { waitForUnit = "k3s.service"; }
        {
          waitUntil = "${k} get nodes | grep -w Ready";
          timeout = 1800;
        }
        {
          desc = "every pod that was running at shutdown is Failed, not deleted -- its replacement is already on its way, on its own (every controller's normal job, not this chapter's); clear the old records (new ones can still be marked Failed a moment after boot, so keep clearing until none are) so the next check judges only the new ones, the same cleanup a real reboot leaves for kubectl to do";
          waitUntil = "${k} delete pods -A --field-selector=status.phase=Failed --ignore-not-found >/dev/null; [ -z \"$(${k} get pods -A --field-selector=status.phase=Failed -o name)\" ]";
          timeout = 120;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "nothing drifted: the machine and the cluster are both back as declared, data kept";
      steps = [
        {
          desc = "the machine rebuilt /etc from vars.nix at boot, not the hand edit (impermanence: nothing else survived either)";
          succeed = "[ \"$(hostname)\" = ${masterHostname} ]";
        }
        {
          desc = "Vaultwarden's data, on its volume, survived both the delete and the reboot";
          succeed = "${k} -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- cat /data/nixlab-try-marker | grep -qx nothing-drifts";
        }
      ];
    }
    {
      name = "something in it, so the switch has data to carry";
      steps = [
        {
          waitUntil = "${k} -n vaultwarden rollout status deploy/vaultwarden --timeout=10s";
          timeout = 300;
        }
        {
          succeed = "${k} -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- sh -c 'echo demo-data > /data/hello'";
        }
      ];
    }
    (allPodsReady { })
    {
      name = "the tour, chapter 3: the runtime switch carries it natively";
      steps = [
        {
          succeed = tourRun 3 {
            NIXLAB_TRY_CH3_DO = "${repo.serve}/bin/nixlab-test-serve ${labs.native.nixidyEnv.environmentPackage} && ${refreshArgocd}";
            # The real signal (modules/apps/handover): the retire Job, on
            # the Kubernetes side, has handed the data over -- waited for
            # before the switch, not just the push.
            NIXLAB_TRY_CH3_WAIT = "${k} -n vaultwarden get jobs -l nixlab.dev/handover=retire -o jsonpath='{.items[0].status.succeeded}' 2>/dev/null | grep -qx 1";
            NIXLAB_TRY_CH3_THEN = "/etc/nixlab-try-native/bin/switch-to-configuration test";
            NIXLAB_TRY_CH3_CHECK = ''[ "$(cat /var/lib/vaultwarden/hello)" = demo-data ]'';
          };
          # Covers tour.py's own WAIT_TRIES + CHECK_TRIES (default
          # 180 * 5s + 120 * 5s = 1500s) with margin for the switch itself.
          timeout = 2700;
        }
      ];
    }
    {
      name = "the tour, chapter 4: restore from a backup";
      steps = [
        {
          # Vaultwarden runs natively now (chapter 3): its per-app backup is
          # a systemd unit on the node (modules/nixos/native/apps/backups.nix),
          # the same one `nixlab backup`/`nixlab restore` trigger over SSH
          # from a workstation -- run directly here, already on the node.
          succeed = tourRun 4 {
            NIXLAB_TRY_CH4_DO = "echo nixlab-try-backup > /var/lib/vaultwarden/nixlab-try-marker && systemctl start nixlab-backup-vaultwarden.service";
            NIXLAB_TRY_CH4_THEN = "rm -f /var/lib/vaultwarden/nixlab-try-marker && nixlab-restore-app vaultwarden";
            NIXLAB_TRY_CH4_CHECK = "cat /var/lib/vaultwarden/nixlab-try-marker | grep -qx nixlab-try-backup";
          };
          # The backup and restore each copy one small file to/from the
          # local S3 (tests/vm/s3.nix); covers tour.py's own CHECK_TRIES
          # (default 120 * 5s = 600s) with margin.
          timeout = 900;
        }
      ];
    }
    {
      name = "the tour, chapter 5: typed config catches a typo";
      steps = [
        {
          # No VM state to change: the typo'd lab (labs.typo) is only
          # evaluated, outside the guest, for its real error (the same one
          # `nix flake check` throws); the guest just sees it named, and
          # that the lab it's actually running (labs.native) has none.
          succeed = tourRun 5 {
            NIXLAB_TRY_CH5_DO = "msg=${lib.escapeShellArg typoError}; echo \"$msg\"; echo \"$msg\" | grep -q 'did you mean apps.vaultwarden?'";
            NIXLAB_TRY_CH5_THEN = "true";
            NIXLAB_TRY_CH5_CHECK = "[ -z ${lib.escapeShellArg nativeErrors} ]";
          };
        }
      ];
    }
  ];

  onFailure = [
    "${repo.argoApps}"
    "${k} get pods -A | grep -vE 'Running|Completed'"
    "journalctl -u nixlab-handover-vaultwarden -u nixlab-handover-retire-vaultwarden -u vaultwarden --no-pager | tail -60"
    "${k} -n vaultwarden get all,pvc,jobs -o wide 2>&1"
    "cat /etc/hostname 2>&1"
    # Diagnostics for chapter 3 sometimes not seeing its retire Job after
    # chapter 2: the Application's own sync result and per-resource health
    # (did it even try to create the Job, and why not), events in both
    # namespaces, and the controller's own reconciliation log.
    "${k} -n argocd get application vaultwarden -o yaml 2>&1"
    "${k} -n vaultwarden get events --sort-by=.lastTimestamp 2>&1 | tail -n 40"
    "${k} -n argocd get events --sort-by=.lastTimestamp 2>&1 | tail -n 40"
    "${k} -n argocd logs statefulset/argocd-application-controller --tail=300 --all-containers 2>&1"
    "${k} get jobs -A -l nixlab.dev/handover -o wide 2>&1"
    # Chapter 4's native backup/restore.
    "systemctl status nixlab-backup-vaultwarden.service --no-pager 2>&1"
    "cat /var/lib/vaultwarden/nixlab-try-marker 2>&1"
  ];
}
