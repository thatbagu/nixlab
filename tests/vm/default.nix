# NixOS VM tests: each boots real machines and runs a test from this directory.
# CI runs each in its own job (.github/workflows/ci.yml lists them by name).
{
  allLayersOff,
  appBackupsVm,
  authVm,
  baseVars,
  bootstrapVm,
  gatewayVmApp,
  gatewayVmOverrides,
  haOverrides,
  inputs,
  installVmOverrides,
  lib,
  longhornVmOverrides,
  mkTestLab,
  mkTools,
  multinodeOverrides,
  nativeAppVm,
  pkgs,
  singleVm,
  ssoVmOverrides,
  statusPageVm,
  testLabArgs,
  testLib,
  variants,
}:

{
  # NixOS VM test: the real master boots, runs k3s, pushes secrets, installs
  # Argo CD and runs an app (tests/vm/cluster.nix).
  vm-cluster = import ./cluster.nix { inherit pkgs mkTestLab testLib; };
  # NixOS VM test: every layer off; k3s alone deploys an app (tests/vm/minimal.nix).
  vm-minimal = import ./minimal.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      allLayersOff
      ;
  };
  # NixOS VM test: single sign-on end to end, with a WireGuard client VM
  # (tests/vm/sso.nix).
  vm-sso = import ./sso.nix {
    inherit pkgs mkTestLab testLib;
    overrides = ssoVmOverrides;
  };
  # NixOS VM test: three masters, no mDNS, losing one (tests/vm/ha.nix).
  vm-ha = import ./ha.nix {
    inherit pkgs mkTestLab testLib;
    overrides = haOverrides;
  };
  # A master and a worker: cross-node pod traffic, Services, DNS, kubelet.
  vm-multinode = import ./multinode.nix {
    inherit
      pkgs
      lib
      mkTestLab
      testLib
      ;
    overrides = multinodeOverrides;
  };
  # NixOS VM test: a Longhorn backup to NFS, restored into a new volume
  # (tests/vm/longhorn.nix).
  vm-longhorn = import ./longhorn.nix {
    inherit pkgs mkTestLab testLib;
    overrides = longhornVmOverrides;
  };
  # NixOS VM test: `nix run .#install` installs a blank machine over SSH
  # (tests/vm/install.nix).
  vm-install = import ./install.nix {
    inherit pkgs mkTestLab testLib;
    overrides = installVmOverrides;
    inherit ((mkTools { vars = lib.recursiveUpdate baseVars installVmOverrides; })) install;
  };
  # The same, for an encrypted node on a machine with a TPM.
  vm-install-encrypted = import ./install.nix {
    inherit pkgs mkTestLab testLib;
    encrypted = true;
    overrides = lib.recursiveUpdate installVmOverrides { nodes.tworker.encrypt = true; };
    inherit
      (
        (mkTools {
          vars = lib.recursiveUpdate baseVars (
            lib.recursiveUpdate installVmOverrides { nodes.tworker.encrypt = true; }
          );
        })
      )
      install
      ;
  };
  # NixOS VM test: HTTPS through the gateway (Traefik, Gateway API), with a
  # cert-manager certificate, behind the edge proxy (tests/vm/gateway.nix).
  vm-gateway = import ./gateway.nix {
    inherit pkgs mkTestLab testLib;
    overrides = gatewayVmOverrides;
    extraAppModules = [ gatewayVmApp ];
  };
  # A fresh cluster bootstrapping every layer through Argo CD, from git.
  vm-bootstrap = import ./bootstrap.nix {
    inherit pkgs mkTestLab testLib;
    inherit (bootstrapVm) overrides extraAppModules;
  };
  vm-move-app = import ./move-app.nix {
    inherit
      pkgs
      mkTestLab
      mkTools
      testLib
      ;
    # The same lab with the app on Kubernetes or native (the master: the
    # test network's only machine, .1).
    labArgs = runtime: {
      secretsFile = ./secrets.yaml;
      overrides = allLayersOff // {
        nodes.tmaster.address = "192.168.1.1";
      };
      extraAppModules = [
        (
          { nixlab, ... }:
          nixlab.app (
            {
              name = "notes";
              port = 8080;
              image = "docker.io/library/alpine:3.22";
              # Listens on its port (webApp's readiness check), and stays up if nc exits.
              command = [
                "sh"
                "-c"
                "nc -lk -p 8080 -e true; sleep infinity"
              ];
              host = null;
              state."/data" = "1Gi";
              inherit runtime;
            }
            // (if runtime == "native" then { node = "tmaster"; } else { })
          )
        )
      ];
    };
  };
  vm-status-page = import ./status-page.nix {
    inherit pkgs mkTestLab testLib;
    inherit (statusPageVm) overrides extraAppModules;
  };
  vm-native-monitoring = import ./native-monitoring.nix {
    inherit pkgs mkTestLab testLib;
    overrides = {
      profile = "single";
      kubernetes.enable = false;
      cloudflare.enable = false;
      pihole.enable = false;
      monitoring = {
        enable = true;
        alerts.deadMansSwitch.enable = true;
      };
    };
    replace.nodes.tmaster = {
      hostname = "tmaster";
      master = true;
      disk = "/dev/vda";
      tags = [
        "homelab"
        "master"
      ];
      address = "192.168.1.1";
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.app {
          name = "whoami";
          port = 8080;
          image = "docker.io/traefik/whoami:v1.11.0";
          env.WHOAMI_PORT_NUMBER = 8080;
          runtime = "native";
          node = "tmaster";
        }
      )
    ];
  };
  vm-auth = import ./auth.nix {
    inherit pkgs mkTestLab testLib;
    inherit (authVm) overrides extraAppModules;
  };
  vm-tunnel = import ./tunnel.nix {
    inherit pkgs mkTestLab testLib;
    overrides = {
      profile = "single";
      kubernetes.enable = false;
      cloudflare.enable = false;
      pihole.enable = false;
      tunnel = {
        enable = true;
        server = "192.168.1.3:2333";
      };
    };
    replace.nodes.tmaster = {
      hostname = "tmaster";
      master = true;
      disk = "/dev/vda";
      tags = [
        "homelab"
        "master"
      ];
      address = "192.168.1.2";
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.app {
          name = "whoami";
          port = 8080;
          image = "docker.io/traefik/whoami:v1.11.0";
          env.WHOAMI_PORT_NUMBER = 8080;
          runtime = "native";
          node = "tmaster";
          # For the internet, through the tunnel (which can't tell it from
          # the LAN: lan apps are refused with it).
          exposure = "public";
        }
      )
    ];
  };
  vm-native-vpn = import ./native-vpn.nix {
    inherit pkgs mkTestLab testLib;
    overrides = {
      profile = "single";
      kubernetes.enable = false;
      cloudflare.enable = false;
      vpn.enable = true;
      pihole.enable = false;
    };
    replace.nodes.tmaster = {
      hostname = "tmaster";
      master = true;
      disk = "/dev/vda";
      tags = [
        "homelab"
        "master"
      ];
      address = "192.168.1.3";
    };
  };
  vm-no-kubernetes = import ./no-kubernetes.nix {
    inherit pkgs mkTestLab testLib;
    overrides = {
      profile = "single";
      kubernetes.enable = false;
      cloudflare.enable = false;
      pihole.enable = true;
      statusPage.enable = true;
      upstreamDns = "127.0.0.2#5399";
    };
    replace.nodes.tmaster = {
      hostname = "tmaster";
      master = true;
      disk = "/dev/vda";
      tags = [
        "homelab"
        "master"
      ];
      address = "192.168.1.1";
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.app {
          name = "whoami";
          port = 8080;
          image = "docker.io/traefik/whoami:v1.11.0";
          env.WHOAMI_PORT_NUMBER = 8080;
          runtime = "native";
          node = "tmaster";
        }
      )
    ];
  };
  vm-devices = import ./devices.nix {
    inherit pkgs mkTestLab testLib;
    overrides = allLayersOff // {
      nodes.tmaster.address = "192.168.1.1";
    };
  };
  vm-compose-native = import ./compose-native.nix {
    inherit pkgs mkTestLab testLib;
    overrides = {
      profile = "single";
      kubernetes.enable = false;
      cloudflare.enable = false;
      pihole.enable = false;
    };
    replace.nodes.tmaster = {
      hostname = "tmaster";
      master = true;
      disk = "/dev/vda";
      tags = [
        "homelab"
        "master"
      ];
      address = "192.168.1.1";
    };
  };
  # The app catalog, in groups (tests/vm/catalog.nix).
  vm-catalog-1 = import ./catalog.nix {
    inherit pkgs mkTestLab testLib;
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
  vm-catalog-2 = import ./catalog.nix {
    inherit pkgs mkTestLab testLib;
    name = "catalog-2";
    apps = [ "nextcloud" ];
    memory = 4096;
    units.nextcloud = "phpfpm-nextcloud.service";
    answersWith.nextcloud = ''"installed":true'';
  };
  vm-compose-app = import ./compose-app.nix {
    inherit pkgs mkTestLab testLib;
    overrides = allLayersOff;
  };
  vm-nas-app = import ./nas-app.nix { inherit pkgs mkTestLab testLib; };
  vm-no-kubernetes-multi = import ./no-kubernetes-multi.nix { inherit pkgs mkTestLab testLib; };
  vm-exposure = import ./exposure.nix { inherit pkgs mkTestLab testLib; };
  vm-native-app = import ./native-app.nix {
    inherit pkgs mkTestLab testLib;
    inherit (nativeAppVm) overrides extraAppModules;
  };
  # A catalog app as a NixOS image on k3s: real systemd in an unprivileged
  # pod (tests/vm/nixos-images.nix).
  vm-nixos-images = import ./nixos-images.nix {
    inherit pkgs mkTestLab testLib;
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      certManager.enable = true;
      # (The test network's only machine: .1.)
      nodes.tmaster.address = "192.168.1.1";
      apps.forgejo = {
        enable = true;
        nixosImage = true;
        # Its timer: checked 2 minutes after boot (no internet: it fails
        # to mirror, and says so).
        mirrors = [ "https://example.invalid/nixlab.git" ];
      };
    };
  };
  # Switching the gateway on a running cluster, both ways (tests/vm/gateway-switch.nix).
  vm-gateway-switch = import ./gateway-switch.nix {
    inherit pkgs mkTestLab testLib;
    labArgs = impl: {
      secretsFile = ./secrets.yaml;
      overrides = allLayersOff // {
        gitops.enable = true;
        ingress = {
          enable = true;
          implementation = impl;
        };
        certManager.enable = true;
        cloudflare.enable = false;
        network.stack = "cilium";
        nodes.tmaster.address = "192.168.1.1";
        gitRepository = "http://192.168.1.1:8000/rendered.git";
      };
      # Public: on the main Gateway (nginxIp) with either implementation
      # (with Cilium's, a lan app moves to the lan Gateway's address).
      extraAppModules = [
        (
          { nixlab, ... }:
          nixlab.webApp {
            name = "whoami";
            image = "docker.io/traefik/whoami:v1.11.0";
            port = 80;
            exposure = "public";
          }
        )
      ];
    };
  };
  # Switching GitOps engines on a running cluster, both ways (tests/vm/gitops-switch.nix).
  vm-gitops-switch = import ./gitops-switch.nix {
    inherit pkgs mkTestLab testLib;
    labArgs = engine: {
      secretsFile = ./secrets.yaml;
      overrides = allLayersOff // {
        gitops = {
          enable = true;
          inherit engine;
        };
        cloudflare.enable = false;
        gitRepository = "http://192.168.1.1:8000/rendered.git";
      };
      extraAppModules = [
        (
          { nixlab, ... }:
          nixlab.webApp {
            name = "notes";
            image = import ./image-ref.nix "vm-app-backups" "alpine";
            # Keeps a port open (webApp's readiness check connects to it).
            command = [
              "nc"
              "-lk"
              "-p"
              "80"
              "-e"
              "true"
            ];
            port = 80;
            host = null;
            storage."/data" = "1Gi";
          }
        )
      ];
    };
  };
  vm-flux-bootstrap = import ./bootstrap.nix {
    inherit pkgs mkTestLab testLib;
    inherit (variants.flux-bootstrap-vm) overrides extraAppModules;
    engine = "flux";
  };
  vm-cilium-bootstrap = import ./bootstrap.nix {
    inherit pkgs mkTestLab testLib;
    inherit (variants.cilium-bootstrap-vm) overrides extraAppModules;
    name = "vm-cilium-bootstrap";
  };
  # Upgrading from the previous release: its render, then the current one over it.
  vm-upgrade = import ./upgrade.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      inputs
      allLayersOff
      ;
    labArgs = testLabArgs { };
  };
  # NixOS VM test: the UPS shuts the cluster down in order (tests/vm/power.nix).
  vm-power = import ./power.nix { inherit pkgs mkTestLab testLib; };
  # NixOS VM test: remote access over Tailscale (against Headscale), the LAN
  # reached through the master (tests/vm/tailscale.nix).
  vm-tailscale = import ./tailscale.nix { inherit pkgs mkTestLab testLib; };
  # NixOS VM test: the NAS (ZFS mirror, SMB, NFS, snapshots) (tests/vm/nas.nix).
  vm-nas = import ./nas.nix { inherit pkgs mkTestLab testLib; };
  # NixOS VM test: a per-app backup to S3 (MinIO), append-only (a key that
  # can't delete; the master prunes), a restore, an etcd snapshot off-site
  # (tests/vm/app-backups.nix).
  vm-app-backups = import ./app-backups.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      appBackupsVm
      ;
  };
  # The ready-made installer's pairing (tools/installer-pairing.nix), what
  # `nixlab start` relies on: found by mDNS, the code on screen, keys only after.
  vm-pairing = import ./pairing.nix { inherit pkgs; };
  # The ready-made installer's USB image builds (its own CI job: it's big).
  installer-iso = import ../../tools/installer-iso.nix { inherit pkgs; };
  vm-netboot = import ./netboot.nix {
    inherit pkgs mkTools;
    vars = baseVars;
  };
  vm-cold-restore = import ./cold-restore.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      appBackupsVm
      ;
  };
  # NixOS VM test: the platform on one machine (profile = "single"), and
  # what it uses (tests/vm/single.nix).
  vm-single = import ./single.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      singleVm
      ;
  };
  # NixOS VM test: monitoring on the real master, alerts delivered to a
  # stand-in webhook (tests/vm/monitoring.nix).
  vm-monitoring = import ./monitoring.nix { inherit pkgs mkTestLab testLib; };
  vm-monitoring-full = import ./monitoring.nix {
    inherit pkgs mkTestLab testLib;
    flavor = "full";
  };

}
