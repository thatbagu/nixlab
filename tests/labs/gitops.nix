# GitOps (Argo CD vs. Flux) and monitoring.
{
  allLayersOff,
  gatewayVmApp,
}:

let
  allChannels = {
    telegram = {
      enable = true;
      chatId = 123456;
    };
    discord.enable = true;
    email.enable = true;
    webhook.enable = true;
    ntfy.enable = true;
    deadMansSwitch.enable = true;
  };

  # The fresh-bootstrap VM test: Argo CD syncs every layer from a git
  # repository the machine serves itself (the rendered branch; the test
  # network numbers its one machine .1). No internet: the internal CA.
  # Not Pi-hole: on a fresh volume it builds its blocklist before it
  # answers, and without internet that waits out DNS for over ten minutes
  # (ExternalDNS crash-looping behind it), which held up every app after
  # them. vm-single deploys both; the VPN's Secrets are the ones for a
  # namespace another app creates.
  bootstrapVm = {
    overrides = allLayersOff // {
      gitops.enable = true;
      metallb.enable = true;
      ingress.enable = true;
      edge.enable = true;
      certManager.enable = true;
      storage.enable = true;
      vpn.enable = true;
      gitRepository = "http://192.168.1.1:8000/rendered.git";
    };
    extraAppModules = [ gatewayVmApp ];
  };

  variants = {
    # Argo CD's, with single sign-on and monitoring too: the platform's web
    # UIs behind nixlab's login (tests/vm/bootstrap.nix, a VPN client logs
    # in). Prometheus' volume small: three Longhorn replicas on one machine.
    bootstrap-vm = bootstrapVm // {
      overrides = bootstrapVm.overrides // {
        # This VM test is Dex's own (tests/vm/bootstrap.nix: alice signs in
        # with no password, over the VPN): sso.provider's default is
        # Authelia now (modules/core/sso/options.nix), so pin Dex
        # explicitly.
        sso = {
          enable = true;
          provider = "dex";
        };
        monitoring = {
          enable = true;
          storage = "1Gi";
        };
      };
    };
    flux-bootstrap-vm = bootstrapVm // {
      overrides = bootstrapVm.overrides // {
        gitops = {
          enable = true;
          engine = "flux";
        };
      };
    };
    # The same with Cilium as the pod network (the VM is the master, .1).
    # Only what Cilium changes (the pod network, LB addresses, the gateway
    # through it): Longhorn and the VPN are vm-bootstrap's, and their
    # images made this test the slowest, at its time limits.
    cilium-bootstrap-vm = bootstrapVm // {
      overrides = bootstrapVm.overrides // {
        network.stack = "cilium";
        metallb.enable = false;
        nodes.tmaster.address = "192.168.1.1";
        storage.enable = false;
        vpn.enable = false;
      };
    };
    # Just Argo CD on k3s, for your own apps.
    argocd-only.overrides = allLayersOff // {
      gitops.enable = true;
    };
    # Flux instead of Argo CD: the whole platform, and Flux by itself.
    flux.overrides.gitops.engine = "flux";
    flux-only.overrides = allLayersOff // {
      gitops = {
        enable = true;
        engine = "flux";
      };
    };
    # The whole platform without Argo CD (k3s applies the manifests).
    no-gitops.overrides.gitops.enable = false;
    monitoring.overrides.monitoring = {
      enable = true;
      alerts = allChannels;
    };
    monitoring-full.overrides.monitoring = {
      enable = true;
      flavor = "full";
      alerts = allChannels;
    };
    # Flux's metrics and alert, in both flavors.
    flux-monitoring.overrides = {
      gitops.engine = "flux";
      monitoring.enable = true;
    };
    flux-monitoring-full.overrides = {
      gitops.engine = "flux";
      monitoring = {
        enable = true;
        flavor = "full";
      };
    };
  };
in
{
  inherit
    allChannels
    bootstrapVm
    variants
    ;
}
