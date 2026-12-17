# Native apps (nixlab.app runtime = "native"): containers under Podman and
# NixOS-module apps, without Kubernetes.
{
  lib,
  testImages,
  nativeApp,
  whoamiNative,
  whoamiApp,
  soloMaster,
  s3AppBackups,
  mkTestLab,
  tools,
  allLayersOff,
}:

let
  # One machine without Kubernetes (with soloMaster): no Cloudflare (the
  # internal CA) and no Pi-hole.
  nativeSingle = {
    profile = "single";
    kubernetes.enable = false;
    cloudflare.enable = false;
    pihole.enable = false;
  };

  nativeAppVm = {
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      certManager.enable = true;
      nodes.tmaster.address = "192.168.1.2";
      backups = {
        target = "s3://homelab-backup@us-east-1/apps";
        s3Endpoint = "http://192.168.1.1:9000";
        apps.enable = true;
      };
    };
    extraAppModules = [
      (whoamiNative { })
      (
        { nixlab, ... }:
        nixlab.app {
          name = "kuma";
          port = 3001;
          volumes.var-lib-uptime-kuma = {
            size = "1Gi";
            native = "/var/lib/uptime-kuma";
          };
          nixos = {
            services.uptime-kuma = {
              enable = true;
              settings = {
                PORT = "3001";
                HOST = "0.0.0.0";
              };
            };
          };
          runtime = "native";
          node = "tmaster";
        }
      )
    ];
  };

  # Native apps (nixlab.app runtime = "native"): a container and a NixOS
  # module on the master, backed up, next to a Kubernetes one.
  nativeApps = {
    overrides = {
      nodes.tmaster.address = "192.168.1.10";
      backups = s3AppBackups;
    };
    extraAppModules = [
      (
        { lib, nixlab, ... }:
        lib.mkMerge [
          (nixlab.app {
            name = "whoami";
            namespace = "myapp";
            port = 8080;
            image = testImages.whoami;
            volumes.data = {
              size = "1Gi";
              native = "/data";
            };
            env.WHOAMI_PORT_NUMBER = 8080;
            command = [
              "/whoami"
              "--port"
              "8080"
            ];
            secretEnv.API_KEY = {
              secret = "myapp-credentials";
              key = "api-key";
            };
            runtime = "native";
            node = "tmaster";
          })
          (nixlab.app {
            name = "kuma";
            port = 3001;
            volumes.var-lib-uptime-kuma = {
              size = "1Gi";
              native = "/var/lib/uptime-kuma";
            };
            nixos = {
              services.uptime-kuma = {
                enable = true;
                settings.PORT = "3001";
              };
            };
            runtime = "native";
            node = "tmaster";
          })
          (nixlab.app {
            name = "k8sapp";
            port = 80;
            image = testImages.whoami;
          })
        ]
      )
    ];
  };
  nativeAppsMonitored = lib.recursiveUpdate nativeApps {
    overrides.monitoring.enable = true;
  };
  # The status page's VM-free setup: the native apps plus the status page,
  # and one more app it checks.
  statusPage =
    lib.recursiveUpdate nativeApps {
      overrides.statusPage.enable = true;
    }
    // {
      extraAppModules = nativeApps.extraAppModules ++ [
        ({ nixlab, ... }: whoamiApp nixlab "checked" { healthcheck = "/health"; })
      ];
    };

  # Labs several test files read, made once (a lab is a large evaluation):
  # Nextcloud natively next to k3s, with per-app backups.
  nativeNextcloudLab = mkTestLab (
    lib.recursiveUpdate nativeApps {
      overrides.apps.nextcloud = {
        enable = true;
        runtime = "native";
      };
    }
  );

  variants = {
    native-app-vm = nativeAppVm;
    # No Kubernetes, two machines: an app on each, behind the master's gateway,
    # with the VPN, monitoring and the status page.
    no-kubernetes-multi = {
      overrides = {
        kubernetes.enable = false;
        vpn.enable = true;
        monitoring.enable = true;
        statusPage.enable = true;
        nodes.tmaster.address = "192.168.1.10";
        nodes.tworker.address = "192.168.1.11";
      };
      extraAppModules = [
        (whoamiNative { })
        (
          { nixlab, ... }:
          nativeApp nixlab "echo" 8081 {
            node = "tworker";
            env.WHOAMI_PORT_NUMBER = 8081;
          }
        )
      ];
    };
    # No Kubernetes: one machine, every app native, behind the master's gateway.
    no-kubernetes = {
      overrides = {
        profile = "single";
        kubernetes.enable = false;
      };
      replace.nodes.tmaster = soloMaster "192.168.1.10";
      extraAppModules = [ ({ nixlab, ... }: nativeApp nixlab "whoami" 8080 { }) ];
    };
    status-page = statusPage;
    devices = {
      overrides.nodes.tmaster.address = "192.168.1.10";
      extraAppModules = [
        (
          { lib, nixlab, ... }:
          lib.mkMerge [
            (nixlab.webApp {
              name = "zigbee";
              image = "docker.io/koenkk/zigbee2mqtt:2.6.0";
              port = 8080;
              devices = [ "/dev/ttyUSB0" ];
              node = "tmaster";
            })
            (nixlab.app {
              name = "serial";
              port = 9000;
              image = testImages.alpine;
              devices = [ "/dev/ttyACM0" ];
              runtime = "native";
              node = "tmaster";
            })
          ]
        )
      ];
    };
    compose-app.extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.composeApp {
          name = "shop";
          file = ../compose/docker-compose.yml;
          volumeSizes.dbdata = "5Gi";
        }
      )
    ];
    # The same Compose file, natively under Podman on the master.
    compose-native = {
      overrides = {
        nodes.tmaster.address = "192.168.1.10";
        backups = s3AppBackups;
      };
      extraAppModules = [
        (
          { nixlab, ... }:
          nixlab.composeApp {
            name = "shop";
            file = ../compose/docker-compose.yml;
            runtime = "native";
            node = "tmaster";
          }
        )
      ];
    };
    # A native app on the worker, with its data on the master's NAS.
    native-nas = {
      overrides = {
        nodes = {
          tmaster.address = "192.168.1.10";
          tworker.address = "192.168.1.11";
        };
        nas = {
          enable = true;
          node = "tmaster";
          pool = {
            layout = "mirror";
            disks = [
              "/dev/sdb"
              "/dev/sdc"
            ];
          };
        };
      };
      extraAppModules = [
        (
          { nixlab, ... }:
          nixlab.app {
            name = "notes";
            port = 8080;
            image = testImages.alpine;
            volumes.data = {
              size = "1Gi";
              native = "/data";
            };
            runtime = "native";
            node = "tworker";
            stateOn = "nas";
          }
        )
        (
          { nixlab, ... }:
          nixlab.composeApp {
            name = "shop";
            file = ../compose/docker-compose.yml;
            runtime = "native";
            node = "tmaster";
            stateOn = "nas";
          }
        )
      ];
    };
    native-apps-monitored = nativeAppsMonitored;
    native-apps = nativeApps;
    example-app.extraAppModules = [ ../../template/apps/_example.nix ];
    # What `nix run .#new-app` writes must render.
    scaffolded-app.extraAppModules = [
      (builtins.toFile "scaffolded.nix" (
        builtins.replaceStrings [ "@NAME@" "@IMAGE@" "@PORT@" ] [ "scaffolded" testImages.whoami "80" ]
          tools.new-app.templateText
      ))
    ];
  };
in
{
  inherit
    nativeSingle
    nativeAppVm
    nativeNextcloudLab
    variants
    ;
}
