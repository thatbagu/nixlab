# The VM tests' groups of preloaded images (the VMs have no internet), one
# per test that preloads its render's images, named after it: what each
# group takes its images from. `nix run .#fix` writes each group's images
# into pins/lock.json (vmTests.<group>, by digest), tests/vm/images.nix
# pulls them, and vm-images-complete checks every group has all of them.
#
#   lab          the test lab whose render the test runs: its images are
#                every image the render makes the cluster pull
#                (lib/images.nix pulledImages)
#   apps         only these apps' (the test applies no others); left out:
#                every app in the render. An update that changes one of
#                them runs the test (one that changes its whole render,
#                with wholeRender = true: a test that checks all of it)
#   extraImages  the test's own images, outside the render: fixtures
#                (pins/default.nix images with from = "test") and anything
#                it runs itself
#   usedBy       the other VM tests that preload images from this group:
#                an update of one of its images runs them too
{
  labs,
  testImages,
  images,
}:

{
  # Argo CD alone (it has no git to sync the rest from), and the test's
  # own app; it validates the whole render against the API server.
  vm-cluster = {
    lab = labs.default;
    apps = [ "argocd" ];
    wholeRender = true;
    extraImages = [ testImages.whoami ];
  };
  # The stack alone, which the test applies, and its stand-in webhook.
  vm-monitoring = {
    lab = labs.monitoring;
    apps = [ "monitoring" ];
    extraImages = [ testImages.http-https-echo ];
  };
  vm-monitoring-full = {
    lab = labs.monitoring-full;
    apps = [ "monitoring" ];
    extraImages = [ testImages.http-https-echo ];
  };
  vm-minimal = {
    lab = labs.minimal;
    extraImages = [ testImages.whoami ];
  };
  vm-sso = {
    lab = labs.sso-vm;
    extraImages = [ ];
  };
  vm-sso-authelia = {
    lab = labs.sso-authelia-vm;
    extraImages = [ ];
  };
  vm-sso-kanidm = {
    lab = labs.sso-kanidm-vm;
    extraImages = [ ];
  };
  vm-ha = {
    lab = labs.ha;
    extraImages = [ testImages.whoami ];
  };
  vm-multinode = {
    lab = labs.multinode-vm;
    extraImages = [
      testImages.whoami
      testImages.alpine
    ];
    usedBy = [ "vm-node-lifecycle" ];
  };
  vm-longhorn = {
    lab = labs.longhorn-vm;
    extraImages = [ testImages.alpine ];
  };
  vm-app-backups = {
    lab = labs.app-backups-vm;
    extraImages = [ testImages.alpine ];
    usedBy = [
      "vm-cold-restore"
      "vm-compose-app"
      "vm-devices"
      "vm-gitops-switch"
      "vm-handover-chart"
      "vm-handover-resume"
      "vm-nas-app"
      "vm-nextcloud-nixos-image-roundtrip"
      "vm-runtime-switch"
    ];
  };
  vm-single = {
    lab = labs.single-vm;
    extraImages = [ ];
  };
  # The same with Blocky as the lab's DNS.
  vm-dns-blocky = {
    lab = labs.single-blocky-vm;
    extraImages = [ ];
  };
  # The same with AdGuard Home as the lab's DNS.
  vm-dns-adguard = {
    lab = labs.single-adguard-vm;
    extraImages = [ ];
  };
  # The same with Technitium DNS Server as the lab's DNS.
  vm-dns-technitium = {
    lab = labs.single-technitium-vm;
    extraImages = [ ];
  };
  vm-gateway = {
    lab = labs.gateway-vm;
    extraImages = [ ];
  };
  vm-bootstrap = {
    lab = labs.bootstrap-vm;
    extraImages = [ ];
    usedBy = [ "vm-gitops-switch" ];
  };
  vm-flux-bootstrap = {
    lab = labs.flux-bootstrap-vm;
    extraImages = [ ];
    usedBy = [ "vm-gitops-switch" ];
  };
  vm-cilium-bootstrap = {
    lab = labs.cilium-bootstrap-vm;
    extraImages = [ ];
  };
  vm-status-page = {
    lab = labs.status-page-vm;
    extraImages = [ testImages.whoami ];
  };
  vm-auth = {
    lab = labs.auth-vm;
    extraImages = [ testImages.whoami ];
  };
  vm-native-app = {
    lab = labs.native-app-vm;
    extraImages = [ testImages.whoami ];
    usedBy = [
      "vm-exposure"
      "vm-handover-chart"
      "vm-handover-resume"
      "vm-native-auth"
      "vm-native-monitoring"
      "vm-no-kubernetes-multi"
      "vm-nextcloud-nixos-image-roundtrip"
      "vm-runtime-switch"
      "vm-tunnel"
    ];
  };
  # Vaultwarden from its image, with the per-app backups' VolSync and
  # snapshot controller (the runtime switch's handover).
  vm-catalog-vaultwarden = {
    lab = labs.app-backups-vm;
    apps = [
      "snapshot-controller"
      "volsync"
    ];
    extraImages = [
      images.vaultwarden
      testImages.alpine
    ];
  };
  # Uptime Kuma from its image, the same way.
  vm-catalog-uptime-kuma = {
    lab = labs.app-backups-vm;
    apps = [
      "snapshot-controller"
      "volsync"
    ];
    extraImages = [
      images.uptime-kuma
      testImages.alpine
    ];
  };
  # Jellyfin from its image, the same way.
  vm-catalog-jellyfin = {
    lab = labs.app-backups-vm;
    apps = [
      "snapshot-controller"
      "volsync"
    ];
    extraImages = [
      images.jellyfin
      testImages.alpine
    ];
  };
  # Audiobookshelf from its image, the same way, plus its own admin
  # sidecar's image (catalog/audiobookshelf.nix): without this, the
  # generic catalog VM test's Kubernetes side can't pull either (its VMs
  # have no internet).
  vm-catalog-audiobookshelf = {
    lab = labs.app-backups-vm;
    apps = [
      "snapshot-controller"
      "volsync"
    ];
    extraImages = [
      images.audiobookshelf
      images.curl-jq
    ];
  };
  # Navidrome from its image, the same way: without this, the generic
  # catalog VM test's Kubernetes side can't pull it either (its VMs have
  # no internet).
  vm-catalog-navidrome = {
    lab = labs.app-backups-vm;
    apps = [
      "snapshot-controller"
      "volsync"
    ];
    extraImages = [
      images.navidrome
    ];
  };
  # Forgejo from its chart, the same way (its own image: the same one the
  # chart renders, pins/default.nix).
  vm-catalog-forgejo = {
    lab = labs.app-backups-vm;
    apps = [
      "snapshot-controller"
      "volsync"
    ];
    extraImages = [
      images.forgejo
    ];
  };
  # Home Assistant from its image, the same way: its own dedicated test
  # (tests/vm/catalog-home-assistant.nix) is native only and never pulls
  # it, but the generic VM test's Kubernetes side does (it has no NixOS
  # image fallback, catalog/home-assistant.nix: always its own image).
  vm-catalog-home-assistant = {
    lab = labs.app-backups-vm;
    apps = [
      "snapshot-controller"
      "volsync"
    ];
    extraImages = [
      images.home-assistant
      testImages.alpine
    ];
  };
  # Nextcloud from its chart, the same way (its own image: the same one
  # the chart renders, pins/default.nix; its database, nixlab.database's
  # own postgres, also its handover hooks' image).
  vm-catalog-nextcloud-chart = {
    lab = labs.app-backups-vm;
    apps = [
      "snapshot-controller"
      "volsync"
    ];
    extraImages = [
      images.nextcloud
      images.postgres
    ];
    usedBy = [
      "vm-nextcloud-chart-roundtrip"
      "vm-nextcloud-nixos-image-roundtrip"
    ];
  };
}
