# NixOS VM test of the demo lab (sh nixlab.sh try), run through the real
# tour engine (tools/try/tour.py), scripted, so neither can rot: chapter 1
# ("one line adds an app") pushes a render with Vaultwarden added into the
# machine's own served git repository (like gitops.nix's bootstrapVm;
# rendered-repo.nix), and Argo CD deploys it; chapter 3 ("runtime switch,
# with data") pushes a render with it taken off Kubernetes (runtime =
# "native") and switches the node to a pre-built system with its native
# module -- a real lab instead runs `nixlab upgrade` there to rebuild
# itself from the pushed main branch (what `sh nixlab.sh try` actually
# does; this VM has no internet to do that itself).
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
  };
  # The rendered branch, served by the node itself (gitRepository, above).
  repo = import ./rendered-repo.nix {
    inherit pkgs;
    env = labs.initial.nixidyEnv.environmentPackage;
    before = [ "argocd-bootstrap.service" ];
  };
  notDone = "${repo.argoApps} | grep -v 'Synced *Healthy'";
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
          persist = 12288;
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
  ];

  onFailure = [
    "${repo.argoApps}"
    "${k} get pods -A | grep -vE 'Running|Completed'"
    "journalctl -u nixlab-handover-vaultwarden -u nixlab-handover-retire-vaultwarden -u vaultwarden --no-pager | tail -60"
    "${k} -n vaultwarden get all,pvc,jobs -o wide 2>&1"
  ];
}
