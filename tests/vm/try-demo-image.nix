# The downloadable demo image's own appliance (demo/appliance.nix), proven
# on the VM test network instead of built as a real image: chapter 1 of the
# tour, run non-interactively through the real wrapper script the image
# installs (nixlab-demo-tour, the same console entry point its getty
# autologin runs), not just tour.py's engine alone -- that's already proven,
# over ssh and scripted, by tests/vm/try-demo.nix. The disk image itself
# (tools/install/demo-image.nix: make-disk-image.nix, virtualbox-image.nix)
# is nixpkgs' own well-worn image tooling, not re-tested here.
{
  allPodsReady,
  pkgs,
  images,
  mkNixlab,
  testLib,
  vmNode,
}:

let
  inherit (pkgs) lib;
  demoLab = import ../../demo/lab.nix {
    inherit mkNixlab;
    inherit (pkgs) lib;
  };
  # The node's own test-network address (not vars.nix's real-lab default):
  # everything else (domain, gitRepository, s3Endpoint) stays exactly
  # demo/vars.nix's own, reached through the appliance's own loopback
  # alias (demo/appliance.nix) the same way a real image would.
  ip = "192.168.1.2";
  withAddress = overrides: demoLab (overrides // { nodes.master.address = ip; });
  demoInitial = withAddress { };
  demoKubernetes = withAddress {
    apps.vaultwarden = {
      enable = true;
      exposure = "lan";
    };
  };
  demoNative = withAddress {
    apps.vaultwarden = {
      enable = true;
      exposure = "lan";
      runtime = "native";
    };
  };
  demoTypo = withAddress {
    apps = {
      vaultwarden = {
        enable = true;
        exposure = "lan";
      };
      vualtwarden.enable = true;
    };
  };
  masterHostname = demoInitial.vars.nodes.master.hostname;
  appliance = import ../../demo/appliance.nix {
    inherit pkgs masterHostname;
    inherit (demoInitial) vars;
    initialEnv = demoInitial.nixidyEnv.environmentPackage;
    kubernetesEnv = demoKubernetes.nixidyEnv.environmentPackage;
    nativeEnv = demoNative.nixidyEnv.environmentPackage;
    nativeToplevel = demoNative.nixosConfigurations.master.config.system.build.toplevel;
    typoError = lib.concatStringsSep "\n" demoTypo.errors;
    nativeErrors = lib.concatStringsSep "\n" demoNative.errors;
  };
  # Every image the initial boot and chapter 1's push use (no internet in
  # the test network to pull them).
  preloaded =
    builtins.attrValues images.vm-bootstrap
    ++ builtins.attrValues images.vm-catalog-uptime-kuma
    ++ builtins.attrValues images.vm-catalog-vaultwarden;
  vwHost = "vaultwarden.${demoInitial.vars.domain}";
in
testLib.mkVmTest {
  name = "nixlab-try-demo-image";
  nodeName = "master";
  node = {
    imports = [
      (vmNode demoInitial masterHostname {
        # More than try-demo.nix's own tmaster (4096/4/8192/16384): this
        # node also carries what that test splits onto a separate machine
        # (s3.nix's own extraNodes.s3), git server included -- the same
        # appliance a real image ships, all on the one machine.
        memory = 6144;
        cores = 4;
        diskSize = 12288;
        persist = 16384;
        images = preloaded;
      })
      appliance
    ];
    config = {
      # Every module modulesFor brings in that asks for nodeVars/userVars/...
      # as a function argument (specialArgsFor): normally supplied through
      # nixosSystem's own specialArgs (mk-nixlab.nix), which the test
      # framework doesn't set from a lab by itself (tests/vm/try-demo.nix's
      # own tmaster does the same).
      _module.args = lib.mapAttrs (_: lib.mkDefault) (demoInitial.specialArgsFor masterHostname);
      system.switch.enable = true;
      environment.systemPackages = [ pkgs.curl ];
    };
  };

  subtests = [
    {
      name = "the appliance comes up: its own git server, its own S3, Argo CD bootstraps the initial render";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          waitUntil = "k3s kubectl get nodes | grep -w Ready";
          timeout = 1800;
        }
        { waitForUnit = "rendered-repo.service"; }
        { waitForUnit = "nixlab-demo-minio-setup.service"; }
        {
          waitForUnit = "argocd-bootstrap.service";
          timeout = 1800;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "the in-image tour, chapter 1: the real console wrapper (nixlab-demo-tour), scripted";
      steps = [
        {
          succeed = "NIXLAB_TRY_SCRIPTED=1 nixlab-demo-tour --chapters 1";
          timeout = 1200;
        }
        {
          desc = "reachable the same way the console banner says";
          succeed = "curl -fsk --resolve ${vwHost}:443:127.0.0.1 https://${vwHost}/alive";
        }
      ];
    }
  ];

  onFailure = [
    "k3s kubectl -n argocd get applications -o wide 2>&1"
    "k3s kubectl get pods -A | grep -vE 'Running|Completed'"
    "systemctl status rendered-repo.service nixlab-demo-minio-setup.service --no-pager 2>&1"
    "journalctl -u rendered-repo -u nixlab-demo-minio-setup --no-pager | tail -100"
  ];
}
