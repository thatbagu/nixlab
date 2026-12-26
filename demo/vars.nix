# ============================================================
# THE DEMO LAB — `sh nixlab.sh try` (docs: Try it)
# A throwaway lab: its age key and secrets are public fixtures (never use
# them for a real lab), its domain resolves nowhere real, and its GitOps
# repo and S3 target are served by your own machine to the demo VM's NAT
# network (no GitHub, no real S3). Edit this file as the tour asks, same as
# any vars.nix.
# ============================================================
{
  username = "demo";
  timezone = "UTC";

  # Not a real key (nothing logs in with it): well-formed so nixlab accepts it.
  # The email suffix is just this file's own domain (below), spelled out
  # here too (not `rec`): a real lab's vars.nix isn't self-referencing either.
  clusterSshKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl demo@nixlab.test";

  nodes = {
    master = {
      hostname = "nixlab-demo";
      master = true;
      disk = "/dev/vda";
      tags = [
        "demo"
        "master"
      ];
      address = "192.168.1.10";
    };
  };

  # "nixlab.test" (not "nixlab.try"): RFC 6761 reserves .test for exactly
  # this, so it can never resolve to anything real.
  domain = "nixlab.test";

  # No Cloudflare: the lab's own internal CA issues its HTTPS certificates
  # (docs/services.md explains trusting it; the tour's checks use curl -k).
  cloudflare.enable = false;

  # One machine: no Longhorn, MetalLB or Argo CD by default (profile docs).
  # gitops.enable below turns Argo CD back on, reading from the local
  # repository the try wrapper serves to the VM.
  profile = "single";

  ingress.enable = true;
  certManager.enable = true;
  dns.enable = false; # no DNS needed: the tour reaches apps by IP/curl --resolve

  # Argo CD deploys from a bare git repository your own machine serves to
  # the VM's NAT network (tools/install/try.nix), not GitHub.
  gitops.enable = true;
  gitRepository = "http://10.0.2.2:8000/rendered.git";
  renderedBranch = "k8s-rendered";

  # A couple of catalog apps (docs/catalog.md): Uptime Kuma is already
  # running when the tour starts; chapter 1 adds Vaultwarden by editing
  # this file, the same one line a real lab would.
  apps = {
    uptime-kuma.enable = true;
  };

  # Per-app backups to a local S3 target (tests/vm/s3.nix's own setup, run
  # as a plain process by the try wrapper instead of a NixOS service): the
  # runtime switch (chapter 3) hands an app's data over through it, same as
  # on a real lab.
  backups = {
    target = "s3://homelab-backup@us-east-1/apps";
    s3Endpoint = "http://10.0.2.2:9000";
    apps.enable = true;
  };

  sso = {
    enable = false;
    clients = [ ];
  };

  monitoring.enable = false;
  vpn.enable = false; # not needed for the tour; no port forwarded for it either
  tailscale.enable = false;
  nas.enable = false;
  ups.enable = false;

  # No nightly rebuild attempts: the demo VM has no internet to fetch one.
  autoUpgrade.enable = false;

  # Unused without MetalLB/Pi-hole/the VPN, kept so vars.nix stays the same
  # shape as a real lab's.
  metallbPool = "192.168.1.192/26";
  dns.address = "192.168.1.250";
  vpn.address = "192.168.1.194";
  gateway.address = "192.168.1.193";
  upstreamDns = "192.168.1.1";
  lan.subnet = "192.168.1.0/24";

  wireguardUsers = { };
}
