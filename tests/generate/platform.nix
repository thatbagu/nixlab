# The platform's services' cheap checks, derived from their own files
# (modules/k8s/platform/<area>/<name>.nix, each docs.services.<name>:
# modules/k8s/interface.nix): for every one, that it renders with it on,
# and (where it has an off state of its own, not shared with another
# service) that nothing of it is left in the render with it off (no
# Application the GitOps controller would apply: config.applications,
# the same ownership nixidy.nix renders into objects).
#
# Checks an existing generic one already covers for every service that
# owns a pin (pins, pins-lock, vm-images-complete) are registered instead
# (tests/index.nix), not duplicated here.
#
# Every entry reuses an existing lab (tests/labs.nix variants): no new lab
# is made for this.
{
  lib,
  pkgs,
}:

{ lab }:

let
  # name -> its file (area/name.nix, or area/default.nix); the
  # Application(s) it owns (config.applications); a lab with it on, and
  # one with it off (null: no isolated off state, e.g. secrets and the
  # web UIs, which piggyback on other services' own).
  services = {
    app-backups = {
      file = "core/app-backups.nix";
      apps = [
        "snapshot-controller"
        "volsync"
      ];
      on = "app-backups";
      off = "default";
    };
    backups = {
      file = "core/backups.nix";
      apps = [ "backups" ];
      on = "backups-s3";
      off = "default";
    };
    edge = {
      file = "core/edge.nix";
      apps = [ "haproxy" ];
      on = "edge";
      off = "default";
    };
    gateway = {
      file = "core/gateway.nix";
      apps = [
        "traefik"
        "cilium-gateway"
      ];
      on = "default";
      off = "minimal";
    };
    longhorn = {
      file = "core/longhorn.nix";
      apps = [
        "longhorn"
        "longhorn-monitoring"
      ];
      on = "default";
      off = "minimal";
    };
    metallb = {
      file = "core/metallb.nix";
      apps = [
        "metallb"
        "metallb-config"
      ];
      on = "default";
      off = "minimal";
    };
    monitoring = {
      file = "core/monitoring.nix";
      apps = [ "monitoring" ];
      on = "monitoring";
      off = "default";
    };
    secrets = {
      file = "core/secrets.nix";
      apps = [
        "nixlab-secrets"
        "nixlab-secrets-apps"
      ];
      on = "default";
      off = null;
    };
    web-uis = {
      file = "core/web-uis.nix";
      apps = [ ];
      on = "default";
      off = null;
    };
    ca-page = {
      file = "dns/ca-page.nix";
      apps = [ "ca" ];
      on = "sso";
      off = "default";
    };
    cert-manager = {
      file = "dns/cert-manager.nix";
      apps = [
        "cert-manager"
        "cert-manager-issuers"
      ];
      on = "default";
      off = "minimal";
    };
    ddns = {
      file = "dns/ddns.nix";
      apps = [ "cloudflare-ddns" ];
      on = "default";
      off = "no-cloudflare";
    };
    externaldns = {
      file = "dns/externaldns.nix";
      apps = [
        "externaldns-pihole"
        "externaldns-cloudflare"
      ];
      on = "default";
      off = "minimal";
    };
    pihole = {
      file = "dns/pihole.nix";
      apps = [ "pihole" ];
      on = "default";
      off = "minimal";
    };
    vpn = {
      file = "vpn/default.nix";
      apps = [ "wireguard" ];
      on = "default";
      off = "minimal";
    };
  };

  applicationsOf = labName: (lab labName).nixidyEnv.config.applications;
in
lib.mapAttrs' (
  name: s:
  lib.nameValuePair "platform/${name}" {
    sources = [
      "modules/k8s/platform/${s.file}"
      "tests/generate/platform.nix"
    ];
    aspects = {
      render.check = pkgs.runCommand "platform-${name}-render" {
        r = (lab s.on).nixidyEnv.environmentPackage;
      } "touch $out";
    }
    // lib.optionalAttrs (s.off != null) {
      leftovers.check =
        let
          left = lib.filter (a: applicationsOf s.off ? ${a}) s.apps;
        in
        pkgs.runCommand "platform-${name}-leftovers" { } (
          if left == [ ] then
            "touch $out"
          else
            ''
              cat <<'EOF'
              platform/${name}: with it off (${s.off}), still rendered: ${toString left}
              EOF
              exit 1
            ''
        );
    };
  }
) services
