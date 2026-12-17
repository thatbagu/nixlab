# The catalog's apps: on Kubernetes, as a NixOS image, or natively, and the
# catalog's own pilot setup (no Kubernetes at all).
{
  lib,
  kubeTwin,
  mkTestLab,
  soloMaster,
}:

let
  # catalogTwin: a lab's twin, its catalog apps as NixOS images there
  # (fresh: no native data to hand over); catalogKube: the catalog lab's.
  catalogTwin =
    variant:
    lib.recursiveUpdate (kubeTwin variant) {
      overrides.apps =
        lib.genAttrs
          [
            "jellyfin"
            "uptime-kuma"
            "vaultwarden"
          ]
          (_: {
            nixosImage = true;
            fresh = true;
          });
    };

  # The catalog's pilot apps, on one machine without Kubernetes (with the
  # VPN: Vaultwarden is VPN-only).
  catalog = {
    overrides = {
      profile = "single";
      kubernetes.enable = false;
      vpn.enable = true;
      cloudflare.enable = false;
      domain = "home.arpa";
      statusPage.enable = true;
      apps = {
        jellyfin.enable = true;
        vaultwarden.enable = true;
        uptime-kuma = {
          enable = true;
          host = "kuma.home.arpa";
        };
      };
    };
    replace.nodes.tmaster = soloMaster "192.168.1.10";
  };

  catalogKube = mkTestLab (catalogTwin catalog);

  variants = {
    # The catalog's apps in a lab with k3s: on Kubernetes from their own
    # official image or chart (Jellyfin, Forgejo, Vaultwarden with an
    # override of its own) or as a NixOS image (allowed: Nextcloud, no
    # Kubernetes side of its own), one native by choice.
    catalog-k8s.overrides = {
      nodes.tmaster.address = "192.168.1.10";
      apps = {
        jellyfin.enable = true;
        nextcloud = {
          enable = true;
          nixosImage = true;
          # Its own default is "vpn" (the VPN isn't on in this lab): lan,
          # as forgejo's nixosImage example had.
          exposure = "lan";
        };
        vaultwarden = {
          enable = true;
          kubernetes.env.SMTP_HOST = "smtp.example.com";
        };
        uptime-kuma = {
          enable = true;
          runtime = "native";
        };
      };
    };
    inherit catalog;
  };
in
{
  inherit
    catalogTwin
    catalogKube
    variants
    ;
}
