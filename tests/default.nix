# Everything `nix flake check` tests, in Nix. The template's vars.nix has only
# placeholders, so the tests build a small fake homelab (two nodes, two VPN
# users, example secrets) and variants of it, each made with the same
# mkNixlab your real config uses.
{
  inputs,
  pkgs,
  mkNixlab,
  mkFlake,
  mkTools,
}:

let
  inherit (pkgs) lib;
  testLib = import ./lib.nix { inherit pkgs; };

  templateVars = import ../template/vars.nix;
  # The helpers as a homelab repo made from template/ gets them.
  # The template's Kubernetes Secrets, as mkFlake builds them into the tools
  # (so `init` and `secrets` work offline, in the sandbox tests).
  templateSecretsData = {
    inherit
      ((mkNixlab {
        vars = templateVars;
        secretsFile = ../template/secrets.yaml.example;
        hardwareConfig = _: ../template/hosts/example/hardware-configuration.nix;
      }).nixidyEnv.config.nixlab.secrets
      )
      declared
      values
      ;
  };
  tools = mkTools {
    vars = templateVars;
    secretsData = templateSecretsData;
  };

  # The fake homelab every variant starts from: your vars.nix (placeholders in
  # the template) with test nodes and VPN users in place of yours.
  baseVars = templateVars // {
    username = "ci";
    # Well-formed, not the template's placeholder (install refuses that); no
    # test logs in with it.
    clusterSshKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl ci-test";
    nodes = {
      tmaster = {
        hostname = "tmaster";
        master = true;
        disk = "/dev/vda";
        tags = [
          "homelab"
          "master"
        ];
      };
      tworker = {
        hostname = "tworker";
        master = false;
        disk = "/dev/vda";
        tags = [
          "homelab"
          "worker"
        ];
      };
    };
    wireguardUsers = {
      alice = {
        ip = "10.0.100.2";
        group = "admin";
        publicKeySecret = "alice_wg_public_key";
        allowedIPs = "0.0.0.0/0";
        nextcloudUser = "alice";
        description = "test";
        enabled = true;
      };
      bob = {
        ip = "10.0.100.3";
        group = "family";
        publicKeySecret = "bob_wg_public_key";
        allowedIPs = "10.0.100.0/24";
        description = "test";
        enabled = true;
      };
    };
  };

  # The example secrets plus every optional key. sops-nix checks at build time
  # that declared secrets exist (it never decrypts them during the build). It
  # also needs the file in the store at evaluation time, hence toFile.
  testSecrets = builtins.toFile "secrets.yaml" (
    builtins.readFile ../template/secrets.yaml.example
    + ''
      alice_wg_public_key: "test"
      bob_wg_public_key: "test"
      backup_s3_access_key_id: "test"
      backup_s3_secret_access_key: "test"
      backup_restic_password: "test"
      grafana_admin_password: "test"
      monitoring_telegram_bot_token: "test"
      telegram_proxy_secret: "test"
      monitoring_discord_webhook_url: "test"
      monitoring_smtp_password: "test"
      monitoring_webhook_url: "test"
      monitoring_ntfy_url: "test"
      monitoring_deadmans_switch_url: "test"
      sso_nextcloud_client_secret: "test"
      nas_password_alice: "test"
      nas_password_bob: "test"
      disk_encryption_passphrase: "test"
      ups_password: "test"
      tailscale_auth_key: "test"
    ''
  );

  # overrides merge into baseVars; replace swaps whole top-level settings
  # (e.g. nodes, to drop one).
  # (testLabArgs: what it passes to mkNixlab, for another version's mkNixlab.)
  # The Kubernetes Secrets: plaintext fakes for the unit tests (every Secret
  # any test setup needs, secrets/k8s), and with the VM tests' encrypted
  # secrets.yaml, their encrypted ones (vm/secrets/k8s).
  testLabArgs =
    {
      overrides ? { },
      replace ? { },
      extraAppModules ? [ ],
      extraNixosModules ? [ ],
      secretsFile ? testSecrets,
      extraSecrets ? [ ],
    }:
    {
      vars = lib.recursiveUpdate baseVars overrides // replace;
      inherit secretsFile;
      secretsDir = if secretsFile == testSecrets then ./secrets/k8s else ./vm/secrets/k8s;
      # The unit tests' secrets are fake and plaintext; the VM tests' are encrypted.
      allowUnencryptedSecrets = secretsFile == testSecrets;
      hardwareConfig = _: ../template/hosts/example/hardware-configuration.nix;
      inherit extraAppModules extraNixosModules extraSecrets;
    };
  mkTestLab = args: mkNixlab (testLabArgs args);

  # A repo with baseVars in another format (convert: writes $out/vars.<format>
  # from baseVarsJson) against the same settings in vars.nix.
  baseVarsJson = builtins.toFile "vars.json" (builtins.toJSON baseVars);
  varsFormatTest =
    format: convert:
    let
      src =
        pkgs.runCommand "${format}-lab"
          {
            nativeBuildInputs = [
              pkgs.remarshal
              pkgs.yq-go
            ];
          }
          ''
            mkdir -p $out/hosts/example
            cp ${../template/hosts/example/hardware-configuration.nix} $out/hosts/example/hardware-configuration.nix
            ${convert}
          '';
      flakeArgs = {
        secretsFile = testSecrets;
        allowUnencryptedSecrets = true;
        hardwareConfig = _: ../template/hosts/example/hardware-configuration.nix;
      };
      lab = mkFlake (flakeArgs // { inherit src; });
      nixLab = mkFlake (
        flakeArgs
        // {
          src = ../template;
          vars = baseVars;
        }
      );
    in
    expect "vars-${format}" [
      (is (
        (import ../lib/build/vars-file.nix { inherit pkgs; }).read "${src}/vars.${format}" == baseVars
      ) "vars.${format} reads as the same settings")
      (is (
        lab.nixidyEnvs.x86_64-linux.homelab.environmentPackage.drvPath
        == nixLab.nixidyEnvs.x86_64-linux.homelab.environmentPackage.drvPath
      ) "a repo with vars.${format} renders exactly like the same settings in vars.nix")
      (is (
        lib.attrNames lab.nixosConfigurations == lib.attrNames nixLab.nixosConfigurations
      ) "and has the same nodes")
    ];

  # One machine with the whole platform (profile = "single").
  singleNode = {
    overrides.profile = "single";
    replace.nodes.tmaster = {
      hostname = "tmaster";
      master = true;
      disk = "/dev/vda";
      tags = [
        "homelab"
        "master"
      ];
      address = "192.168.1.50";
    };
  };

  # Node names differ from hostnames, as in the template's example
  # (nodes.master.hostname = "mymaster").
  renamedNodes = {
    replace.nodes = {
      master = {
        hostname = "mymaster";
        master = true;
        disk = "/dev/vda";
        tags = [
          "homelab"
          "master"
        ];
        address = "192.168.1.10";
        encrypt = true;
      };
      worker1 = {
        hostname = "worker1";
        master = false;
        disk = "/dev/vda";
        tags = [
          "homelab"
          "worker"
        ];
        address = "192.168.1.11";
      };
    };
  };

  allLayersOff = {
    gitops.enable = false;
    metallb.enable = false;
    ingress.enable = false;
    certManager.enable = false;
    longhorn.enable = false;
    pihole.enable = false;
    vpn.enable = false;
    cloudflare.enable = false;
    nextcloud.enable = false;
  };

  ssoVmOverrides = allLayersOff // {
    vpn.enable = true;
    certManager.enable = true;
    sso = {
      enable = true;
      clients = [
        {
          id = "vm-test";
          public = true;
          redirectURIs = [ "http://localhost/callback" ];
        }
      ];
    };
  };

  # The gateway VM test's setup: MetalLB, the gateway, cert-manager
  # (internal CA), the edge proxy and one web app. (The test network is
  # 192.168.1.0/24, so MetalLB's pool and nginxIp work as on a real LAN.)
  gatewayVmOverrides = allLayersOff // {
    metallb.enable = true;
    ingress.enable = true;
    certManager.enable = true;
    cloudflare.enable = false;
    edge.enable = true;
  };
  gatewayVmApp =
    { nixlab, ... }:
    nixlab.webApp {
      name = "whoami";
      image = "docker.io/traefik/whoami:v1.11.0";
      port = 80;
    };

  # Apps at each exposure level: lan (the default), public, none, one under
  # an edge.domains entry (public by default) and a native one (lan).
  exposureApps =
    { nixlab, ... }:
    let
      whoami =
        name: extra:
        nixlab.webApp (
          {
            inherit name;
            image = "docker.io/traefik/whoami:v1.11.0";
            port = 80;
          }
          // extra
        );
    in
    {
      imports = [
        (whoami "private" { })
        (whoami "open" { exposure = "public"; })
        (whoami "hidden" { exposure = "none"; })
        (whoami "site" { host = "blog.example.org"; })
        (nixlab.app {
          name = "nat";
          port = 8080;
          image = "docker.io/traefik/whoami:v1.11.0";
          runtime = "native";
          node = "tmaster";
        })
      ];
    };

  # The native apps' VM test: the gateway and the internal CA on the master
  # (machines are numbered in name order: s3 .1, tmaster .2), a container app
  # under Podman and a NixOS-module app, backed up to S3 on the s3 machine.
  # The status page's VM test: the gateway (it needs one), the status page,
  # an app that works and one that never answers (wrong port).
  statusPageVm = {
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      statusPage.enable = true;
      nodes.tmaster.address = "192.168.1.1";
    };
    extraAppModules = [
      (
        { lib, nixlab, ... }:
        lib.mkMerge [
          (nixlab.webApp {
            name = "works";
            image = "docker.io/traefik/whoami:v1.11.0";
            port = 80;
            healthcheck = "/health";
          })
          (nixlab.webApp {
            name = "broken";
            image = "docker.io/traefik/whoami:v1.11.0";
            port = 81;
          })
        ]
      )
    ];
  };

  # The login's VM test: the gateway with the internal CA, an app behind the
  # login and one without.
  authVm = {
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      certManager.enable = true;
      cloudflare.enable = false;
      nodes.tmaster.address = "192.168.1.1";
      auth = {
        provider = "github";
        allowedEmails = [ "alice@example.com" ];
      };
    };
    extraAppModules = [
      (
        { lib, nixlab, ... }:
        lib.mkMerge [
          (nixlab.webApp {
            name = "private";
            image = "docker.io/traefik/whoami:v1.11.0";
            port = 80;
            auth = true;
          })
          (nixlab.webApp {
            name = "public";
            image = "docker.io/traefik/whoami:v1.11.0";
            port = 80;
          })
        ]
      )
    ];
  };

  nativeAppVm = {
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      certManager.enable = true;
      cloudflare.enable = false;
      nodes.tmaster.address = "192.168.1.2";
      backups = {
        target = "s3://homelab-backup@us-east-1/apps";
        s3Endpoint = "http://192.168.1.1:9000";
        apps.enable = true;
      };
    };
    extraAppModules = [
      (
        { lib, nixlab, ... }:
        lib.mkMerge [
          (nixlab.app {
            name = "whoami";
            port = 8080;
            image = "docker.io/traefik/whoami:v1.11.0";
            env.WHOAMI_PORT_NUMBER = 8080;
            runtime = "native";
            node = "tmaster";
          })
          (nixlab.app {
            name = "kuma";
            port = 3001;
            state."/var/lib/uptime-kuma" = "1Gi";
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
          })
        ]
      )
    ];
  };

  # The single-node VM test: the platform on one machine (its address: the
  # test network numbers machines in name order, client .1, tmaster .2), with
  # a web app; no internet, so the internal CA and no Nextcloud.
  singleVm = {
    overrides = {
      profile = "single";
      cloudflare.enable = false;
      nextcloud.enable = false;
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
    extraAppModules = [ gatewayVmApp ];
  };

  # Three masters with fixed addresses (the VM test network numbers machines
  # in name order: tmaster .1, tmaster2 .2, tmaster3 .3), and just k3s.
  haNode = name: n: {
    hostname = name;
    master = true;
    disk = "/dev/vda";
    tags = [
      "homelab"
      "master"
    ];
    address = "192.168.1.${toString n}";
  };
  haOverrides = allLayersOff // {
    nodes = {
      tmaster = haNode "tmaster" 1;
      tmaster2 = haNode "tmaster2" 2;
      tmaster3 = haNode "tmaster3" 3;
    };
  };

  # The master + worker VM test: real networking between two machines (the
  # test network numbers them in name order: tmaster .1, tworker .2), the
  # cluster's ports limited to the LAN.
  multinodeOverrides = allLayersOff // {
    nodes = {
      tmaster.address = "192.168.1.1";
      tworker.address = "192.168.1.2";
    };
    lan = {
      subnet = "192.168.1.0/24";
      restrictClusterPorts = true;
    };
  };

  # The Longhorn VM test's setup: just k3s and Longhorn, backing up to an NFS
  # share the test machine serves itself.
  longhornVmOverrides = allLayersOff // {
    longhorn.enable = true;
    backups = {
      enable = true;
      target = "nfs://192.168.1.1:/export/backups";
    };
  };

  # The fresh-bootstrap VM test: Argo CD syncs every layer from a git
  # repository the machine serves itself (the rendered branch; the test
  # network numbers its one machine .1). No internet: the internal CA, no
  # Nextcloud.
  bootstrapVm = {
    overrides = allLayersOff // {
      gitops.enable = true;
      metallb.enable = true;
      ingress.enable = true;
      edge.enable = true;
      certManager.enable = true;
      cloudflare.enable = false;
      longhorn.enable = true;
      pihole.enable = true;
      vpn.enable = true;
      gitRepository = "http://192.168.1.1:8000/rendered.git";
    };
    extraAppModules = [ gatewayVmApp ];
  };

  # The per-app backup VM test: k3s' local storage (VolSync reads the volume
  # itself), MinIO on another machine (the test network numbers machines in
  # name order: s3 .1, tmaster .2) as the S3 target, and an app with a volume.
  appBackupsVm = {
    overrides = allLayersOff // {
      backups = {
        target = "s3://homelab-backup@us-east-1/apps";
        s3Endpoint = "http://192.168.1.1:9000";
        apps.enable = true;
      };
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "notes";
          image = "docker.io/library/alpine:3.22";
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

  # The install VM test's setup: just k3s, and the worker installs onto the
  # target VM's empty second disk.
  installVmOverrides = allLayersOff // {
    nodes.tworker.disk = "/dev/vdb";
  };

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

  # Configuration variants: each must render and its master must evaluate.
  variants = {
    default = { };
    no-cloudflare.overrides = {
      cloudflare.enable = false;
      domain = "home.arpa";
    };
    # Nothing at the old hardcoded addresses: another VPN subnet and LAN, an
    # ARM worker, users in the new subnet.
    custom-network.overrides = {
      vpn.subnet = "10.8.0.0/24";
      lan.subnet = "192.168.50.0/24";
      nodes.tworker.system = "aarch64-linux";
      wireguardUsers = {
        alice = baseVars.wireguardUsers.alice // {
          ip = "10.8.0.2";
        };
        bob = baseVars.wireguardUsers.bob // {
          ip = "10.8.0.3";
          allowedIPs = "10.8.0.0/24";
        };
      };
    };
    # Single sign-on with Nextcloud, without Cloudflare (internal CA).
    sso.overrides = {
      sso = {
        enable = true;
        clients = [
          {
            id = "grafana";
            redirectURIs = [ "https://grafana.yourdomain.example.com/login/generic_oauth" ];
            secretEnv = "GRAFANA_OIDC_SECRET";
          }
        ];
      };
      cloudflare.enable = false;
    };
    # The single sign-on VM test's setup: just the VPN, cert-manager and Dex.
    sso-vm.overrides = ssoVmOverrides;
    # Three masters (high availability), fixed addresses.
    ha = {
      overrides = haOverrides;
    };
    # The Longhorn VM test's setup.
    longhorn-vm.overrides = longhornVmOverrides;
    # The gateway VM test's setup.
    gateway-vm = {
      overrides = gatewayVmOverrides;
      extraAppModules = [ gatewayVmApp ];
    };
    multinode-vm.overrides = multinodeOverrides;
    bootstrap-vm = bootstrapVm;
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
    # through it): Longhorn, Pi-hole and the VPN are vm-bootstrap's, and their
    # images made this test the slowest, at its time limits.
    cilium-bootstrap-vm = bootstrapVm // {
      overrides = bootstrapVm.overrides // {
        network.stack = "cilium";
        metallb.enable = false;
        nodes.tmaster.address = "192.168.1.1";
        longhorn.enable = false;
        pihole.enable = false;
        vpn.enable = false;
      };
    };
    # Every layer off: k3s on NixOS and nothing else.
    minimal.overrides = allLayersOff;
    # Everything on one machine (profile = "single").
    single = singleNode;
    single-vm = singleVm;
    # Just Argo CD on k3s, for your own apps.
    argocd-only.overrides = allLayersOff // {
      gitops.enable = true;
    };
    # Cilium as the pod network (and load balancer), with Traefik, and with
    # its own gateway. (Not on one machine: a validation error.)
    cilium.overrides = {
      network.stack = "cilium";
      nodes.tmaster.address = "192.168.1.10";
    };
    cilium-gateway = {
      overrides = {
        network.stack = "cilium";
        ingress.implementation = "cilium";
        nodes.tmaster.address = "192.168.1.10";
        # The lan apps' Gateway (exposure = "lan").
        lanGatewayIp = "192.168.1.195";
        edge.domains = [ "example.org" ];
      };
      extraAppModules = [ exposureApps ];
    };
    # Every exposure level, with Traefik (the default gateway).
    exposure = {
      overrides = {
        nodes.tmaster.address = "192.168.1.10";
        edge.domains = [ "example.org" ];
      };
      extraAppModules = [ exposureApps ];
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
    # k3s' local-path storage instead of Longhorn.
    local-storage.overrides.longhorn.enable = false;
    # Just the platform: no built-in apps.
    core-only.overrides = {
      nextcloud.enable = false;
      backups.enable = true;
    };
    backups-s3.overrides.backups = {
      enable = true;
      s3Endpoint = "https://s3.example.com";
    };
    # Per-app backups only (no Longhorn backups), with a webApp's volume and
    # one listed by hand; on Longhorn, and on local storage.
    app-backups = {
      overrides.backups = {
        target = "s3://homelab-backup@auto/longhorn";
        s3Endpoint = "https://r2.example.com";
        apps = {
          enable = true;
          volumes = [ "custom/my-data" ];
        };
      };
      extraAppModules = [ ../template/apps/_example.nix ];
    };
    app-backups-vm = appBackupsVm;
    native-app-vm = nativeAppVm;
    auth-vm = authVm;
    auth = {
      overrides.auth = {
        provider = "github";
        allowedEmails = [ "alice@example.com" ];
      };
      extraAppModules = [
        (
          { lib, nixlab, ... }:
          lib.mkMerge [
            (nixlab.webApp {
              name = "private";
              image = "docker.io/traefik/whoami:v1.11.0";
              port = 80;
              auth = true;
            })
            (nixlab.webApp {
              name = "public";
              image = "docker.io/traefik/whoami:v1.11.0";
              port = 80;
            })
          ]
        )
      ];
    };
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
        (
          { nixlab, ... }:
          {
            imports = [
              (nixlab.app {
                name = "whoami";
                port = 8080;
                image = "docker.io/traefik/whoami:v1.11.0";
                runtime = "native";
                node = "tmaster";
                env.WHOAMI_PORT_NUMBER = 8080;
              })
              (nixlab.app {
                name = "echo";
                port = 8081;
                image = "docker.io/traefik/whoami:v1.11.0";
                runtime = "native";
                node = "tworker";
                env.WHOAMI_PORT_NUMBER = 8081;
              })
            ];
          }
        )
      ];
    };
    # No Kubernetes: one machine, every app native, behind the master's gateway.
    no-kubernetes = {
      overrides = {
        profile = "single";
        kubernetes.enable = false;
        nodes.tmaster.address = "192.168.1.10";
      };
      replace.nodes.tmaster = {
        hostname = "tmaster";
        master = true;
        disk = "/dev/vda";
        tags = [
          "homelab"
          "master"
        ];
        address = "192.168.1.10";
      };
      extraAppModules = [
        (
          { nixlab, ... }:
          nixlab.app {
            name = "whoami";
            port = 8080;
            image = "docker.io/traefik/whoami:v1.11.0";
            runtime = "native";
            node = "tmaster";
          }
        )
      ];
    };
    continuous = {
      overrides = {
        autoUpgrade = {
          mode = "continuous";
          pollSeconds = 30;
        };
        monitoring.enable = true;
      };
    };
    vpn-egress.extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "dl";
          image = "docker.io/library/alpine:3.22";
          port = 8080;
          vpnEgress = {
            provider = "mullvad";
            env = {
              VPN_TYPE = "wireguard";
              SERVER_COUNTRIES = "Netherlands";
            };
            secretEnv.WIREGUARD_PRIVATE_KEY = {
              secret = "dl-vpn";
              key = "private-key";
            };
          };
        }
      )
    ];
    status-page-vm = statusPageVm;
    status-page =
      lib.recursiveUpdate variants.native-apps {
        overrides.statusPage.enable = true;
      }
      // {
        extraAppModules = variants.native-apps.extraAppModules ++ [
          (
            { nixlab, ... }:
            nixlab.webApp {
              name = "checked";
              image = "docker.io/traefik/whoami:v1.11.0";
              port = 80;
              healthcheck = "/health";
            }
          )
        ];
      };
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
              image = "docker.io/library/alpine:3.22";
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
          file = ./compose/docker-compose.yml;
          volumeSizes.dbdata = "5Gi";
        }
      )
    ];
    # The same Compose file, natively under Podman on the master.
    compose-native = {
      overrides = {
        nodes.tmaster.address = "192.168.1.10";
        backups = {
          target = "s3://homelab-backup@auto/longhorn";
          s3Endpoint = "https://r2.example.com";
          apps.enable = true;
        };
      };
      extraAppModules = [
        (
          { nixlab, ... }:
          nixlab.composeApp {
            name = "shop";
            file = ./compose/docker-compose.yml;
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
            image = "docker.io/library/alpine:3.22";
            state."/data" = "1Gi";
            runtime = "native";
            node = "tworker";
            stateOn = "nas";
          }
        )
        (
          { nixlab, ... }:
          nixlab.composeApp {
            name = "shop";
            file = ./compose/docker-compose.yml;
            runtime = "native";
            node = "tmaster";
            stateOn = "nas";
          }
        )
      ];
    };
    native-apps-monitored = lib.recursiveUpdate variants.native-apps {
      overrides.monitoring.enable = true;
    };
    # The catalog's apps in a lab with k3s: on Kubernetes by default, one
    # native by choice.
    catalog-k8s.overrides = {
      nodes.tmaster.address = "192.168.1.10";
      apps = {
        jellyfin.enable = true;
        vaultwarden = {
          enable = true;
          signups = false;
          nixos.services.vaultwarden.config.SMTP_HOST = "smtp.example.com";
        };
        uptime-kuma = {
          enable = true;
          runtime = "native";
        };
      };
    };
    # The catalog's pilot apps, on one machine without Kubernetes.
    catalog = {
      overrides = {
        profile = "single";
        kubernetes.enable = false;
        cloudflare.enable = false;
        domain = "home.arpa";
        statusPage.enable = true;
        apps = {
          jellyfin.enable = true;
          vaultwarden = {
            enable = true;
            signups = false;
          };
          uptime-kuma = {
            enable = true;
            host = "kuma.home.arpa";
          };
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
        address = "192.168.1.10";
      };
    };
    # Native apps (nixlab.app runtime = "native"): a container and a NixOS
    # module on the master, backed up, next to a Kubernetes one.
    native-apps = {
      overrides = {
        nodes.tmaster.address = "192.168.1.10";
        backups = {
          target = "s3://homelab-backup@auto/longhorn";
          s3Endpoint = "https://r2.example.com";
          apps.enable = true;
        };
      };
      extraAppModules = [
        (
          { lib, nixlab, ... }:
          lib.mkMerge [
            (nixlab.app {
              name = "whoami";
              namespace = "myapp";
              port = 8080;
              image = "docker.io/traefik/whoami:v1.11.0";
              state."/data" = "1Gi";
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
              state."/var/lib/uptime-kuma" = "1Gi";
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
              image = "docker.io/traefik/whoami:v1.11.0";
            })
          ]
        )
      ];
    };
    app-backups-local = {
      overrides = {
        longhorn.enable = false;
        backups = {
          target = "s3://homelab-backup@auto/longhorn";
          s3Endpoint = "https://r2.example.com";
          apps.enable = true;
        };
      };
    };
    backups-nfs-offsite.overrides.backups = {
      enable = true;
      target = "nfs://192.168.1.10:/volume1/backups";
      offsite.enable = true;
    };
    monitoring.overrides.monitoring = {
      enable = true;
      alerts = allChannels;
    };
    nas.overrides.nas = {
      enable = true;
      node = "tmaster";
      pool = {
        layout = "raidz1";
        disks = [
          "/dev/sdb"
          "/dev/sdc"
          "/dev/sdd"
        ];
      };
      users = [
        "alice"
        "bob"
      ];
      shares = {
        media = {
          users = [ "alice" ];
          readOnlyUsers = [ "bob" ];
          nfs = true;
        };
        private.users = [ "alice" ];
      };
    };
    encrypted.overrides.nodes.tmaster.encrypt = true;
    encrypted-no-tpm.overrides = {
      nodes.tmaster.encrypt = true;
      diskEncryption = {
        tpm = false;
        remoteUnlock = false;
      };
    };
    power.overrides = {
      ups = {
        enable = true;
        node = "tmaster";
      };
      nodes.tmaster.address = "192.168.1.10";
      nodes.tworker.wakeOnLan = {
        interface = "enp1s0";
        mac = "aa:bb:cc:dd:ee:ff";
      };
    };
    tailscale.overrides.tailscale = {
      enable = true;
      loginServer = "https://headscale.example.org";
    };
    # The template's layout: a node's key differs from its hostname. Settings
    # naming it (nas.node, ups.node, Tailscale's default routers) use the key.
    renamed-node = {
      overrides = {
        tailscale.enable = true;
        nas = {
          enable = true;
          node = "tmaster";
          pool = {
            layout = "single";
            disks = [ "/dev/sdb" ];
          };
        };
        ups = {
          enable = true;
          node = "tmaster";
        };
      };
      replace.nodes.tmaster = {
        hostname = "mybox";
        master = true;
        disk = "/dev/vda";
        tags = [
          "homelab"
          "master"
        ];
        address = "192.168.1.10";
      };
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
    # The edge proxy sharing :443 with the Telegram proxy, an extra domain
    # and TCP port, DDNS records in another zone, and the k3s tuning.
    edge.overrides = {
      apps.telegram-proxy.enable = true;
      apps.signal-proxy.enable = true;
      edge = {
        domains = [ "example.org" ];
        tcp."22" = "cv-tui.cv.svc.cluster.local:2222";
      };
      cloudflare.ddns.records = [
        {
          name = "example.org";
          proxied = true;
        }
        {
          name = "www.example.org";
          zone = "example.org";
        }
        { name = "extra.yourdomain.example.com"; }
      ];
      k3s = {
        stableNodePasswords = true;
        leaderElection = {
          leaseDuration = "60s";
          renewDeadline = "40s";
        };
      };
    };
    example-app.extraAppModules = [ ../template/apps/_example.nix ];
    # What `nix run .#new-app` writes must render.
    scaffolded-app.extraAppModules = [
      (builtins.toFile "scaffolded.nix" (
        builtins.replaceStrings
          [ "@NAME@" "@IMAGE@" "@PORT@" ]
          [ "scaffolded" "docker.io/traefik/whoami:v1.11.0" "80" ]
          tools.new-app.templateText
      ))
    ];
  };
  labs = builtins.mapAttrs (_: mkTestLab) variants;

  # The deployed apps (not nixidy's own app-of-apps entries).
  apps = env: lib.subtractLists [ "apps" "__bootstrap" ] (lib.attrNames env.config.applications);
  hasApp = env: name: lib.elem name (apps env);
  master = lab: lab.nixosConfigurations.tmaster.config;
  # docs/catalog.md, generated from catalog/ (catalog/page.nix).
  catalogPage = pkgs.writeText "catalog.md" (import ../catalog/page.nix { inherit lib; });
  cliReferencePage =
    let
      nodeLab = mkTestLab {
        overrides.backups = {
          enable = true;
          target = "s3://b@us-east-1/x";
          apps.enable = true;
        };
      };
      nodeCli = lib.findFirst (
        p: (p.name or "") == "nixlab"
      ) null nodeLab.nixosConfigurations.tmaster.config.environment.systemPackages;
    in
    pkgs.writeText "cli.md" (
      (import ../tools/cli.nix { inherit pkgs; }).referencePage {
        workstation = tools.nixlab.commands;
        node = nodeCli.commands;
      }
    );
  # A rendered object of an app, by kind and name (null if there's none).
  object =
    lab: app: kind: name:
    lib.findFirst (
      o: o.kind == kind && o.metadata.name == name
    ) null lab.nixidyEnv.config.applications.${app}.objects;

  # A check that passes when every assertion holds, and otherwise fails with
  # the messages of those that don't.
  expect =
    name: assertions:
    let
      failed = lib.filter (a: !a.ok) assertions;
    in
    if failed == [ ] then
      pkgs.runCommand "test-${name}" { } "touch $out"
    else
      throw "test ${name} failed:\n${lib.concatMapStringsSep "\n" (a: "  - ${a.msg}") failed}";
  is = ok: msg: { inherit ok msg; };

  # An app that declares its own namespace (e.g. for Pod Security labels), and
  # extraSecrets into it and into a namespace nobody declares.
  foreignLabArgs = {
    extraAppModules = [
      {
        applications.myapp = {
          namespace = "myapp";
          resources.namespaces.myapp.metadata.labels."pod-security.kubernetes.io/enforce" = "baseline";
        };
      }
    ];
    extraSecrets = [
      {
        namespace = "myapp";
        secretName = "myapp-credentials";
        secretKey = "api-key";
        sopsSecretName = "myapp_api_key";
      }
      {
        namespace = "other";
        secretName = "other-credentials";
        secretKey = "api-key";
        sopsSecretName = "myapp_api_key";
      }
    ];
  };
  foreignLab = mkTestLab foreignLabArgs;

  # Every Kubernetes Secret delivered, as text: "<ns>/<name>" with its keys,
  # their values' names and its literal values ("KEY: \"value\""), for
  # checking what a setup delivers (platform/core/secrets.nix).
  secretsScriptOf =
    env:
    lib.concatMapStrings (
      s:
      "${s.namespace}/${s.secretName} (${s.file}): ${
        lib.concatStringsSep " " (s.keys ++ lib.attrValues s.legacy)
      }\n"
      + lib.concatStrings (lib.mapAttrsToList (k: v: "  ${k}: ${builtins.toJSON v}\n") s.literals)
    ) env.config.nixlab.secrets.declared;
  secretsScript = lab: secretsScriptOf lab.nixidyEnv;
  # vars.nix -> internal settings, the way the modules see them.
  k8sVars = overrides: import ../modules/vars/derive.nix (lib.recursiveUpdate baseVars overrides);
in

# Every variant renders.
lib.mapAttrs' (name: lab: lib.nameValuePair "render-${name}" lab.nixidyEnv.environmentPackage) labs

# Every variant's master evaluates (forcing the whole configuration without
# building it); the default master and worker build completely.
// lib.mapAttrs' (
  name: lab:
  lib.nameValuePair "eval-${name}"
    # Evaluation only: without its string context, the derivation path doesn't
    # make this check depend on (and so build) the whole system.
    (
      pkgs.writeText "eval-${name}" (
        builtins.unsafeDiscardStringContext (master lab).system.build.toplevel.drvPath
      )
    )
) labs
// {
  # No Kubernetes on two machines: the master's gateway reaches the worker's
  # app, which takes its port from the master only; the master runs the
  # platform (VPN, monitoring of both nodes, the status page), the worker none.
  no-kubernetes-multi =
    let
      lab = labs.no-kubernetes-multi;
      m = lab.nixosConfigurations.tmaster.config;
      w = lab.nixosConfigurations.tworker.config;
      caddy = builtins.toJSON m.services.caddy.virtualHosts;
      targets = lib.concatMap (
        s: lib.concatMap (c: c.targets) (s.static_configs or [ ])
      ) m.services.prometheus.scrapeConfigs;
    in
    expect "no-kubernetes-multi" [
      (is (!m.services.k3s.enable && !w.services.k3s.enable) "no k3s on either machine")
      (is (
        lib.hasInfix "192.168.1.11:8081" caddy && lib.hasInfix "127.0.0.1:8080" caddy
      ) "the gateway (master) routes to the worker's app at its address, to its own on localhost")
      (is (
        w.virtualisation.oci-containers.containers ? echo
        && !(m.virtualisation.oci-containers.containers ? echo)
      ) "each app runs on its node")
      (is (lib.hasInfix "-s 192.168.1.10 --dport 8081 -j nixos-fw-accept" w.networking.firewall.extraCommands) "the worker takes its app's port from the master only")
      (is (
        lib.hasInfix "-s 192.168.1.10 -m multiport --dports 9100,9633 -j nixos-fw-accept" w.networking.firewall.extraCommands
        && w.services.prometheus.exporters.node.enable
      ) "the worker's exporters (node, SMART), scraped by the master only")
      (is (
        lib.elem "192.168.1.11:9100" targets && lib.elem "127.0.0.1:9100" targets
      ) "the master monitors both machines")
      (is (
        m.services.prometheus.enable && !w.services.prometheus.enable && !(w.services.caddy.enable or false)
      ) "the platform runs on the master, not the worker")
      (is (
        !(lib.hasInfix "192.168.1.0/24 -m multiport --dports 9100,9633" w.networking.firewall.extraCommands)
      ) "the worker's exporters aren't open to the LAN (only the master scrapes them)")
      (is (lib.hasInfix "-s 192.168.1.0/24 -m multiport --dports 9100,9633"
        (mkTestLab {
          overrides = {
            kubernetes.enable = false;
            monitoring.enable = true;
          };
        }).nixosConfigurations.tworker.config.networking.firewall.extraCommands
      ) "without Kubernetes, a master without a fixed address still scrapes the others (from the LAN)")
      # With Kubernetes, Prometheus' scrapes arrive from any node's address:
      # those only, or the LAN when a node has none (mDNS).
      (is (
        let
          c =
            (mkTestLab {
              overrides = {
                monitoring.enable = true;
                nodes.tmaster.address = "192.168.1.10";
                nodes.tworker.address = "192.168.1.11";
              };
            }).nixosConfigurations.tworker.config.networking.firewall.extraCommands;
        in
        lib.hasInfix "-s 192.168.1.10 -m multiport --dports 9100,9633" c
        && lib.hasInfix "-s 192.168.1.11 -m multiport --dports 9100,9633" c
        && !(lib.hasInfix "192.168.1.0/24 -m multiport" c)
      ) "Kubernetes: the exporters take the nodes' addresses only")
      (is (lib.hasInfix "-s 192.168.1.0/24 -m multiport --dports 9100,9633"
        (mkTestLab { overrides.monitoring.enable = true; })
        .nixosConfigurations.tworker.config.networking.firewall.extraCommands
      ) "Kubernetes, nodes without fixed addresses: the LAN, as before")
    ];

  host-master = labs.default.nixosConfigurations.tmaster.config.system.build.toplevel;
  host-worker = labs.default.nixosConfigurations.tworker.config.system.build.toplevel;

  # Single sign-on.
  sso =
    let
      configMap = (object labs.sso "wireguard" "ConfigMap" "wireguard-config").data;
      containers =
        map (c: c.name)
          (object labs.sso "wireguard" "Deployment" "wireguard").spec.template.spec.containers;
      nc = builtins.toJSON (object labs.sso "nextcloud" "ConfigMap" "nextcloud-hooks").data;
      ncConfig = builtins.toJSON (object labs.default "nextcloud" "ConfigMap" "nextcloud-config").data;
      dex = builtins.fromJSON configMap."dex.yaml";
    in
    expect "sso" [
      (is (lib.elem "dex" containers && lib.elem "caddy" containers) "Dex and Caddy run in the VPN pod")
      (is (
        lib.hasInfix "PostUp = iptables -N WG-PEERS 2>/dev/null || iptables -F WG-PEERS"
          configMap."wg0.conf.template"
        && !lib.hasInfix "PostUp = iptables -A FORWARD" configMap."wg0.conf.template"
      ) "wg0's rules survive a container restart in the same pod (added only if missing)")
      (is (dex.web.http == "127.0.0.1:5556") "Dex only listens on localhost")
      (is (dex.issuer == "https://auth.yourdomain.example.com") "the issuer is auth.<domain>")
      (is
        (
          let
            hooks = builtins.toJSON (object labs.sso "nextcloud" "ConfigMap" "nextcloud-hooks").data;
          in
          lib.hasInfix "allow_local_remote_servers --value=true" hooks
          && lib.hasInfix "/.well-known/openid-configuration && break" hooks
        )
        "single sign-on: Nextcloud may reach Dex (a cluster address) and waits for it before setting the provider up"
      )
      (is
        (
          let
            caddy =
              lib.findFirst (c: c.name == "caddy") null
                (object labs.default "wireguard" "Deployment" "wireguard").spec.template.spec.containers;
          in
          lib.hasInfix "certificate renewed: restarting Caddy" (lib.concatStringsSep " " caddy.command)
        )
        "the VPN proxy picks up a renewed certificate (Caddy reads it only at start, and its admin API is off)"
      )
      (is
        (
          let
            hooks = builtins.toJSON (object labs.default "nextcloud" "ConfigMap" "nextcloud-hooks").data;
          in
          lib.hasInfix "occ app:disable user_oidc" hooks && lib.hasInfix "user_saml" hooks
        )
        "Nextcloud without single sign-on turns user_oidc off (after SSO was on, it would send everyone to Dex, which is gone)"
      )
      (is (lib.hasInfix "'overwrite.cli.url' => 'https://nextcloud.yourdomain.example.com'" ncConfig) "Nextcloud knows its own address outside requests (not the chart's localhost)")
      (is (
        map (c: c.id) dex.staticClients == [
          "nextcloud"
          "grafana"
        ]
      ) "Nextcloud and sso.clients are registered")
      (is (lib.all (h: lib.hasInfix "request_header -${h}\n" configMap.Caddyfile) [
        "X-Remote-User"
        "X-Remote-User-Id"
        "X-Remote-User-Name"
        "X-Remote-User-Email"
        "X-Remote-Group"
      ]) "Caddy strips every identity header Dex reads from a client (not only X-Remote-User)")
      (is (
        lib.hasInfix "remote_ip 10.0.100.2" configMap.Caddyfile
        && lib.hasInfix ''header_up X-Remote-User "alice"'' configMap.Caddyfile
      ) "Caddy vouches for VPN users by address")
      (is (!lib.hasInfix "X-Remote-Auth" configMap.Caddyfile) "no header-SSO secret with OIDC")
      (is (
        let
          block = lib.head (
            lib.splitString "}" (lib.elemAt (lib.splitString "@nextcloud {" configMap.Caddyfile) 1)
          );
        in
        lib.hasInfix "host nextcloud.yourdomain.example.com" block
        && lib.hasInfix "remote_ip 10.0.100.2" block
        && !lib.hasInfix "10.0.100.3" block
        && lib.hasInfix "No Nextcloud account for this VPN user\" 403" configMap.Caddyfile
      ) "Nextcloud only for VPN users with nextcloudUser (bob, without one, gets a 403 and no account)")
      (is
        (
          let
            renders =
              admin:
              (builtins.tryEval
                (mkTestLab (
                  lib.recursiveUpdate variants.sso {
                    overrides.wireguardUsers.admin = baseVars.wireguardUsers.bob // { ip = "10.0.100.4"; } // admin;
                  }
                )).nixidyEnv.environmentPackage.drvPath
              ).success;
          in
          !(renders { }) && renders { nextcloudUser = "admin"; }
        )
        "a VPN user named admin isn't Nextcloud's admin unless nextcloudUser says so (refused without it)"
      )
      (is (
        !(builtins.tryEval
          (mkTestLab (
            lib.recursiveUpdate variants.sso { overrides.wireguardUsers.alice.nextcloudUser = "bob"; }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "a VPN user named like another's nextcloudUser is refused")
      (is (
        lib.hasInfix "user_oidc:provider" nc
        && lib.hasInfix "security:certificates:import" nc
        && !lib.hasInfix "saml:config:set" nc
      ) "Nextcloud uses user_oidc (and trusts the internal CA), not user_saml")
      (is (lib.elem "auth.yourdomain.example.com"
        (object labs.sso "wireguard" "Certificate" "nextcloud-tls").spec.dnsNames
      ) "the proxy's certificate covers auth.<domain>")
      (is (
        object labs.sso "wireguard" "ConfigMap" "coredns-custom" != null
      ) "pods resolve auth.<domain> to the VPN pod")
      (is (
        lib.hasInfix "sso-nextcloud-client-secret" (secretsScript labs.sso)
        && !lib.hasInfix "nextcloud-sso-secret" (secretsScript labs.sso)
      ) "the OIDC client secret is pushed, the header-SSO secret isn't")
    ];

  # The generated Caddy configurations parse (Caddy's own adapter).
  caddyfiles = pkgs.runCommand "caddyfiles" { nativeBuildInputs = [ pkgs.caddy ]; } ''
    export HOME=$TMPDIR
    for f in ${
      lib.concatMapStringsSep " "
        (
          lab:
          builtins.toFile "Caddyfile" (object lab "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile
        )
        [
          labs.default
          labs.sso
        ]
    }; do
      caddy adapt --config "$f" --adapter caddyfile >/dev/null
    done
    touch $out
  '';

  # HAProxy accepts the edge proxy's configuration.
  haproxy-config = pkgs.runCommand "haproxy-config" { nativeBuildInputs = [ pkgs.haproxy ]; } ''
    for f in ${
      lib.concatMapStringsSep " " (
        lab:
        builtins.toFile "haproxy.cfg" (object lab "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg"
      ) [ labs.edge ]
    }; do
      # The build sandbox has no /etc/resolv.conf (pods always do).
      sed 's/parse-resolv-conf/nameserver dns 127.0.0.1:53/' "$f" > haproxy.cfg
      haproxy -c -f haproxy.cfg
    done
    touch $out
  '';

  # The edge proxy, the Telegram proxy, DDNS records and the k3s tuning.
  edge =
    let
      cfg = (object labs.edge "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg";
      gatewayService = lab: object lab "traefik" "Service" "traefik";
      gatewayArgs =
        lib.concatStringsSep " "
          (lib.head (object labs.edge "traefik" "Deployment" "traefik").spec.template.spec.containers).args;
      servicePorts = map (p: p.port) (object labs.edge "haproxy" "Service" "haproxy").spec.ports;
      ddns =
        lab:
        lib.head
          (object lab "cloudflare-ddns" "CronJob" "cloudflare-ddns")
          .spec.jobTemplate.spec.template.spec.containers;
      ddnsScript = lab: lib.concatStrings (ddns lab).args;
      flags = lab: node: lab.nixosConfigurations.${node}.config.services.k3s.extraFlags;
      example = (object labs.example-app "uptime-kuma" "Deployment" "uptime-kuma").spec.template.spec;
      proxyPod = app: (object labs.edge app "Deployment" app).spec.template.spec;
    in
    expect "edge" [
      # Public DNS: public apps by DDNS, at the public IP; lan ones nowhere.
      (is (
        let
          sc = ddnsScript labs.exposure;
        in
        lib.hasInfix ''update_record "$ZONE_ID_0" "open.yourdomain.example.com" false'' sc
        && lib.hasInfix ''ZONE_ID_1=$(get_zone_id "example.org")'' sc
        && lib.hasInfix ''update_record "$ZONE_ID_1" "blog.example.org" false'' sc
        && !(lib.hasInfix "private.yourdomain" sc)
        && !(lib.hasInfix "nat.yourdomain" sc)
        && !(lib.hasInfix "hidden.yourdomain" sc)
      ) "DNS: public apps get a DDNS record at the public IP (in their zone), lan and hidden ones none")
      (is (
        let
          sc = ddnsScript (
            mkTestLab (
              variants.edge
              // {
                extraAppModules = [
                  (
                    { nixlab, ... }:
                    nixlab.webApp {
                      name = "www";
                      image = "docker.io/traefik/whoami:v1.11.0";
                      port = 80;
                      host = "www.example.org";
                    }
                  )
                ];
              }
            )
          );
        in
        lib.length (lib.splitString ''"www.example.org"'' sc) == 2
      ) "DNS: an app's record you also list in cloudflare.ddns.records is written once (yours)")
      (is
        (
          let
            values = app: labs.exposure.nixidyEnv.config.applications.${app}.helm.releases.${app}.values;
          in
          lib.elem "--annotation-filter=nixlab/public in (true)" (values "externaldns-cloudflare").extraArgs
          && !(lib.any (lib.hasPrefix "--annotation-filter") (
            (values "externaldns-pihole").extraArgs ++ (values "externaldns-pihole").args
          ))
        )
        "DNS: Cloudflare's ExternalDNS publishes only what opts in (nixlab's routes don't: public apps go by DDNS); Pi-hole's publishes every route"
      )
      (is (lib.all
        (
          app:
          !(proxyPod app).automountServiceAccountToken
          && !(lib.head (proxyPod app).containers).securityContext.allowPrivilegeEscalation
        )
        [
          "signal-proxy"
          "telegram-proxy"
        ]
      ) "the proxies: no Kubernetes API token, no privilege escalation")
      (is (
        builtins.match "docker\\.io/library/nginx:[0-9.]+-alpine@sha256:[0-9a-f]{64}" (lib.head (proxyPod "signal-proxy")
        .containers).image != null
      ) "the Signal proxy's image is pinned by version and digest (Renovate updates it)")
      (is (
        !hasApp labs.default.nixidyEnv "haproxy" && !hasApp labs.default.nixidyEnv "telegram-proxy"
      ) "default: no edge or Telegram proxy")
      (is ((gatewayService labs.default).spec.type == "LoadBalancer") "default: the gateway owns nginxIp")
      (is (
        hasApp labs.edge.nixidyEnv "haproxy" && hasApp labs.edge.nixidyEnv "telegram-proxy"
      ) "the Telegram proxy brings the edge proxy")
      (is ((gatewayService labs.edge).spec.type == "ClusterIP") "edge: the gateway is cluster-internal")
      (is (lib.hasInfix "--entryPoints.websecure.proxyProtocol.trustedIPs=10.42.0.0/16" gatewayArgs) "edge: the gateway takes the PROXY protocol from the pod network")
      (is (lib.hasInfix "send-proxy-v2" cfg) "edge: HAProxy sends it")
      (is
        (
          let
            crds =
              lab: app:
              map (o: o.metadata.name) (
                lib.filter (
                  o: o.kind == "CustomResourceDefinition"
                ) lab.nixidyEnv.config.applications.${app}.objects
              );
            wanted = [
              "gatewayclasses.gateway.networking.k8s.io"
              "gateways.gateway.networking.k8s.io"
              "httproutes.gateway.networking.k8s.io"
              "tlsroutes.gateway.networking.k8s.io"
              "referencegrants.gateway.networking.k8s.io"
            ];
          in
          lib.all (
            c:
            lib.elem c (crds labs.default "traefik") && lib.elem c (crds labs.cilium-gateway "cilium-gateway")
          ) wanted
        )
        "the Gateway API CRDs come with the gateway, Traefik's or Cilium's (Traefik's chart no longer has them)"
      )
      (is
        (
          let
            policy = object labs.edge "traefik" "NetworkPolicy" "traefik-from-edge-only";
            pod = (object labs.edge "traefik" "Deployment" "traefik").spec.template;
            containerPorts = map (p: p.containerPort) (lib.head pod.spec.containers).ports;
            haproxyPod = (object labs.edge "haproxy" "Deployment" "haproxy").spec.template.metadata.labels;
            rule = lib.head policy.spec.ingress;
          in
          pod.metadata.labels."app.kubernetes.io/name" == "traefik"
          && (lib.head rule.from).podSelector.matchLabels == { app = "haproxy"; }
          && haproxyPod.app == "haproxy"
          &&
            map (p: p.port) rule.ports == [
              8000
              8443
            ]
          && lib.all (p: lib.elem p containerPorts) [
            8000
            8443
            8080
            9100
          ]
          && (gatewayService labs.default) != null
          && object labs.default "traefik" "NetworkPolicy" "traefik-from-edge-only" == null
        )
        "edge: only HAProxy reaches the gateway's PROXY-protocol listeners (a pod can't claim another address); without the edge, no policy"
      )
      (is (
        lib.hasInfix "req.ssl_sni -m end .yourdomain.example.com" cfg
        && lib.hasInfix "req.ssl_sni -m str example.org" cfg
      ) "edge: your domains go to the gateway")
      (is (lib.hasInfix "reject if { req.ssl_sni -i nextcloud.yourdomain.example.com }" cfg) "edge: Nextcloud (VPN-only) is refused")
      (is (
        let
          l = mkTestLab {
            overrides = {
              edge.enable = true;
              sso.enable = true;
            };
          };
        in
        lib.hasInfix "reject if { req.ssl_sni -i auth.yourdomain.example.com }"
          (object l "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg"
        && !lib.hasInfix "auth.yourdomain.example.com" cfg
      ) "edge: the single sign-on host (VPN-only) is refused too, when it's on")
      (is (lib.hasInfix "default_backend b_telegram" cfg) "edge: other TLS goes to the Telegram proxy")
      (is (lib.hasInfix "bind :22" cfg && lib.elem 22 servicePorts) "edge: TCP ports are forwarded")
      (is (
        lib.hasInfix "telegram_proxy_secret" (secretsScript labs.edge)
        && !lib.hasInfix "telegram_proxy_secret" (secretsScript labs.default)
      ) "the Telegram secret is pushed only with the proxy")
      (is (lib.hasInfix ''update_record "$ZONE_ID_0" "telegram.yourdomain.example.com" false'' (ddnsScript labs.edge)) "DDNS: telegram.<domain>")
      (is (lib.hasInfix ''ZONE_ID_1=$(get_zone_id "example.org")'' (ddnsScript labs.edge)) "DDNS: one lookup per zone")
      (is (
        lib.hasInfix ''update_record "$ZONE_ID_1" "example.org" true'' (ddnsScript labs.edge)
        && lib.hasInfix ''update_record "$ZONE_ID_1" "www.example.org" false'' (ddnsScript labs.edge)
      ) "DDNS: your records, in their zone")
      (is (lib.hasInfix ''update_record "$ZONE_ID_0" "extra.yourdomain.example.com" false'' (ddnsScript labs.edge)) "DDNS: a record under <domain> is in its zone")
      (is (lib.hasInfix "jq -e '.success'" (ddnsScript labs.default)) "DDNS: Cloudflare's replies are checked")
      (is (
        lib.hasInfix ''"vpn.yourdomain.example.com"'' (ddnsScript labs.default)
        && !lib.hasInfix "vpn.yourdomain.example.com" (
          ddnsScript (mkTestLab {
            overrides = {
              vpn.enable = false;
              nextcloud.enable = false;
            };
          })
        )
      ) "DDNS: vpn.<domain> only with the VPN on")
      (is (
        let
          l = mkTestLab { overrides.cloudflare.publicIp = "203.0.113.7"; };
          j = object l "cloudflare-ddns" "CronJob" "cloudflare-ddns";
        in
        j.spec.schedule == "0 * * * *"
        && lib.hasInfix "CURRENT_IP=203.0.113.7" (ddnsScript l)
        && !(lib.hasInfix "ipify" (ddnsScript l))
      ) "cloudflare.publicIp: the records at the static IP, no lookups, checked hourly")
      (is (
        (object labs.default "cloudflare-ddns" "CronJob" "cloudflare-ddns").spec.schedule == "*/5 * * * *"
      ) "DDNS follows a changing IP every 5 minutes")
      (is (
        !hasApp (mkTestLab { overrides.cloudflare.ddns.enable = false; }).nixidyEnv "cloudflare-ddns"
      ) "cloudflare.ddns.enable = false: no DDNS")
      (is (
        lib.hasInfix "--node-label=node-role=master" (flags labs.default "tmaster")
        && lib.hasInfix "--node-label=node-role=worker" (flags labs.default "tworker")
      ) "nodes are labelled by role")
      (is (
        !lib.hasInfix "leader-elect" (flags labs.default "tmaster")
      ) "default: k3s' own leader election")
      (is (
        lib.hasInfix "--kube-controller-manager-arg=leader-elect-lease-duration=60s" (
          flags labs.edge "tmaster"
        )
        && !lib.hasInfix "leader-elect" (flags labs.edge "tworker")
      ) "leaderElection: masters only")
      (is (
        labs.edge.nixosConfigurations.tworker.config.systemd.services ? k3s-node-password
        && !(labs.default.nixosConfigurations.tworker.config.systemd.services ? k3s-node-password)
        && !(labs.edge.nixosConfigurations.tmaster.config.systemd.services ? k3s-node-password)
      ) "stableNodePasswords: workers only, opt-in")
      (is
        (
          lib.hasInfix "--dports 9100,9633" labs.monitoring.nixosConfigurations.tworker.config.networking.firewall.extraCommands
          && !(lib.hasInfix "9100" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands)
        )
        "monitoring: every node's exporters are reachable from the other nodes (here the LAN: no fixed addresses), only with monitoring"
      )
      # Workers turned into masters next to an existing one ("zmaster", sorted
      # last): it must stay the one that founds the cluster.
      (is
        (
          let
            node = h: a: {
              hostname = h;
              master = true;
              disk = "/dev/vda";
              tags = [ "homelab" ];
              address = "192.168.1.${a}";
            };
            lab =
              clusterInit:
              mkTestLab {
                replace.nodes = {
                  amaster = node "amaster" "11";
                  bmaster = node "bmaster" "12";
                  zmaster = node "zmaster" "13" // {
                    inherit clusterInit;
                  };
                };
              };
            k3s = l: n: l.nixosConfigurations.${n}.config.services.k3s;
            init = l: n: lib.hasInfix "--cluster-init" (k3s l n).extraFlags;
            withFlag = lab true;
            without = lab false;
          in
          init withFlag "zmaster"
          && !(init withFlag "amaster")
          && !(init withFlag "bmaster")
          && (k3s withFlag "amaster").serverAddr == "https://192.168.1.13:6443"
          && (k3s withFlag "bmaster").serverAddr == "https://192.168.1.13:6443"
          && init without "amaster"
          && (k3s without "zmaster").serverAddr == "https://192.168.1.11:6443"
          && withFlag.nixosConfigurations.zmaster.config.systemd.services.k3s.serviceConfig ? ExecCondition
          && lib.hasInfix "founder-guard" (
            toString withFlag.nixosConfigurations.zmaster.config.systemd.services.k3s.serviceConfig.ExecCondition
          )
          && !(withFlag.nixosConfigurations.amaster.config.systemd.services.k3s.serviceConfig ? ExecCondition)
        )
        "masters: clusterInit picks the master that founds the cluster; it refuses to found a second one while another answers"
      )
      (is
        (
          let
            node = h: {
              hostname = h;
              master = true;
              disk = "/dev/vda";
              tags = [ ];
            };

            c =
              (mkTestLab {
                replace.nodes = {
                  a = node "a" // {
                    address = "192.168.1.11";
                  };
                  b = node "b";
                  c = node "c" // {
                    address = "192.168.1.13";
                  };
                };
              }).nixosConfigurations;
          in
          lib.any (lib.hasInfix "give each its fixed address") c.b.config.warnings
          && !(lib.any (lib.hasInfix "fixed address") c.a.config.warnings)
        )
        "masters: with several, one without an address is warned about (joining by name needs DNS that may live in the cluster)"
      )
      (is (
        lib.hasInfix "flannel-iface"
          (mkTestLab { overrides.nodes.tworker.address = "192.168.1.2"; })
          .nixosConfigurations.tworker.config.systemd.services.k3s.preStart
        && !(lib.hasInfix "flannel-iface" labs.default.nixosConfigurations.tworker.config.systemd.services.k3s.preStart)
      ) "a node with an address carries pod traffic on that address' interface (not the default route's)")
      (is
        (
          let
            rule =
              lab:
              lib.findFirst (r: (r.alert or "") == "KubeJobFailed") null (
                lib.concatMap (g: g.rules) (object lab "monitoring" "PrometheusRule" "nixlab").spec.groups
              );
            full =
              labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases.kube-prometheus-stack.values;
          in
          rule labs.monitoring-full != null
          && lib.hasInfix "kube_cronjob_status_last_successful_time" (rule labs.monitoring-full).expr
          && full.defaultRules.disabled.KubeJobFailed
        )
        "monitoring (full): nixlab's KubeJobFailed, which forgets a scheduled job's failure once a later run succeeded, replaces the chart's"
      )
      (is (
        builtins.attrNames (removeAttrs tools ([ "nixlab" ] ++ map (c: c.name) tools.nixlab.commands))
        == [ ]
      ) "every tool is a nixlab command (tools/default.nix cliCommands)")
      (is (
        let
          pkgsOf =
            lab: map (p: p.name or "") lab.nixosConfigurations.tmaster.config.environment.systemPackages;
        in
        lib.elem "nixlab-longhorn-prune-backups" (pkgsOf labs.backups-s3)
        && !(lib.elem "nixlab-longhorn-prune-backups" (pkgsOf labs.default))
      ) "masters with Longhorn backups get nixlab-longhorn-prune-backups")
      (is
        (lib.all
          (
            n:
            lib.hasInfix "rm -rf /run/flannel /var/lib/cni"
              labs.default.nixosConfigurations.${n}.config.systemd.services.k3s.preStart
          )
          [
            "tmaster"
            "tworker"
          ]
        )
        "k3s starting without its state clears an old cluster's pod network leftovers (else the first pods get unroutable addresses)"
      )
      (is (
        let
          flags = (master labs.default).services.k3s.extraFlags;
        in
        lib.hasInfix "--kube-apiserver-arg=default-not-ready-toleration-seconds=60" flags
        && lib.hasInfix "--kube-apiserver-arg=default-unreachable-toleration-seconds=60" flags
      ) "pods leave a dead node after a minute, not Kubernetes' five")
      (is (
        let
          node = h: {
            hostname = h;
            master = true;
            disk = "/dev/vda";
            tags = [ ];
            clusterInit = true;
          };
        in
        !(builtins.tryEval
          (mkTestLab {
            replace.nodes = {
              a = node "a";
              b = node "b";
              c = node "c";
            };
          }).nixosConfigurations.a.config.system.build.toplevel.drvPath
        ).success
      ) "masters: clusterInit on more than one is refused")
      (is (lib.hasInfix "sync -f /boot/" labs.default.nixosConfigurations.tworker.config.boot.loader.grub.extraInstallCommands) "the boot menu is flushed to disk right after an upgrade writes it (a power cut then boots the new system)")
      (is
        (
          let
            fw =
              (mkTestLab {
                overrides.lan = {
                  subnet = "192.168.50.0/24";
                  restrictClusterPorts = true;
                };
              }).nixosConfigurations.tworker.config.networking.firewall;
          in
          !(lib.elem 10250 fw.allowedTCPPorts)
          && !(lib.elem 8472 fw.allowedUDPPorts)
          && lib.elem 22 fw.allowedTCPPorts
          && lib.hasInfix "-s 192.168.50.0/24 -p udp -m multiport --dports 8472,7946,30000:32767" fw.extraCommands
          && lib.hasInfix "-s 192.168.50.0/24 -p tcp -m multiport --dports 6443,10250,7946,30000:32767" fw.extraCommands
        )
        "firewall: with lan.restrictClusterPorts, the cluster's ports (VXLAN, kubelet, API, NodePorts) answer only lan.subnet"
      )
      (is
        (
          let
            fw =
              (mkTestLab {
                overrides.lan = {
                  subnet = "192.168.50.0/24";
                  restrictClusterPorts = true;
                };
              }).nixosConfigurations.tworker.config.networking.firewall;
            jump =
              p:
              "iptables -t mangle -I FORWARD -p ${p} -m conntrack --ctstate DNAT --ctdir ORIGINAL --ctorigdstport 30000:32767 -j nixlab-nodeports";
          in
          lib.hasInfix (jump "tcp") fw.extraCommands
          && lib.hasInfix (jump "udp") fw.extraCommands
          && lib.hasInfix "iptables -t mangle -A nixlab-nodeports -s 192.168.50.0/24 -j RETURN\niptables -t mangle -A nixlab-nodeports -s 10.42.0.0/16 -j RETURN\niptables -t mangle -A nixlab-nodeports -j DROP" fw.extraCommands
          && !lib.hasInfix "-I FORWARD" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands
          && lib.hasInfix "-X nixlab-nodeports" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands
        )
        "firewall: NodePorts (DNATed: FORWARD, not input) too, from lan.subnet and the pod network only; without the setting, a left-over rule is removed"
      )
      (is
        (
          let
            lbServices =
              lab:
              lib.filter (o: o.kind == "Service" && (o.spec.type or "") == "LoadBalancer") (
                lib.concatLists (lib.attrValues lab.nixidyEnv.config.build._transformedObjects)
              );
            names = lab: map (o: o.metadata.name) (lbServices lab);
          in
          lib.all (n: lib.elem n (names labs.default)) [
            "traefik"
            "wireguard"
            "pihole-dns-tcp"
            "pihole-dns-udp"
          ]
          && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.default)
          && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.cilium)
          && lib.elem "haproxy" (names labs.edge)
          && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.edge)
          && lbServices labs.single != [ ]
          && lib.all (o: !(o.spec ? allocateLoadBalancerNodePorts)) (lbServices labs.single)
        )
        "nixlab's LoadBalancer Services have no NodePorts with MetalLB or Cilium (k3s' servicelb, on one machine, needs them)"
      )
      (is (
        let
          fw = labs.default.nixosConfigurations.tworker.config.networking.firewall;
        in
        lib.elem 8472 fw.allowedUDPPorts && lib.elem 10250 fw.allowedTCPPorts
      ) "firewall: by default they stay open (the template's lan.subnet is only an example)")
      (is
        (
          let
            c = (mkTestLab renamedNodes).nixosConfigurations;
          in
          c.master.config.networking.hostName == "mymaster"
          && c.master.config.boot.initrd.luks.devices ? crypted
          && c.master.config.system.build.toplevel.drvPath != ""
          && c.worker1.config.system.build.toplevel.drvPath != ""
        )
        "nodes whose names differ from their hostnames (the template's example) build, encryption included"
      )
      (is (
        labs.default.nixosConfigurations.tmaster.config.systemd.timers ? nixlab-gc-failed-pods
        && !(labs.default.nixosConfigurations.tworker.config.systemd.timers ? nixlab-gc-failed-pods)
      ) "masters clean up failed pods that were replaced, hourly")
      (is
        (
          let
            daemonSet =
              lab:
              lib.findFirst (
                o: o.kind == "DaemonSet" && lib.hasSuffix "node-exporter" o.metadata.name
              ) null lab.nixidyEnvs.homelab.config.applications.monitoring.objects;
            args = lab: lib.concatLists (map (c: c.args or [ ]) (daemonSet lab).spec.template.spec.containers);
            textfile =
              lab: lib.elem "--collector.textfile.directory=/host/root/var/lib/nixlab-metrics" (args lab);
            # The systemd collector, talking to the host's D-Bus.
            systemd =
              lab:
              lib.elem "--collector.systemd" (args lab)
              && lib.elem {
                name = "DBUS_SYSTEM_BUS_ADDRESS";
                value = "unix:path=/host/root/run/dbus/system_bus_socket";
              } (lib.concatMap (c: c.env or [ ]) (daemonSet lab).spec.template.spec.containers);
          in
          textfile labs.monitoring
          && textfile labs.monitoring-full
          && systemd labs.monitoring
          && systemd labs.monitoring-full
          && lib.any (lib.hasPrefix "--collector.filesystem.fs-types-exclude=") (args labs.monitoring-full)
          && labs.monitoring.nixosConfigurations.tworker.config.systemd.services.nixos-upgrade.serviceConfig
          ? ExecStopPost
          && !(
            labs.default.nixosConfigurations.tworker.config.systemd.services.nixos-upgrade.serviceConfig
            ? ExecStopPost
          )
        )
        "monitoring: each node's nightly-upgrade result and failed units reach node-exporter (both flavors, chart's excludes kept)"
      )
      (is (
        example.affinity.nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution != [ ]
      ) "webApp prefers workers")
    ];

  # The DDNS script run against a fake Cloudflare (a curl that answers from
  # the URL, and logs every change): a failed lookup creates nothing, a
  # changed proxied setting is updated, an unchanged record left alone, a
  # missing one created, and the run fails although the last record worked.
  ddns-script =
    let
      script = (import ../lib/ddns.nix { inherit lib; }).script {
        tokenFile = "$TMPDIR/token";
        publicIp = "203.0.113.7";
        records = map (r: r // { zone = "example.org"; }) [
          {
            name = "lookup-fails.example.org";
            proxied = false;
          }
          {
            name = "now-proxied.example.org";
            proxied = true;
          }
          {
            name = "unchanged.example.org";
            proxied = false;
          }
          {
            name = "missing.example.org";
            proxied = false;
          }
        ];
      };
      fakeCurl = pkgs.writeShellScriptBin "curl" ''
        method=GET url= data=
        while [ $# -gt 0 ]; do
          case "$1" in
            -X) method=$2; shift ;;
            -d) data=$2; shift ;;
            -H) shift ;;
            https://*) url=$1 ;;
          esac
          shift
        done
        [ "$method" = GET ] || echo "$method $url $data" >> "$TMPDIR/changes"
        case "$method $url" in
          "GET "*"zones?name=example.org") echo '{"success":true,"result":[{"id":"z"}]}' ;;
          *"name=lookup-fails."*) exit 22 ;;
          *"name=now-proxied."*) echo '{"success":true,"result":[{"id":"r1","content":"203.0.113.7","proxied":false}]}' ;;
          *"name=unchanged."*) echo '{"success":true,"result":[{"id":"r2","content":"203.0.113.7","proxied":false}]}' ;;
          *"name=missing."*) echo '{"success":true,"result":[]}' ;;
          "POST "* | "PATCH "*) echo '{"success":true}' ;;
          *) exit 22 ;;
        esac
      '';
    in
    pkgs.runCommand "ddns-script"
      {
        nativeBuildInputs = [
          fakeCurl
          pkgs.jq
          pkgs.dash
        ];
        inherit script;
        passAsFile = [ "script" ];
      }
      ''
        echo token > $TMPDIR/token; touch $TMPDIR/changes
        if dash "$scriptPath"; then echo "a failed record must fail the run"; exit 1; fi
        cat $TMPDIR/changes
        grep -q 'PATCH .*/dns_records/r1 .*"proxied":true' $TMPDIR/changes || { echo "the proxied change wasn't applied"; exit 1; }
        grep -q 'POST .*"name":"missing.example.org"' $TMPDIR/changes || { echo "the missing record wasn't created"; exit 1; }
        ! grep -q 'lookup-fails\|/r2' $TMPDIR/changes || { echo "a failed lookup or an unchanged record was written"; exit 1; }
        [ "$(wc -l < $TMPDIR/changes)" = 2 ] || { echo "expected exactly two changes"; exit 1; }
        touch $out
      '';

  # The gateway (Traefik, Gateway API): listeners, routes, certificates.
  gateway =
    let
      gw = lab: object lab "traefik" "Gateway" "nixlab";
      listeners = lab: map (l: l.name) (gw lab).spec.listeners;
      route =
        lab: app: kind: name:
        (object lab app kind name).spec;
      example = route labs.example-app "uptime-kuma" "HTTPRoute" "uptime-kuma";
      xroute = name: object labs.exposure name "HTTPRoute" name;
      croute = name: object labs.cilium-gateway name "HTTPRoute" name;
      allowList = name: {
        type = "ExtensionRef";
        extensionRef = {
          group = "traefik.io";
          kind = "Middleware";
          name = "nixlab-lan-${name}";
        };
      };
    in
    expect "gateway" [
      # Exposure, with Traefik: lan routes through an allow-list.
      (is (
        (xroute "private").metadata.annotations."nixlab.dev/exposure" == "lan"
        && lib.elem (allowList "private") (lib.head (xroute "private").spec.rules).filters
      ) "exposure: a webApp is lan by default: its route says so and goes through the allow-list")
      (is (
        (object labs.exposure "private" "Middleware" "nixlab-lan-private").spec.ipAllowList.sourceRange == [
          "192.168.1.0/24"
          "10.42.0.0/16"
          "10.0.100.0/24"
        ]
        &&
          (object labs.exposure "private" "Middleware" "nixlab-lan-private").metadata.namespace == "private"
      ) "exposure: the allow-list (in the app's namespace) lets in the LAN, the pod network and the VPN")
      (is (
        (xroute "open").metadata.annotations."nixlab.dev/exposure" == "public"
        && !(lib.any (f: f.type == "ExtensionRef") ((lib.head (xroute "open").spec.rules).filters or [ ]))
        && object labs.exposure "open" "Middleware" "nixlab-lan-open" == null
      ) "exposure: a public route has no allow-list")
      (is (
        xroute "hidden" == null
        && !(lib.elem "https-hidden-yourdomain-example-com" (listeners labs.exposure))
        && object labs.exposure "hidden" "Deployment" "hidden" != null
      ) "exposure = \"none\": the app runs, without a route or a listener")
      (is (
        (xroute "site").metadata.annotations."nixlab.dev/exposure" == "public"
      ) "exposure: a host under edge.domains is public by default")
      (is (
        let
          r = object labs.exposure "nat" "HTTPRoute" "nat";
        in
        r.metadata.annotations."nixlab.dev/exposure" == "lan"
        && lib.elem (allowList "nat") (lib.head r.spec.rules).filters
      ) "exposure: a native app's route (with k3s) too")
      (is (
        (object labs.default "pihole" "HTTPRoute" "pihole").metadata.annotations."nixlab.dev/exposure"
        == "lan"
        &&
          (object labs.monitoring-full "monitoring" "HTTPRoute" "grafana")
          .metadata.annotations."nixlab.dev/exposure" == "lan"
      ) "exposure: Pi-hole's and Grafana's pages are lan")
      (is labs.default.nixidyEnv.config.applications.traefik.helm.releases.traefik.values.providers.kubernetesCRD.enabled "exposure: Traefik reads the allow-lists (its CRD provider is on with a lan route)")
      # The client's own address reaches the gateway.
      (is
        (lib.all
          (
            lab:
            (object lab "traefik" "Service" "traefik").spec.externalTrafficPolicy == "Local"
            && (object lab "traefik" "Service" "traefik").spec.type == "LoadBalancer"
          )
          [
            labs.default
            labs.cilium
          ]
        )
        "flannel with MetalLB, and Cilium: the gateway's LoadBalancer keeps the client's address (externalTrafficPolicy Local)"
      )
      (is
        (
          let
            svc = object labs.single "traefik" "Service" "traefik";
            ports =
              map (p: p.hostPort or null)
                (lib.head (object labs.single "traefik" "Deployment" "traefik").spec.template.spec.containers)
                .ports;
          in
          svc.spec.type == "ClusterIP"
          && lib.elem 80 ports
          && lib.elem 443 ports
          && (object labs.single "traefik" "Deployment" "traefik").spec.strategy.rollingUpdate.maxSurge == 0
        )
        "one machine with k3s' servicelb (which masquerades): Traefik on the node's ports 80 and 443 instead"
      )
      (is (
        !(builtins.tryEval
          (mkTestLab (
            variants.exposure
            // {
              overrides = variants.exposure.overrides // {
                metallb.enable = false;
              };
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "exposure = \"lan\" is refused with servicelb on several nodes (it hides the clients' addresses)")
      (is (
        !(builtins.tryEval
          (mkTestLab (
            variants.exposure
            // {
              overrides = variants.exposure.overrides // {
                tunnel = {
                  enable = true;
                  server = "vps.example.com:2333";
                };
              };
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
        && (builtins.tryEval
          (mkTestLab {
            overrides.tunnel = {
              enable = true;
              server = "vps.example.com:2333";
            };
          }).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "the tunnel refuses lan apps (it hides the clients' addresses), not nixlab's own pages")
      # Cilium's gateway: lan routes on the lan Gateway, at its own address.
      (is
        (
          (lib.head (croute "private").spec.parentRefs).name == "nixlab-lan"
          && (lib.head (croute "open").spec.parentRefs).name == "nixlab"
          && !(lib.any (f: f.type == "ExtensionRef") (
            (lib.head (croute "private").spec.rules).filters or [ ]
          ))
          && object labs.cilium-gateway "private" "Middleware" "nixlab-lan-private" == null
        )
        "Cilium's gateway: a lan route attaches to the lan Gateway (no Traefik middleware), a public one to the main one"
      )
      (is
        (
          let
            lan = object labs.cilium-gateway "cilium-gateway" "Gateway" "nixlab-lan";
            main = object labs.cilium-gateway "cilium-gateway" "Gateway" "nixlab";
            names = g: map (l: l.name) g.spec.listeners;
          in
          lan.spec.gatewayClassName == "cilium-lan"
          &&
            lan.spec.addresses == [
              {
                type = "IPAddress";
                value = "192.168.1.195";
              }
            ]
          && lan.spec.infrastructure.annotations."lbipam.cilium.io/ips" == "192.168.1.195"
          && lib.elem "https-private-yourdomain-example-com" (names lan)
          && !(lib.elem "https-private-yourdomain-example-com" (names main))
          && lib.elem "https-open-yourdomain-example-com" (names main)
          && lib.elem "http" (names lan)
          && !(lib.hasInfix "Delete=false" (
            builtins.readFile "${labs.cilium-gateway.nixidyEnv.environmentPackage}/cilium-gateway/Gateway-nixlab-lan.yaml"
          ))
        )
        "Cilium's gateway: the lan Gateway has its own class, address (lanGatewayIp) and the lan hosts' listeners (and goes with its app, unlike the main one)"
      )
      (is (
        let
          cfg = object labs.cilium-gateway "cilium-gateway" "CiliumGatewayClassConfig" "nixlab-lan";
          cls = object labs.cilium-gateway "cilium-gateway" "GatewayClass" "cilium-lan";
        in
        cfg.spec.service.loadBalancerSourceRanges == [
          "192.168.1.0/24"
          "10.42.0.0/16"
          "10.0.100.0/24"
        ]
        && cfg.spec.service.loadBalancerSourceRangesPolicy == "Allow"
        && cls.spec.controllerName == "io.cilium/gateway-controller"
        && cls.spec.parametersRef.name == "nixlab-lan"
      ) "Cilium's gateway: the lan Gateway's Service takes only the LAN, the pod network and the VPN")
      (is (
        map (p: p.name)
          (object labs.cilium-gateway "cilium-gateway" "HTTPRoute" "https-redirect").spec.parentRefs == [
          "nixlab"
          "nixlab-lan"
        ]
      ) "Cilium's gateway: both Gateways redirect HTTP to HTTPS")
      (is (
        !(builtins.tryEval
          (mkTestLab (
            variants.cilium-gateway
            // {
              overrides = removeAttrs variants.cilium-gateway.overrides [ "lanGatewayIp" ];
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
        &&
          lib.elem "lanGatewayIp (192.168.1.193) is also nginxIp: give the lan gateway an address of its own"
            (k8sVars { lanGatewayIp = "192.168.1.193"; }).errors
      ) "Cilium's gateway with lan routes needs lanGatewayIp, an address of its own")
      (is (
        !hasApp labs.default.nixidyEnv "ingress-nginx" && hasApp labs.default.nixidyEnv "traefik"
      ) "Traefik replaces ingress-nginx")
      (is (
        (gw labs.default).metadata.annotations."cert-manager.io/cluster-issuer" == "letsencrypt-prod"
      ) "cert-manager issues the listeners' certificates")
      (is (lib.elem "http" (listeners labs.default)) "an HTTP listener (redirecting to HTTPS)")
      (is (object labs.default "traefik" "HTTPRoute" "https-redirect" != null) "HTTP redirects to HTTPS")
      (is (lib.elem "https-status-yourdomain-example-com" (listeners labs.example-app)) "webApp: its host gets an HTTPS listener")
      (is (
        (lib.head example.parentRefs).sectionName == "https-status-yourdomain-example-com"
        && example.hostnames == [ "status.yourdomain.example.com" ]
      ) "webApp: its route attaches to that listener")
      (is (
        (lib.head (lib.head example.rules).backendRefs).name == "uptime-kuma"
      ) "webApp: the route reaches its Service")
      (is (
        lib.elem "tls-signal-yourdomain-example-com" (listeners labs.edge)
        && !(lib.elem "tls-signal-yourdomain-example-com" (listeners labs.default))
      ) "the Signal proxy gets a passthrough listener (only when it's on)")
      (is (
        (route labs.edge "signal-proxy" "TLSRoute" "signal-proxy").hostnames
        == [ "signal.yourdomain.example.com" ]
      ) "the Signal proxy's TLSRoute")
      (is (
        (lib.head (route labs.default "pihole" "HTTPRoute" "pihole").parentRefs).sectionName == "http"
      ) "Pi-hole's LAN names stay on plain HTTP")
      (is (lib.elem "https-grafana-yourdomain-example-com" (listeners labs.monitoring-full)) "Grafana (full monitoring) gets an HTTPS listener")
      (is (
        (lib.findFirst (e: e.name == "PGHOST") null
          (lib.head
            (object labs.backups-s3 "nextcloud-db-dump" "CronJob" "nextcloud-db-dump")
            .spec.jobTemplate.spec.template.spec.containers
          ).env
        ).value == "nextcloud-db"
      ) "the nightly dump reads the new database")
      (is (
        !(builtins.tryEval
          (mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.webApp {
                  name = "x";
                  image = "x";
                  port = 80;
                  ingressAnnotations = { };
                }
              )
            ];
          }).nixidyEnv.config.applications.x.objects
        ).success
      ) "ingressAnnotations is refused with a pointer to its replacement")
    ];

  # No variant renders an Ingress (nginx is gone) or a Bitnami image (no
  # longer maintained).
  no-legacy = pkgs.runCommand "no-legacy" { } ''
    for r in ${
      lib.concatMapStringsSep " " (lab: "${lab.nixidyEnv.environmentPackage}") (lib.attrValues labs)
    }; do
      if grep -rlE '^kind: Ingress$' "$r" >/dev/null; then echo "Ingress in $r:"; grep -rlE '^kind: Ingress$' "$r"; exit 1; fi
      if grep -rl 'bitnami' "$r" >/dev/null; then echo "Bitnami in $r:"; grep -rl 'bitnami' "$r"; exit 1; fi
    done
    touch $out
  '';

  # Several masters, and nodes found by address rather than mDNS.
  ha =
    let
      cfg = lab: node: lab.nixosConfigurations.${node}.config;
      flags = lab: node: (cfg lab node).services.k3s.extraFlags;
      k3s = lab: node: (cfg lab node).services.k3s;
      tcp = lab: node: (cfg lab node).networking.firewall.allowedTCPPorts;
    in
    expect "ha" [
      (is (
        lib.hasInfix "--cluster-init" (flags labs.ha "tmaster") && (k3s labs.ha "tmaster").serverAddr == ""
      ) "the first master starts the cluster")
      (is (
        !lib.hasInfix "--cluster-init" (flags labs.ha "tmaster2")
        && (k3s labs.ha "tmaster2").role == "server"
      ) "the other masters run a server, without --cluster-init")
      (is (
        (k3s labs.ha "tmaster3").serverAddr == "https://192.168.1.1:6443"
      ) "they join the first master by its address")
      (is (lib.hasInfix "--node-ip=192.168.1.2" (flags labs.ha "tmaster2")) "k3s uses the node's address (not a guess from the default route)")
      (is (!lib.hasInfix "--node-ip" (flags labs.default "tmaster")) "without an address, no --node-ip")
      (is (
        (k3s labs.ha "tworker").serverAddr == "https://192.168.1.1:6443"
      ) "workers join by address too")
      (is (lib.all (p: lib.elem p (tcp labs.ha "tmaster2")) [
        2379
        2380
      ]) "etcd's ports open between masters")
      (is (!lib.elem 2379 (tcp labs.default "tmaster")) "a single master keeps etcd closed")
      (is (
        (cfg labs.ha "tworker").networking.hosts."192.168.1.2" == [ "tmaster2" ]
      ) "every node knows every node's address")
      (is (
        labs.ha.colmena.tmaster3.deployment.targetHost == "192.168.1.3"
      ) "Colmena deploys to the address")
      (is (
        labs.default.colmena.tmaster.deployment.targetHost == "tmaster.local"
      ) "without an address, to the mDNS name")
      (is (
        lib.hasInfix "--cluster-init" (flags labs.default "tmaster")
        && (k3s labs.default "tworker").serverAddr == "https://tmaster:6443"
      ) "a single master works as before")
    ];

  # Secrets through git, still encrypted, decrypted in the cluster
  # (platform/core/secrets.nix).
  gitops-secrets =
    let
      env = labs.default.nixidyEnv;
      files = env.config.nixidy.extraFiles;
      fluxFiles = labs.flux.nixidyEnv.config.nixidy.extraFiles;
      fluxApp = builtins.fromJSON fluxFiles."flux-apps/Kustomization-nixlab-secrets.yaml".text;
      ksops = builtins.fromJSON files."nixlab-secrets/ksops.yaml".text;
      withSecretsDir =
        dir:
        builtins.tryEval
          (mkNixlab {
            vars = baseVars;
            secretsFile = testSecrets;
            secretsDir = dir;
            hardwareConfig = _: ../template/hosts/example/hardware-configuration.nix;
          }).nixidyEnv.environmentPackage.drvPath;
      # A secrets dir with one change from the test one.
      changed =
        f:
        pkgs.runCommand "secrets-k8s" {
          nativeBuildInputs = [ pkgs.yq-go ];
        } "cp -r ${./secrets/k8s} $out; chmod -R u+w $out; cd $out; ${f}";
      # Workloads' pods roll when a Secret they use changes: its file's hash
      # on the pod template.
      secretsHash =
        lab: app: kind: name:
        let
          o = lib.findFirst (
            o: o.kind == kind && o.metadata.name == name
          ) null lab.nixidyEnv.config.build._transformedObjects.${app};
        in
        o.spec.template.metadata.annotations."nixlab.dev/secrets-hash" or null;
      # The cluster's own age key (secrets.yaml: cluster_age_key).
      withClusterKey =
        overrides:
        mkNixlab (
          testLabArgs { inherit overrides; }
          // {
            secretsFile = builtins.toFile "secrets.yaml" (
              builtins.readFile testSecrets + "cluster_age_key: test\n"
            );
          }
        );
      keyed = master (withClusterKey { });
      keyedFlux = master (withClusterKey {
        gitops.engine = "flux";
      });
      keyedNoGitops = master (withClusterKey {
        gitops.enable = false;
      });
      clusterKeyPath = keyed.sops.secrets.cluster_age_key.path;
      warnsOfNodesKey = m: lib.any (lib.hasInfix "split-key") m.warnings;
      rekeyedLab = mkNixlab (
        testLabArgs { }
        // {
          secretsDir = changed "yq -i '.stringData.server-private-key = \"other\"' wireguard-system/wireguard-secrets.yaml";
        }
      );
    in
    expect "gitops-secrets" [
      (is (
        secretsHash labs.default "wireguard" "Deployment" "wireguard" != null
        &&
          secretsHash labs.default "wireguard" "Deployment" "wireguard"
          != secretsHash rekeyedLab "wireguard" "Deployment" "wireguard"
      ) "a changed Secret changes the pod-template hash of the workloads using it (they roll)")
      (is (
        secretsHash labs.default "pihole" "Deployment" "pihole" != null
        &&
          secretsHash labs.default "pihole" "Deployment" "pihole"
          == secretsHash rekeyedLab "pihole" "Deployment" "pihole"
      ) "and not of the others")
      (is (
        secretsHash labs.default "traefik" "Deployment" "traefik" == null
      ) "a workload using none of nixlab's Secrets has no hash")
      (is (
        !(withSecretsDir ./secrets/k8s).success
      ) "plaintext Secrets are refused (the render is published)")
      (is (
        !(withSecretsDir (changed "rm pihole-system/pihole-admin.yaml")).success
      ) "a missing Secret file is refused")
      (is (
        !(withSecretsDir (changed "yq -i 'del(.stringData.password)' pihole-system/pihole-admin.yaml"))
        .success
      ) "a Secret missing a key is refused")
      (is (lib.all (f: files ? "nixlab-secrets/secrets/${f}") [
        "pihole-system/pihole-admin.yaml"
        "wireguard-system/wireguard-secrets.yaml"
      ]) "the encrypted files are copied into the render as they are")
      (is (
        lib.elem "./secrets/pihole-system/pihole-admin.yaml" ksops.files
        && files ? "nixlab-secrets/kustomization.yaml"
      ) "Argo CD: KSOPS decrypts them (a Kustomize generator)")
      (is (
        env.config.applications.apps.resources.applications.nixlab-secrets.spec.source.path
        == "./nixlab-secrets"
        &&
          env.config.applications.apps.resources.applications.nixlab-secrets.spec.source.plugin.name
          == "ksops"
      ) "Argo CD deploys the whole directory (objects and Secrets) through the KSOPS plugin")
      (is (
        let
          repo = env.config.applications.argocd.helm.releases.argocd.values.repoServer;
        in
        lib.any (
          c: c.name == "ksops" && c.command == [ "/var/run/argocd/argocd-cmp-server" ]
        ) repo.extraContainers
      ) "Argo CD runs KSOPS as its sidecar plugin")
      (is (
        fluxApp.spec.decryption == {
          provider = "sops";
          secretRef.name = "sops-age";
        }
        && fluxApp.spec.path == "./nixlab-secrets"
      ) "Flux: its Kustomization decrypts them itself")
      (is (!(fluxFiles ? "nixlab-secrets/kustomization.yaml")) "Flux: no Kustomize setup needed")
      (is (
        (master labs.default).systemd.services ? nixlab-age-key
        && lib.hasInfix "argocd" (master labs.default).systemd.services.nixlab-age-key.script
      ) "Argo CD: the master puts the age key in Argo CD's namespace")
      (is (
        lib.hasInfix "flux-system" (master labs.flux).systemd.services.nixlab-age-key.script
        && lib.hasInfix "age.agekey" (master labs.flux).systemd.services.nixlab-age-key.script
      ) "Flux: in flux-system, as a *.agekey entry")
      (is (
        (master labs.no-gitops).systemd.services ? nixlab-k8s-secrets
        && !((master labs.no-gitops).systemd.services ? nixlab-age-key)
      ) "without GitOps: the master decrypts and applies them itself")
      (is (
        lib.hasInfix "=${clusterKeyPath} " keyed.systemd.services.nixlab-age-key.script
        && !(lib.hasInfix keyed.sops.age.keyFile keyed.systemd.services.nixlab-age-key.script)
        && lib.hasInfix "=${keyedFlux.sops.secrets.cluster_age_key.path} " keyedFlux.systemd.services.nixlab-age-key.script
      ) "with cluster_age_key: the cluster gets its own key (Argo CD and Flux), never the nodes' one")
      (is (
        keyed.sops.secrets.cluster_age_key.sopsFile == keyed.sops.defaultSopsFile
        && !(warnsOfNodesKey keyed)
      ) "decrypted from secrets.yaml by sops-nix on the master; no warning")
      (is (
        lib.hasInfix "=${(master labs.default).sops.age.keyFile} " (master labs.default)
        .systemd.services.nixlab-age-key.script
        && !((master labs.default).sops.secrets ? cluster_age_key)
        && warnsOfNodesKey (master labs.default)
        && warnsOfNodesKey (master labs.flux)
      ) "without it (labs from before): the nodes' key as before, and a warning pointing at split-key")
      (is
        (
          keyedNoGitops.systemd.services.nixlab-k8s-secrets.environment.SOPS_AGE_KEY_FILE
          == keyedNoGitops.sops.secrets.cluster_age_key.path
          &&
            (master labs.no-gitops).systemd.services.nixlab-k8s-secrets.environment.SOPS_AGE_KEY_FILE
            == (master labs.no-gitops).sops.age.keyFile
          && !(warnsOfNodesKey (master labs.no-gitops))
        )
        "without GitOps: the master decrypts them with the cluster's key when there is one (no key leaves the node either way: no warning)"
      )
      (is (
        !((master labs.default).sops.secrets ? cloudflare_token)
      ) "nodes no longer decrypt the cluster's secrets")
      (is (
        env.config.nixlab.secrets.values.pihole_password.uses == [
          {
            file = "dns-system/externaldns-pihole";
            key = "password";
          }
          {
            file = "pihole-system/pihole-admin";
            key = "password";
          }
        ]
        || lib.length env.config.nixlab.secrets.values.pihole_password.uses == 2
      ) "a value shared by two Secrets is one value (nix run .#secrets -- set updates both)")
      (is (
        env.config.nixlab.secrets.values.pihole_password.source.generate == "hex"
        && env.config.nixlab.secrets.values ? cloudflare_token
        && env.config.nixlab.secrets.values.cloudflare_token.source ? external
      ) "generated values and values from elsewhere are told apart")
    ];

  # What each layer switch turns on and off.
  layers =
    let
      k3sFlags = lab: (master lab).services.k3s.extraFlags;
      manifests = lab: lib.attrNames (master lab).services.k3s.manifests;
    in
    expect "layers" [
      (is (apps labs.minimal.nixidyEnv == [ ]) "minimal: nothing is deployed on k3s")
      (is (!((master labs.minimal).systemd.services ? argocd-bootstrap)) "minimal: no Argo CD bootstrap")
      (is (manifests labs.minimal == [ ]) "minimal: nothing in k3s' auto-deploy directory")
      (is (
        secretsScript labs.minimal == "" && !hasApp labs.minimal.nixidyEnv "nixlab-secrets"
      ) "minimal: no secrets pushed")
      (is (
        !lib.hasInfix "--disable=servicelb" (k3sFlags labs.minimal)
        && !lib.hasInfix "--disable=local-storage" (k3sFlags labs.minimal)
      ) "minimal: k3s keeps its own load balancer and local storage")
      (is (apps labs.argocd-only.nixidyEnv == [ "argocd" ]) "argocd-only: just Argo CD")
      (is (
        (master labs.argocd-only).systemd.services ? argocd-bootstrap
      ) "argocd-only: Argo CD bootstraps")
      (is (!hasApp labs.no-gitops.nixidyEnv "argocd") "no-gitops: no Argo CD")
      (is (!((master labs.no-gitops).systemd.services ? argocd-bootstrap)) "no-gitops: no bootstrap")
      (is (
        lib.elem "nixlab-pihole" (manifests labs.no-gitops)
        && lib.elem "nixlab-nextcloud" (manifests labs.no-gitops)
      ) "no-gitops: k3s gets every app from its auto-deploy directory")
      (is (manifests labs.default == [ ]) "with Argo CD, k3s' auto-deploy directory stays empty")
      (is (apps labs.flux-only.nixidyEnv == [ "flux" ]) "flux-only: just Flux")
      (is (
        (master labs.flux-only).systemd.services ? flux-bootstrap
        && !((master labs.flux-only).systemd.services ? argocd-bootstrap)
      ) "flux-only: Flux bootstraps, Argo CD doesn't")
      (is (
        !hasApp labs.flux.nixidyEnv "argocd" && manifests labs.flux == [ ]
      ) "flux: no Argo CD, nothing in k3s' auto-deploy directory")
      (is (
        !((master labs.default).systemd.services ? flux-bootstrap)
      ) "Argo CD (the default): no Flux bootstrap")
      (is (!hasApp labs.local-storage.nixidyEnv "longhorn") "local-storage: no Longhorn")
      (is (lib.hasInfix "local-path" (builtins.toJSON labs.local-storage.nixidyEnv.config.applications.wireguard.resources)) "local-storage: volumes use local-path")
      (is (
        !lib.hasInfix "--disable=local-storage" (k3sFlags labs.local-storage)
      ) "local-storage: k3s' local-path provisioner runs")
      (is (
        lib.hasInfix "--disable=servicelb" (k3sFlags labs.default)
        && lib.hasInfix "--disable=local-storage" (k3sFlags labs.default)
      ) "default: MetalLB and Longhorn replace k3s' load balancer and storage")
    ];

  # What each switch turns on and off.
  features = expect "features" [
    (is (lib.hasInfix "10.8.0.1/24" (builtins.toJSON labs.custom-network.nixidyEnv.config.applications.wireguard.resources)) "the VPN server takes .1 of vpn.subnet")
    (is (
      labs.custom-network.nixosConfigurations.tworker.config.nixpkgs.hostPlatform.system
      == "aarch64-linux"
    ) "a node with system = aarch64-linux is built for ARM")
    (is (
      labs.default.nixosConfigurations.tmaster.config.time.timeZone == "UTC"
    ) "the default timezone is UTC")
    (is (hasApp labs.default.nixidyEnv "externaldns-cloudflare") "Cloudflare on: ExternalDNS for Cloudflare deployed")
    (is (
      !hasApp labs.no-cloudflare.nixidyEnv "externaldns-cloudflare"
    ) "Cloudflare off: no ExternalDNS for Cloudflare")
    (is (!hasApp labs.no-cloudflare.nixidyEnv "cloudflare-ddns") "Cloudflare off: no DDNS")
    (is (!hasApp labs.no-cloudflare.nixidyEnv "signal-proxy") "Cloudflare off: no Signal proxy")
    (is (
      !lib.hasInfix "cloudflare-api-token" (secretsScript labs.no-cloudflare)
    ) "Cloudflare off: the token isn't pushed")
    (is (!hasApp labs.default.nixidyEnv "backups") "backups are off by default")
    (is (hasApp labs.default.nixidyEnv "nextcloud") "Nextcloud is on by default")
    (is (!hasApp labs.core-only.nixidyEnv "nextcloud") "nextcloud.enable = false: no Nextcloud")
    (is (
      !hasApp labs.default.nixidyEnv "signal-proxy"
      && hasApp (mkTestLab { overrides.apps.signal-proxy.enable = true; }).nixidyEnv "signal-proxy"
    ) "the Signal proxy is a catalog app: off by default, on with apps.signal-proxy.enable")
    (is (
      !hasApp labs.core-only.nixidyEnv "nextcloud-db-dump"
    ) "no Nextcloud: backups without the DB dump")
    (is (hasApp labs.core-only.nixidyEnv "backups") "no Nextcloud: volume backups still work")
    (is (
      !lib.hasInfix "nextcloud" (secretsScript labs.core-only)
    ) "no Nextcloud: none of its secrets are pushed")
    (is (
      !lib.hasInfix "caddy" (
        builtins.toJSON labs.core-only.nixidyEnv.config.applications.wireguard.resources
      )
    ) "no Nextcloud: the VPN pod runs without the Caddy proxy")
    (is (
      !lib.hasInfix "nextcloud" (
        builtins.toJSON labs.core-only.nixidyEnv.config.applications.pihole.resources
      )
    ) "no Nextcloud: no Nextcloud DNS record in Pi-hole")
    (is (
      hasApp labs.backups-s3.nixidyEnv "backups" && hasApp labs.backups-s3.nixidyEnv "nextcloud-db-dump"
    ) "backups on: backups and DB dump apps")
    (is (lib.hasInfix "backup-s3" (secretsScript labs.backups-s3)) "S3 backups: the S3 keys are pushed")
    (is (
      lib.hasInfix "AWS_ENDPOINTS: \\\"https://s3.example.com\\\"" (secretsScript labs.backups-s3)
      || lib.hasInfix "AWS_ENDPOINTS: \"https://s3.example.com\"" (secretsScript labs.backups-s3)
    ) "S3 backups: the endpoint is pushed")
    (is (lib.hasInfix "allow-recurring-job-while-volume-detached: true"
      (object labs.backups-s3 "longhorn" "ConfigMap" "longhorn-default-setting")
      .data."default-setting.yaml"
    ) "backups: detached volumes (Nextcloud's dumps) are backed up too")
    (is (lib.hasInfix "node-down-pod-deletion-policy: \"delete-both-statefulset-and-deployment-pod\""
      (object labs.default "longhorn" "ConfigMap" "longhorn-default-setting").data."default-setting.yaml"
    ) "longhorn: apps on a dead node start elsewhere by themselves")
    (is
      (
        !(lib.any (
          o: o.kind == "Job" && o.metadata.name == "longhorn-pre-upgrade"
        ) labs.default.nixidyEnv.config.applications.longhorn.objects)
      )
      "longhorn: no pre-upgrade hook (on a fresh cluster it waits forever for a service account the sync itself creates)"
    )
    (is (
      let
        inherit ((master labs.default).systemd.services.argocd-bootstrap) script;
        after = lib.last (lib.splitString "Syncing Longhorn for the first time" script);
      in
      lib.hasInfix "Syncing Longhorn for the first time" script
      && lib.hasInfix "appprojects.argoproj.io default" (lib.head (lib.splitString "operation" after))
    ) "bootstrap: a fresh cluster syncs Longhorn once (manual-sync; the apps after it wait for it)")
    (is
      (
        let
          inherit ((master labs.default).systemd.services.argocd-bootstrap) script;
          parts = lib.splitString "already bootstrapped" script;
        in
        lib.length parts == 2
        && lib.hasInfix "Application-apps.yaml" (
          lib.head (lib.reverseList (lib.splitString "get applications.argoproj.io apps" (lib.head parts)))
        )
      )
      "bootstrap: on an existing cluster, the parent Application follows this nixlab version (nothing else manages it)"
    )
    (is
      (
        let
          apps = labs.default.nixidyEnv.config.applications;
        in
        apps.apps.syncPolicy.retry.limit == -1
        && apps.pihole.syncPolicy.retry.limit == -1
        && apps.pihole.syncPolicy.retry.backoff.maxDuration == "1m"
      )
      "every app (and the app-of-apps) keeps retrying a failed sync instead of giving up after 5 attempts"
    )
    (is (
      labs.default.nixidyEnv.config.applications.argocd.helm.releases.argocd.values.configs.cm
      ? "resource.customizations.health.gateway.networking.k8s.io_Gateway"
    ) "argocd: a Gateway is healthy once accepted, while its certificates are still being issued")
    (is
      (
        let
          names = lab: map (p: p.name or "") (master lab).environment.systemPackages;
        in
        lib.elem "nixlab-restore-all" (names labs.app-backups)
        && lib.elem "nixlab-restore-nextcloud-db" (names labs.app-backups)
        && lib.elem "nixlab-restore-db" (names labs.app-backups)
        && !(lib.elem "nixlab-restore-all" (names labs.default))
      )
      "per-app backups: masters can restore everything as of a time, and Nextcloud's database and nixlab.database ones from a dump"
    )
    (is (
      let
        lab = mkTestLab {
          overrides = {
            monitoring.enable = true;
            backups = {
              target = "s3://homelab-backup@auto/longhorn";
              s3Endpoint = "https://r2.example.com";
              apps.enable = true;
            };
          };
        };
        scrape =
          lab.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs;
      in
      lib.hasInfix "\"job_name\":\"volsync\"" scrape
      && lib.hasInfix "insecure_skip_verify" scrape
      && !(lib.hasInfix "volsync" labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs)
    ) "monitoring: VolSync's metrics are scraped (AppBackupOutOfSync) when per-app backups are on")
    (is
      (
        let
          lightApp = labs.monitoring.nixidyEnv.config.applications.monitoring;
          light = lightApp.helm.releases.prometheus.values;
          full = labs.monitoring-full.nixidyEnv.config.applications.monitoring.objects;
          # A rendered Service's port names, and the light flavor scraping one.
          ports = app: name: map (p: p.name) (object labs.monitoring app "Service" name).spec.ports;
          scraped =
            job: service: port:
            lib.hasInfix ''"job_name":"${job}"'' light.extraScrapeConfigs
            && lib.hasInfix ''"regex":"${service};${port}"'' light.extraScrapeConfigs
            && lib.elem port (ports (if job == "alertmanager" then "monitoring" else job) service);
          monitorPort =
            name:
            (lib.head
              (lib.findFirst (o: o.kind == "ServiceMonitor" && o.metadata.name == name) null full).spec.endpoints
            ).port;
        in
        scraped "cert-manager" "cert-manager" (monitorPort "cert-manager")
        && scraped "longhorn" "longhorn-backend" (monitorPort "longhorn")
        && scraped "alertmanager" "prometheus-alertmanager" "http"
      )
      "monitoring: cert-manager, Longhorn and Alertmanager are scraped at ports their Services have (both flavors)"
    )
    (is
      (
        let
          rules =
            lib.concatMap (g: g.rules)
              labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.serverFiles."alerting_rules.yml".groups;
          missing = (lib.findFirst (r: (r.alert or "") == "ScrapeJobMissing") { expr = ""; } rules).expr;
        in
        lib.all (job: lib.hasInfix ''absent(up{job="${job}"})'' missing) [
          "longhorn"
          "cert-manager"
          "smartctl"
          "alertmanager"
          "argocd"
        ]
        && lib.any (r: (r.alert or "") == "AlertmanagerFailedToSendAlerts") rules
        && lib.any (r: (r.alert or "") == "NodeSystemdUnitFailed") rules
      )
      "monitoring (light): an alert for each of nixlab's scrape jobs that finds nothing, and for the pipeline's own failures"
    )
    (is
      (
        let
          np = lab: object lab "longhorn" "NetworkPolicy" "longhorn-manager";
          scrapeRule =
            lab: lib.findFirst (r: map (p: p.port) (r.ports or [ ]) == [ 9500 ]) null (np lab).spec.ingress;
          prometheusLabels =
            (object labs.monitoring "monitoring" "Deployment" "prometheus-server")
            .spec.template.metadata.labels;
        in
        (scrapeRule labs.monitoring).from == [
          {
            namespaceSelector.matchLabels."kubernetes.io/metadata.name" = "monitoring";
            podSelector.matchLabels."app.kubernetes.io/name" = "prometheus";
          }
        ]
        && prometheusLabels."app.kubernetes.io/name" == "prometheus"
        && np labs.default != null
        && scrapeRule labs.default == null
      )
      "monitoring: Prometheus may reach longhorn-manager's metrics through the chart's NetworkPolicy (only with monitoring on)"
    )
    (is (!hasApp labs.default.nixidyEnv "monitoring") "monitoring is off by default")
    (is (hasApp labs.monitoring.nixidyEnv "monitoring") "monitoring on: monitoring app")
    (is (lib.all (o: !(o.spec ? minReadySeconds)) (
      lib.filter (
        o: o.kind == "StatefulSet"
      ) labs.monitoring.nixidyEnv.config.applications.monitoring.objects
    )) "monitoring: no minReadySeconds: 0 (the API server drops it, so Argo CD would never be in sync)")
    (is (
      labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.server.resources.limits.memory
      == "1536Mi"
    ) "monitoring: Prometheus has room above a 3-node cluster's ~660Mi")
    (is (lib.elem "/spec/volumeClaimTemplates" labs.monitoring.nixidyEnv.config.applications.monitoring.ignoreDifferences.statefulset-claim-templates.jsonPointers) "monitoring: Argo CD ignores the StatefulSets' claim templates (filled in by the API server)")
    (is (
      labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases ? prometheus
    ) "the light flavor (default) is plain Prometheus")
    (is (
      labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases ? kube-prometheus-stack
    ) "the full flavor is kube-prometheus-stack")
    (is (lib.hasInfix "alertmanager-notifications" (secretsScript labs.monitoring)) "monitoring on: notification secrets are pushed")
    (is (lib.hasInfix "grafana-admin" (secretsScript labs.monitoring)) "monitoring on: Grafana's admin secret is pushed")
    (is (
      lib.hasInfix "monitoring_ntfy_url" (secretsScript labs.monitoring)
      && !lib.hasInfix "monitoring_ntfy_url" (secretsScript labs.default)
    ) "ntfy on: its URL is delivered (and only then)")
    (is (
      let
        am =
          labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.alertmanager.config;
        notify = lib.findFirst (r: r.name == "notify") { } am.receivers;
      in
      map (w: w.url_file) notify.webhook_configs == [
        "/etc/alertmanager/secrets/alertmanager-notifications/webhook-url"
        "/etc/alertmanager/secrets/alertmanager-notifications/ntfy-url"
      ]
    ) "the webhook and ntfy channels are both kept")
    (is (
      lib.hasInfix ''"job_name":"smartctl"'' labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs
      &&
        lib.any (c: c.job_name == "smartctl")
          labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases.kube-prometheus-stack.values.prometheus.prometheusSpec.additionalScrapeConfigs
    ) "both flavors scrape disk health")
    (is (
      (master labs.monitoring).services.prometheus.exporters.smartctl.enable
      && !(master labs.monitoring).services.prometheus.exporters.smartctl.openFirewall
      && !(master labs.default).services.prometheus.exporters.smartctl.enable
    ) "monitoring on: nodes run the SMART exporter, not open to the LAN")
    (is (hasApp labs.example-app.nixidyEnv "uptime-kuma") "apps/: extra app modules are deployed")
    (is (
      !hasApp labs.default.nixidyEnv "volsync" && !hasApp labs.backups-s3.nixidyEnv "volsync"
    ) "per-app backups are opt-in")
    (is
      (
        hasApp labs.app-backups.nixidyEnv "snapshot-controller"
        &&
          labs.app-backups.nixidyEnv.config.applications.snapshot-controller.syncWave
          < labs.app-backups.nixidyEnv.config.applications.volsync.syncWave
      )
      "per-app backups: the volume snapshot API (VolSync needs it; k3s doesn't ship it), before VolSync"
    )
    (is (
      let
        sources = lib.filter (
          o: o.kind == "ReplicationSource"
        ) labs.app-backups.nixidyEnv.config.applications.app-backups.objects;
        names = map (o: "${o.metadata.namespace}/${o.metadata.name}") sources;
      in
      hasApp labs.app-backups.nixidyEnv "volsync"
      && lib.all (n: lib.elem n names) [
        "nextcloud/nextcloud-nextcloud"
        "nextcloud/nextcloud-db-dumps"
        "pihole-system/pihole"
        "wireguard-system/wireguard-data"
        "uptime-kuma/uptime-kuma-app-data"
        "custom/my-data"
      ]
      && lib.all (
        o: o.spec.restic.copyMethod == "Clone" && o.spec.restic.repository == "volsync-${o.metadata.name}"
      ) sources
    ) "per-app backups: the platform's volumes, webApp's and listed ones; clones on Longhorn")
    (is (lib.all (o: o.spec.restic.copyMethod == "Direct") (
      lib.filter (
        o: o.kind == "ReplicationSource"
      ) labs.app-backups-local.nixidyEnv.config.applications.app-backups.objects
    )) "per-app backups on local storage: the volume itself")
    (is
      (
        let
          objs = labs.app-backups.nixidyEnv.config.applications.app-backups.objects;
          class = lib.findFirst (o: o.kind == "StorageClass") null objs;
          localObjs = labs.app-backups-local.nixidyEnv.config.applications.app-backups.objects;
        in
        class.metadata.name == "longhorn-nobackup"
        && class.provisioner == "driver.longhorn.io"
        &&
          builtins.fromJSON class.parameters.recurringJobSelector == [
            {
              name = "nobackup";
              isGroup = true;
            }
          ]
        && lib.all (o: o.spec.restic.cacheStorageClassName == "longhorn-nobackup") (
          lib.filter (o: o.kind == "ReplicationSource") objs
        )
        && !(lib.any (o: o.kind == "StorageClass") localObjs)
        && lib.all (o: o.spec.restic.cacheStorageClassName == "local-path") (
          lib.filter (o: o.kind == "ReplicationSource") localObjs
        )
      )
      "per-app backups: VolSync's restic caches are kept out of Longhorn's nightly backups (a class whose volumes join no backup group)"
    )
    (is (hasApp labs.app-backups.nixidyEnv "nextcloud-db-dump") "per-app backups: Nextcloud's database is dumped (its dumps are backed up, not its live files)")
    (is (
      let
        s = secretsScript labs.app-backups;
      in
      lib.hasInfix "volsync-nextcloud-nextcloud" s
      && lib.hasInfix "backup_restic_password" s
      && lib.hasInfix "s3:https://r2.example.com/homelab-backup/longhorn/volsync/nextcloud-nextcloud-nextcloud" s
    ) "per-app backups: each volume's repository, password and S3 keys")
    (is (
      (object labs.app-backups "nixlab-secrets" "Namespace" "nextcloud")
      .metadata.annotations."volsync.backube/privileged-movers" == "true"
    ) "per-app backups: VolSync may read the apps' files")
    (is (
      let
        apps' = apps labs.single.nixidyEnv;
      in
      !(lib.elem "longhorn" apps')
      && !(lib.elem "metallb" apps')
      && !(lib.elem "argocd" apps')
      && lib.elem "traefik" apps'
      && lib.elem "pihole" apps'
    ) "single: no Longhorn, MetalLB or Argo CD; the rest of the platform")
    (is (
      let
        c = master labs.single;
        f = c.services.k3s.extraFlags;
      in
      !lib.hasInfix "--cluster-init" f
      && !lib.hasInfix "--disable=servicelb" f
      && !lib.hasInfix "--disable=local-storage" f
    ) "single: k3s on SQLite (no etcd), with its own load balancer and local storage")
    (is (
      let
        svc = object labs.single "pihole" "Service" "pihole-web";
      in
      svc != null
      && svc.spec.type == "ClusterIP"
      && (object labs.default "pihole" "Service" "pihole-web").spec.type == "LoadBalancer"
    ) "single: Pi-hole's web UI only through the gateway (its port 80 would clash)")
    (is (lib.hasInfix "192.168.1.50 pihole.home" (builtins.toJSON labs.single.nixidyEnv.config.applications.pihole.helm.releases.pihole.values)) "single: Pi-hole points names at the node's address")
    (is (!(master labs.default).services.samba.enable) "no NAS by default")
    (is (
      let
        c = master labs.nas;
      in
      c.boot.supportedFilesystems.zfs
      && builtins.match "[0-9a-f]{8}" c.networking.hostId != null
      && c.boot.zfs.extraPools == [ "tank" ]
      && lib.hasInfix "raidz1 /dev/sdb /dev/sdc /dev/sdd" c.systemd.services.nixlab-nas-pool.script
    ) "NAS: a ZFS raidz1 pool on its node, imported at boot, with a stable hostId")
    (is (lib.hasInfix "isn't empty" (master labs.nas).systemd.services.nixlab-nas-pool.script) "NAS: disks with data on them are refused")
    (is (
      let
        m = (master labs.nas).services.samba.settings.media;
      in
      m."valid users" == "alice bob"
      && m."write list" == "alice"
      && m."read only" == "yes"
      && m."vfs objects" == "shadow_copy2"
    ) "NAS: per-share users (read/write and read-only), snapshots as previous versions")
    (is (
      let
        c = master labs.nas;
      in
      lib.hasInfix "/tank/media 192.168.1.0/24(rw" c.services.nfs.server.exports
      && !lib.hasInfix "/tank/private" c.services.nfs.server.exports
    ) "NAS: only the shares marked nfs are exported, to the LAN")
    (is (
      let
        c = master labs.nas;
      in
      c.services.samba.settings.global."hosts allow" == "192.168.1.0/24 127.0.0.1"
      && lib.hasInfix "-s 192.168.1.0/24 -m multiport --dports 139,445,2049,5357" c.networking.firewall.extraCommands
      && !c.services.samba.openFirewall
    ) "NAS: shares answer the LAN only")
    (is (
      (master labs.nas).sops.secrets ? nas_password_alice
      && (master labs.nas).services.sanoid.datasets.tank.daily == 30
    ) "NAS: passwords from SOPS, daily snapshots kept 30 days")
    (is (!labs.nas.nixosConfigurations.tworker.config.services.samba.enable) "NAS: only on its node")
    (is (
      (master labs.default).disko.devices.disk.main.content.partitions.root.content.type == "lvm_pv"
    ) "disks aren't encrypted by default")
    (is (
      let
        root = (master labs.encrypted).disko.devices.disk.main.content.partitions.root.content;
      in
      root.type == "luks" && root.passwordFile == "/tmp/disk.key" && root.content.type == "lvm_pv"
    ) "encrypted: LUKS under the LVM volume, formatted with the install-time passphrase")
    (is (lib.elem "tpm2-device=auto" (master labs.encrypted).boot.initrd.luks.devices.crypted.crypttabExtraOpts) "encrypted: the TPM unlocks it at boot")
    (is (
      let
        inherit ((master labs.encrypted).boot.initrd.network) ssh;
      in
      ssh.enable
      && ssh.port == 2222
      && ssh.authorizedKeys == [ baseVars.clusterSshKey ]
      && ssh.hostKeys == [ "/persist/etc/secrets/initrd/ssh_host_ed25519_key" ]
      &&
        (master labs.encrypted).boot.initrd.systemd.users.root.shell
        == "/bin/systemd-tty-ask-password-agent"
    ) "encrypted: remote unlock over SSH (port 2222, your cluster key) asks for the passphrase")
    (is
      (
        ((master labs.encrypted).boot.initrd.systemd.network.networks."10-lan".dhcpV4Config.ClientIdentifier
          or null
        ) == "mac"
      )
      "encrypted: the boot stage asks DHCP by MAC, so it gets the node's usual address (for remote unlock)"
    )
    (is (
      labs.encrypted.nixosConfigurations.tworker.config.disko.devices.disk.main.content.partitions.root.content.type
      == "lvm_pv"
    ) "encrypted: only the nodes that ask for it")
    (is (
      let
        c = master labs.encrypted-no-tpm;
      in
      c.boot.initrd.luks.devices.crypted.crypttabExtraOpts == [ ] && !c.boot.initrd.network.ssh.enable
    ) "encryption without TPM or remote unlock: asks at the console")
    (is (!(master labs.default).power.ups.enable) "no UPS by default")
    (is (
      let
        u = (master labs.power).power.ups;
      in
      u.mode == "netserver"
      && u.upsmon.monitor.ups.type == "primary"
      && u.users.nixlab.upsmon == "primary"
    ) "UPS: its node is the primary")
    (is (
      let
        u = labs.power.nixosConfigurations.tworker.config.power.ups;
      in
      u.mode == "netclient"
      &&
        u.upsmon.monitor.ups == u.upsmon.monitor.ups
        // {
          system = "ups@192.168.1.10";
          type = "secondary";
        }
    ) "UPS: the other nodes watch it as secondaries, at its address")
    (is (
      lib.hasInfix "-s 192.168.1.0/24 --dport 3493" (master labs.power).networking.firewall.extraCommands
      && !lib.hasInfix "3493" labs.power.nixosConfigurations.tworker.config.networking.firewall.extraCommands
    ) "UPS: only its node opens NUT's port, to the LAN")
    (is (
      labs.power.nixosConfigurations.tworker.config.networking.interfaces.enp1s0.wakeOnLan.enable
      && lib.hasInfix "wakeonlan aa:bb:cc:dd:ee:ff" (master labs.power)
      .systemd.services.nixlab-wake-nodes.script
    ) "Wake-on-LAN: the card wakes, and the master wakes the node when it boots")
    (is (
      lib.any (r: lib.hasInfix "kubelet.conf.d/50-nixlab-graceful-shutdown.conf" r)
        (master labs.default).systemd.tmpfiles.rules
      && !lib.hasInfix "shutdown-grace" (master labs.default).services.k3s.extraFlags
      && (master labs.default).services.logind.settings.Login.InhibitDelayMaxSec == 90
    ) "every shutdown stops pods gracefully")
    (is (!(master labs.default).services.tailscale.enable) "Tailscale is off by default")
    (is (
      let
        ts = (master labs.tailscale).services.tailscale;
      in
      ts.enable
      && ts.useRoutingFeatures == "server"
      && ts.authKeyFile == (master labs.tailscale).sops.secrets.tailscale_auth_key.path
      && lib.elem "--advertise-routes=192.168.1.0/24" ts.extraUpFlags
      && lib.elem "--login-server=https://headscale.example.org" ts.extraUpFlags
    ) "Tailscale on: the master routes the LAN, with the SOPS auth key and your login server")
    (is (
      !labs.tailscale.nixosConfigurations.tworker.config.services.tailscale.enable
    ) "Tailscale on: workers aren't routers by default")
    (is
      (
        let
          c = labs.renamed-node.nixosConfigurations.tmaster.config;
        in
        c.services.tailscale.enable
        && c.power.ups.mode == "netserver"
        && c.systemd.services ? nixlab-nas-pool
      )
      "a node named by its key (tmaster), not its hostname (mybox): Tailscale, the NAS and the UPS still land on it"
    )
    (is (lib.elem "/var/lib/tailscale" (
      map (d: d.directory or d) (master labs.tailscale).environment.persistence."/persist".directories
    )) "Tailscale on: the node's identity survives reboots")
    (is (hasApp labs.scaffolded-app.nixidyEnv "scaffolded") "a new-app scaffold renders as an app")
    (is ((master labs.default).systemd.services ? argocd-bootstrap) "the master bootstraps Argo CD")
    (is (
      (master labs.default).system.autoUpgrade.flake
      == "git+https://github.com/youruser/nixlab.git?ref=main#tmaster"
    ) "nodes self-upgrade from main of gitRepository")
    (is (
      (master labs.default).system.autoUpgrade.dates == "03:30"
      && labs.default.nixosConfigurations.tworker.config.system.autoUpgrade.dates == "03:45"
    ) "the master upgrades first, the worker spacingMinutes later")
    (is (
      !(master (mkTestLab {
        overrides.autoUpgrade.enable = false;
      })).system.autoUpgrade.enable
    ) "autoUpgrade can be turned off")
    (is (
      !(labs.default.nixosConfigurations.tworker.config.systemd.services ? argocd-bootstrap)
    ) "workers don't")
  ];

  # With another VPN subnet and LAN, none of the default addresses remain in
  # the rendered manifests (checked on the real output).
  custom-network-addresses = pkgs.runCommand "custom-network-addresses" { } ''
    render=${labs.custom-network.nixidyEnv.environmentPackage}
    # -R: the render is a tree of symlinks.
    matches=$(grep -RlE '10\.0\.100\.|192\.168\.1\.0/24' "$render" || true)
    if [ -n "$matches" ]; then echo "default addresses left in: $matches"; exit 1; fi
    grep -Rq '10\.8\.0\.1/24' "$render/wireguard" || { echo "the VPN server isn't 10.8.0.1"; exit 1; }
    touch $out
  '';

  # Flux (gitops.engine = "flux"): flux-apps/ in the render.
  flux =
    let
      lab = labs.flux;
      fluxObjects =
        lab:
        map (f: builtins.fromJSON f.text) (
          lib.attrValues (
            lib.filterAttrs (path: _: lib.hasPrefix "flux-apps/" path) lab.nixidyEnv.config.nixidy.extraFiles
          )
        );
      fluxApp =
        lab: name:
        lib.findFirst (o: o.kind == "Kustomization" && o.metadata.name == name) null (fluxObjects lab);
      dependsOn = lab: name: map (d: d.name) ((fluxApp lab name).spec.dependsOn or [ ]);
    in
    expect "flux" [
      (is (lib.all (name: fluxApp lab name != null) (apps lab.nixidyEnv)) "every app has a Kustomization")
      (is (
        (fluxApp lab "apps").spec.path == "./flux-apps" && (fluxApp lab "apps").spec.prune
      ) "the root Kustomization keeps flux-apps/ in sync")
      (is (lib.any (
        o:
        o.kind == "GitRepository"
        && o.spec.url == lab.nixidyEnv.config.nixidy.target.repository
        && o.spec.ref.branch == "k8s-rendered"
      ) (fluxObjects lab)) "the GitRepository is the rendered branch")
      (is (fluxApp lab "longhorn").spec.suspend "Longhorn is suspended (manual, like its Argo CD sync)")
      (is (lib.all (name: !(lib.elem "longhorn" (dependsOn lab name))) (
        apps lab.nixidyEnv
      )) "nothing waits for the suspended Longhorn")
      (is (
        dependsOn lab "metallb-config" == [ "metallb" ]
      ) "sync waves become dependsOn: MetalLB's config after MetalLB")
      (is (
        lib.elem "traefik" (dependsOn lab "pihole") && lib.elem "metallb-config" (dependsOn lab "pihole")
      ) "an app waits for the whole wave before it")
      (is (
        dependsOn lab "flux" == [ ] && dependsOn lab "nixlab-secrets" == [ ]
      ) "the first wave waits for nothing")
      (is (
        let
          created = map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") (fluxObjects lab));
          declared = lib.concatMap (
            app: map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") app.objects)
          ) (lib.attrValues lab.nixidyEnv.config.applications);
        in
        lib.all (name: lib.elem lab.nixidyEnv.config.applications.${name}.namespace (created ++ declared)) (
          apps lab.nixidyEnv
        )
      ) "every app's namespace is created (Flux doesn't, unlike Argo CD)")
      (is (lib.all (
        o: o.kind != "Namespace" || o.metadata.annotations."kustomize.toolkit.fluxcd.io/prune" == "disabled"
      ) (fluxObjects lab)) "Flux never deletes the namespaces it creates")
      # An app no longer rendered goes with what it deployed (Argo CD deletes
      # its objects; volumes, CRDs, namespaces and the Gateway stay), but
      # Longhorn: storage stays under volumes.
      (is (lib.hasInfix "resources-finalizer.argocd.argoproj.io/background" (builtins.readFile "${labs.default.nixidyEnv.environmentPackage}/apps/Application-traefik.yaml")) "a removed app's objects go with it (Argo CD's finalizer)")
      (is (
        !(lib.hasInfix "finalizers" (
          builtins.readFile "${labs.default.nixidyEnv.environmentPackage}/apps/Application-longhorn.yaml"
        ))
      ) "but not Longhorn's: turning it off leaves storage in place")
      # Cilium's gateway has its GatewayClass (the chart's "auto" can't see
      # the cluster from a render).
      (is
        (
          builtins.pathExists "${labs.cilium-gateway.nixidyEnv.environmentPackage}/cilium-gateway/GatewayClass-cilium.yaml"
          && !(builtins.pathExists "${labs.cilium-gateway.nixidyEnv.environmentPackage}/cilium/GatewayClass-cilium.yaml")
        )
        "Cilium's gateway: the GatewayClass cilium exists, with the Gateway API's CRDs (not in Cilium's app, which goes first)"
      )
      # Cilium's settings reach its running pods (they read them at start).
      (is (
        let
          r = labs.cilium-gateway.nixidyEnv.environmentPackage;
        in
        lib.hasInfix "cilium.io/cilium-configmap-checksum" (
          builtins.readFile "${r}/cilium/Deployment-cilium-operator.yaml"
        )
        && lib.hasInfix "cilium.io/cilium-configmap-checksum" (
          builtins.readFile "${r}/cilium/DaemonSet-cilium.yaml"
        )
      ) "a change to Cilium's settings restarts its operator and agents")
      # Switching gateways (ingress.implementation): the old app's removal
      # leaves the Gateway (and its certificates) for the new one to adopt.
      (is (lib.hasInfix "Delete=false" (builtins.readFile "${labs.default.nixidyEnv.environmentPackage}/traefik/Gateway-nixlab.yaml")) "the Gateway is never deleted by Argo CD (it moves between implementations' apps)")
      (is (lib.hasInfix "kustomize.toolkit.fluxcd.io/prune: disabled" (builtins.readFile "${labs.flux.nixidyEnv.environmentPackage}/traefik/Gateway-nixlab.yaml")) "nor by Flux")
      (is (fluxObjects labs.default == [ ]) "Argo CD (the default): no flux-apps/")
      (is (
        let
          g = import ../modules/k8s/backends/gitops { inherit lib; };
        in
        lib.all (e: lib.all (f: e ? ${f}) g.interface) (lib.attrValues g.engines)
      ) "every GitOps engine provides the whole interface (gitops/default.nix)")
      # Cilium's gateway: NixOS' reverse-path filter drops its proxy's traffic
      # to the pods (off with Cilium, loose with flannel), and switching back to
      # Traefik frees the address Cilium's Service holds.
      (is (
        !(master labs.cilium).networking.firewall.checkReversePath
        && (master labs.default).networking.firewall.checkReversePath == "loose"
      ) "the reverse-path filter: off with Cilium (its proxy's traffic), loose with flannel")
      (is (
        (master labs.cilium).systemd.services ? nixlab-gateway-handover
        && !((master labs.cilium-gateway).systemd.services ? nixlab-gateway-handover)
        && !((master labs.default).systemd.services ? nixlab-gateway-handover)
      ) "with Cilium and Traefik, the master frees the gateway's address from Cilium's leftover Service")
      # A lab without Secrets has no age key: Argo CD's repo server (and its
      # KSOPS sidecar) starts anyway.
      (is (lib.hasInfix "optional: true" (builtins.readFile "${labs.argocd-only.nixidyEnv.environmentPackage}/argocd/Deployment-argocd-repo-server.yaml")) "Argo CD's repo server doesn't need the age key (labs without Secrets have none)")
      # Switching engines on a running cluster: the master removes the others
      # first (keeping what they deployed), before the new one's bootstrap.
      (is (
        let
          h = (master labs.default).systemd.services.nixlab-gitops-handover;
        in
        lib.hasInfix "Removing Flux" h.script
        && !(lib.hasInfix "Removing Argo CD" h.script)
        && lib.elem "argocd-bootstrap.service" h.before
      ) "Argo CD in use: the master removes Flux, if it's there, before Argo CD's bootstrap")
      (is (
        let
          h = (master labs.flux).systemd.services.nixlab-gitops-handover;
        in
        lib.hasInfix "Removing Argo CD" h.script
        && !(lib.hasInfix "Removing Flux" h.script)
        && lib.elem "flux-bootstrap.service" h.before
      ) "Flux in use: the master removes Argo CD, if it's there, before Flux's bootstrap")
      (is (
        let
          s = (master labs.no-gitops).systemd.services.nixlab-gitops-handover.script;
        in
        lib.hasInfix "Removing Argo CD" s && lib.hasInfix "Removing Flux" s
      ) "GitOps off: the master removes either engine (k3s' auto-deploy takes over)")
      (is (
        let
          s = (master labs.flux).systemd.services.nixlab-gitops-handover.script;
        in
        lib.hasInfix ''{"metadata":{"finalizers":null}}'' s
      ) "the handover strips Argo CD's finalizers first: deleting an Application leaves its resources")
      (is (
        let
          n = import ../modules/k8s/backends/network { inherit lib; };
        in
        lib.all (st: lib.all (f: st ? ${f}) n.interface) (lib.attrValues n.stacks)
      ) "every network stack provides the whole interface (network/default.nix)")
      (is (
        let
          i = import ../modules/k8s/backends/ingress { inherit lib; };
        in
        lib.all (g: lib.all (f: g ? ${f}) i.interface) (lib.attrValues i.gateways)
      ) "every gateway provides the whole interface (ingress/default.nix)")
      (is (
        let
          light =
            labs.flux-monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values;
          full = labs.flux-monitoring-full.nixidyEnv.config.applications.monitoring;
        in
        light.kube-state-metrics.customResourceState.enabled
        && lib.hasInfix ''"job_name":"flux"'' light.extraScrapeConfigs
        && full.helm.releases.kube-prometheus-stack.values.kube-state-metrics.customResourceState.enabled
        && lib.any (o: o.kind == "PodMonitor" && o.metadata.name == "flux") full.objects
      ) "monitoring: Flux's readiness (kube-state-metrics) and its controllers' metrics, both flavors")
    ];

  # Cilium (network.stack = "cilium", k8s/backends/network/cilium.nix).
  cilium =
    let
      lab = labs.cilium;
      m = master lab;
      flags = m.services.k3s.extraFlags;
      app = name: lab.nixidyEnv.config.applications.${name};
      gatewayLab = labs.cilium-gateway;
      gatewayObj = lib.findFirst (
        o: o.kind == "Gateway"
      ) null gatewayLab.nixidyEnv.config.applications.cilium-gateway.objects;
    in
    expect "cilium" [
      (is (lib.all (f: lib.hasInfix f flags) [
        "--flannel-backend=none"
        "--disable-network-policy"
        "--disable-kube-proxy"
        "--disable=servicelb"
      ]) "k3s: no flannel, kube-proxy, network policy controller or service load balancer")
      (is (
        !lib.hasInfix "--flannel-backend" (master labs.default).services.k3s.extraFlags
      ) "flannel (the default) keeps k3s' own")
      (is (
        (app "cilium").helm.releases.cilium.values.k8sServiceHost == "192.168.1.10"
        && (app "cilium").syncWave < (app "nixlab-secrets").syncWave
      ) "Cilium reaches the API server at the first master's address, and comes first")
      (is (
        !hasApp lab.nixidyEnv "metallb" && hasApp lab.nixidyEnv "cilium-config"
      ) "no MetalLB: Cilium's own address pool instead")
      (is (
        lib.elem 4240 m.networking.firewall.allowedTCPPorts
        && lib.elem "lxc+" m.networking.firewall.trustedInterfaces
        && !(lib.elem 7946 m.networking.firewall.allowedTCPPorts)
      ) "the firewall opens Cilium's ports, not MetalLB's")
      (is (
        m.systemd.services ? nixlab-network-bootstrap
        && lib.elem "nixlab-network-bootstrap.service" m.systemd.services.argocd-bootstrap.after
      ) "the master installs Cilium before Argo CD")
      (is (
        !((master labs.default).systemd.services ? nixlab-network-bootstrap)
      ) "flannel: nothing to install")
      (is (
        (lib.findFirst (o: o.kind == "Service") null (app "wireguard").objects)
        .metadata.annotations."lbipam.cilium.io/ips" == "192.168.1.194"
      ) "services ask Cilium for their fixed address")
      (is (
        gatewayObj.spec.gatewayClassName == "cilium"
        && !hasApp gatewayLab.nixidyEnv "traefik"
        &&
          lib.head gatewayObj.spec.addresses == {
            type = "IPAddress";
            value = "192.168.1.193";
          }
      ) "Cilium's gateway: its GatewayClass, its address, no Traefik")
      (is (
        gatewayLab.nixidyEnv.config.applications.cilium.helm.releases.cilium.values.gatewayAPI.enabled
        && !lab.nixidyEnv.config.applications.cilium.helm.releases.cilium.values.gatewayAPI.enabled
      ) "Cilium serves the Gateway API only when asked")
    ];

  # nixlab.webApp with a sidecar container sharing its volume.
  web-app-sidecars =
    let
      lab = mkTestLab {
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.webApp {
              name = "blog";
              image = "docker.io/library/nginx:1.29";
              port = 80;
              storage."/usr/share/nginx/html" = "1Gi";
              sidecars = [
                {
                  name = "sync";
                  image = "docker.io/library/alpine:3.22";
                  command = [
                    "sleep"
                    "infinity"
                  ];
                  volumeMounts = [
                    {
                      name = "blog-usr-share-nginx-html";
                      mountPath = "/data";
                    }
                  ];
                }
              ];
            }
          )
        ];
      };
      pod =
        (lib.findFirst (o: o.kind == "Deployment") null lab.nixidyEnv.config.applications.blog.objects)
        .spec.template.spec;
      # An app that talks to the Kubernetes API.
      withToken =
        (lib.findFirst (o: o.kind == "Deployment") null
          (mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.webApp {
                  name = "operator";
                  image = "docker.io/traefik/whoami:v1.11.0";
                  port = 80;
                  serviceAccountToken = true;
                }
              )
            ];
          }).nixidyEnv.config.applications.operator.objects
        ).spec.template.spec;
    in
    expect "web-app-sidecars" [
      (is (
        map (c: c.name) pod.containers == [
          "blog"
          "sync"
        ]
      ) "the app's container, then the sidecar, in one pod")
      (is (
        lib.any (v: v.name == "blog-usr-share-nginx-html") pod.volumes
        &&
          (lib.elemAt pod.containers 1).volumeMounts == [
            {
              name = "blog-usr-share-nginx-html";
              mountPath = "/data";
            }
          ]
      ) "the sidecar mounts the app's volume")
      (is (
        !pod.automountServiceAccountToken
        && !(lib.head pod.containers).securityContext.allowPrivilegeEscalation
      ) "no Kubernetes API token in the pod unless asked, and no privilege escalation")
      (is withToken.automountServiceAccountToken "an app that talks to the Kubernetes API can have the token (serviceAccountToken = true)")
    ];

  # nixlab.chartApp: a chart, routed and backed up like a webApp.
  chart-app =
    let
      lab = mkTestLab {
        extraAppModules = [
          (
            { nixlab, charts, ... }:
            nixlab.chartApp {
              name = "lb";
              chart = charts.metallb.metallb;
              host = "lb.yourdomain.example.com";
              service = "lb-web";
              port = 8080;
              backupClaims = [ "data" ];
            }
          )
        ];
      };
      app = lab.nixidyEnv.config.applications.lb;
      route = lib.findFirst (o: o.kind == "HTTPRoute") null app.objects;
    in
    expect "chart-app" [
      (is (
        app.helm.releases ? lb && lib.any (o: o.kind == "Deployment") app.objects
      ) "the chart is rendered")
      (is (
        lib.head (lib.head route.spec.rules).backendRefs == {
          name = "lb-web";
          port = 8080;
        }
        && route.spec.hostnames == [ "lb.yourdomain.example.com" ]
      ) "routed at its host to the chart's Service")
      (is (lib.elem "lb.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.hosts) "the gateway gets a listener (and certificate) for it")
      (is (lib.elem {
        namespace = "lb";
        claim = "data";
      } lab.nixidyEnv.config.nixlab.backupVolumes) "its volume is backed up")
    ];

  # vars.toml or vars.yaml instead of vars.nix: the same settings, the same
  # result (lib/build/vars-file.nix).
  vars-toml = varsFormatTest "toml" "json2toml ${baseVarsJson} $out/vars.toml";
  vars-yaml = varsFormatTest "yaml" "yq -p json -o yaml ${baseVarsJson} > $out/vars.yaml";
  # Several settings files: refused, naming them.
  vars-several = testLib.mkSandboxTest {
    name = "vars-several";
    runtimeInputs = [ pkgs.nix ];
    setup = "mkdir repo && cd repo && echo '{ }' > vars.nix && echo 'domain: x' > vars.yaml";
    steps = [
      {
        desc = "vars.nix and vars.yaml together are refused, naming both";
        succeed = "! nix-instantiate --eval -E '(import ${../lib/build/vars-file.nix} { pkgs = null; }).find ./.' 2>err && grep -c 'your repo has vars.nix and vars.yaml: keep one of them' err >/dev/null";
      }
      {
        desc = "one of them is fine";
        succeed = "rm vars.nix && [ \"$(nix-instantiate --eval -E '(import ${../lib/build/vars-file.nix} { pkgs = null; }).find ./.')\" = '\"vars.yaml\"' ]";
      }
    ];
  };

  # nixlab.database: Postgres with a generated password, backed up.
  database =
    let
      # As the docs show it: with its app, in one file.
      dbApp = {
        extraAppModules = [
          (
            { lib, nixlab, ... }:
            lib.mkMerge [
              (nixlab.database {
                name = "myapp-db";
                namespace = "myapp";
              })
              (nixlab.webApp {
                name = "myapp";
                image = "docker.io/traefik/whoami:v1.11.0";
                port = 80;
                secretEnv.DB_PASSWORD = {
                  secret = "myapp-db";
                  key = "password";
                };
              })
            ]
          )
        ];
      };
      lab = mkTestLab dbApp;
      # With per-app backups on Longhorn, and on local storage.
      backedUp =
        overrides:
        mkTestLab (
          dbApp
          // {
            overrides = lib.recursiveUpdate {
              backups = {
                target = "s3://homelab-backup@auto/longhorn";
                s3Endpoint = "https://r2.example.com";
                apps.enable = true;
              };
            } overrides;
          }
        );
      withBackups = backedUp { };
      localBackups = backedUp { longhorn.enable = false; };
      dumpApp = withBackups.nixidyEnv.config.applications.myapp-db-dump;
      dumpJob = lib.findFirst (o: o.kind == "CronJob") null dumpApp.objects;
      sources =
        l:
        map (o: o.metadata.name) (
          lib.filter (
            o: o.kind == "ReplicationSource" && o.metadata.namespace == "myapp"
          ) l.nixidyEnv.config.applications.app-backups.objects
        );
      app = lab.nixidyEnv.config.applications.myapp-db;
      sts = lib.findFirst (o: o.kind == "StatefulSet") null app.objects;
      secret = lib.findFirst (
        s: s.secretName == "myapp-db"
      ) null lab.nixidyEnv.config.nixlab.secrets.declared;
    in
    expect "database" [
      (is (
        sts != null
        && lib.any (o: o.kind == "Service") app.objects
        && lib.any (o: o.kind == "PersistentVolumeClaim") app.objects
      ) "a StatefulSet with its volume and a Service")
      (is
        (
          secret != null
          && secret.keys == [ "password" ]
          && (
            let
              src = lab.nixidyEnv.config.nixlab.secrets.values.myapp_myapp-db_password.source;
            in
            removeAttrs src [ "database" ] == {
              generate = "hex";
              length = 32;
            }
            && lib.hasInfix "ALTER USER app PASSWORD" src.database
          )
        )
        "its password is a generated Secret (nix run .#secrets -- sync), which says how to change it in the database"
      )
      (is (
        !(lab.nixidyEnv.config.applications ? myapp-db-dump)
        && lab.nixidyEnv.config.nixlab.backupVolumes == [ ]
      ) "without backups: no dumps")
      (is (
        dumpJob.metadata.namespace == "myapp"
        && dumpJob.metadata.labels."nixlab/database" == "myapp-db"
        && dumpJob.spec.schedule == "30 1 * * *"
        &&
          (lib.head dumpJob.spec.jobTemplate.spec.template.spec.volumes).persistentVolumeClaim.claimName
          == "myapp-db-dumps"
        && lib.any (
          e: e.name == "PGHOST" && e.value == "myapp-db"
        ) (lib.head dumpJob.spec.jobTemplate.spec.template.spec.containers).env
        && lib.any (
          o: o.kind == "PersistentVolumeClaim" && o.metadata.name == "myapp-db-dumps"
        ) dumpApp.objects
      ) "with backups: a nightly pg_dump (Nextcloud's job) onto its own volume, myapp-db-dumps")
      (is (lib.all (l: lib.elem "myapp-db-dumps" (sources l) && !(lib.elem "myapp-db-data" (sources l))) [
        withBackups
        localBackups
      ]) "per-app backups take its dumps, not its live files (on Longhorn and on local storage)")
      (is (
        app.syncWave < lab.nixidyEnv.config.applications.myapp.syncWave
      ) "it comes before the app using it, both from one file")
      (is (
        !sts.spec.template.spec.automountServiceAccountToken
        && !(lib.head sts.spec.template.spec.containers).securityContext.allowPrivilegeEscalation
      ) "no Kubernetes API token in its pod, and no privilege escalation")
    ];

  # Native apps: the platform's side (route to the node) and the node's.
  native-apps =
    let
      lab = labs.native-apps;
      m = master lab;
      obj =
        app: kind: lib.findFirst (o: o.kind == kind) null lab.nixidyEnv.config.applications.${app}.objects;
      slice = obj "whoami" "EndpointSlice";
      refused =
        changes:
        !(builtins.tryEval
          (mkTestLab (
            lib.recursiveUpdate { overrides.nodes.tmaster.address = "192.168.1.10"; } {
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.app (
                    {
                      name = "x";
                      port = 8080;
                      image = "x";
                      runtime = "native";
                      node = "tmaster";
                    }
                    // changes
                  )
                )
              ];
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "native-apps" [
      (is (
        !(obj "whoami" "Service").spec ? selector
        &&
          lib.head slice.endpoints == {
            addresses = [ "192.168.1.10" ];
            conditions.ready = true;
          }
        && (lib.head slice.ports).port == 8080
      ) "the gateway reaches it at the node's address and port")
      (is (
        (lib.head (lib.head (obj "whoami" "HTTPRoute").spec.rules).backendRefs).name == "whoami"
        && lib.elem "whoami.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.hosts
      ) "it gets a route, a listener and a certificate")
      (is (
        obj "whoami" "Deployment" == null && obj "k8sapp" "Deployment" != null
      ) "native: no pods; Kubernetes: as webApp")
      (is (refused { auth = true; }) "auth = true on a native app is refused, not silently dropped")
      (is
        (
          lib.hasInfix "--ctdir ORIGINAL --ctorigdstport 8080 -j nixlab-native" m.networking.firewall.extraCommands
          && lib.hasInfix "iptables -A nixlab-native -s 192.168.1.10 -j RETURN" m.networking.firewall.extraCommands
          && lib.hasInfix "iptables -A nixlab-native -j DROP" m.networking.firewall.extraCommands
        )
        "a container app's published port is kept to the lab's own machines (Podman forwards it past the input rules)"
      )
      (is
        (
          lib.hasInfix "iptables -A nixos-fw -p tcp -s 192.168.1.10 --dport 3001 -j nixos-fw-accept" m.networking.firewall.extraCommands
          && !lib.hasInfix "--dport 8080 -j nixos-fw-accept" m.networking.firewall.extraCommands
        )
        "a NixOS-module app's port takes the nodes' addresses (the gateway on another node comes masqueraded as it), not the LAN"
      )
      (is (
        m.virtualisation.oci-containers.containers.whoami.image == "docker.io/traefik/whoami:v1.11.0"
        && m.virtualisation.oci-containers.containers.whoami.ports == [ "8080:8080" ]
        &&
          m.virtualisation.oci-containers.containers.whoami.volumes == [ "/var/lib/nixlab/whoami/data:/data" ]
      ) "a container app runs under Podman on its node")
      (is (
        m.virtualisation.oci-containers.containers.whoami.environmentFiles
        == [ m.sops.templates."native-whoami.env".path ]
        && lib.hasInfix "API_KEY=" m.sops.templates."native-whoami.env".content
      ) "its Secrets reach the container (an env file from sops)")
      (is (
        m.virtualisation.oci-containers.containers.whoami.entrypoint == "/whoami"
        &&
          m.virtualisation.oci-containers.containers.whoami.cmd == [
            "--port"
            "8080"
          ]
      ) "its command becomes the container's entrypoint and arguments")
      (is m.services.uptime-kuma.enable "a NixOS-module app runs from its module")
      (is (lib.all
        (d: lib.elem d (map (x: x.directory or x) m.environment.persistence."/persist".directories))
        [
          "/var/lib/nixlab/whoami/data"
          "/var/lib/private/uptime-kuma"
        ]
      ) "its data is kept across reboots (DynamicUser services: /var/lib/private)")
      (is (
        m.sops.secrets.native-whoami-API_KEY.key == "stringData/api-key"
        && lib.hasSuffix "myapp/myapp-credentials.yaml" (
          toString m.sops.secrets.native-whoami-API_KEY.sopsFile
        )
      ) "its Secret comes from the same secrets/k8s file")
      (is (
        m.services.restic.backups.nixlab-whoami.repository
        == "s3:https://r2.example.com/homelab-backup/longhorn/volsync/myapp-whoami"
        && m.services.restic.backups.nixlab-kuma.paths == [ "/var/lib/private/uptime-kuma" ]
      ) "backed up to the same S3 target as Kubernetes apps' volumes, one repository per app")
      (is (
        lib.elem "--keep-within 7d" m.services.restic.backups.nixlab-whoami.pruneOpts
        && lib.elem "--keep-daily 7" m.services.restic.backups.nixlab-whoami.pruneOpts
      ) "its backups are kept as retain says, within included")
      (is (
        m.services.restic.backups.nixlab-whoami.timerConfig.OnCalendar == "*-*-* 2:15:00 UTC"
      ) "on backups.apps.schedule, in UTC as on Kubernetes")
      (is (
        lib.hasInfix "podman-whoami.service" m.services.restic.backups.nixlab-whoami.backupPrepareCommand
        && lib.hasInfix "systemctl stop" m.services.restic.backups.nixlab-whoami.backupPrepareCommand
        && lib.hasInfix "uptime-kuma.service" m.services.restic.backups.nixlab-kuma.backupPrepareCommand
        && lib.hasInfix "systemctl start" m.services.restic.backups.nixlab-kuma.backupCleanupCommand
      ) "the app stops while it's backed up (its files at rest), and starts again after")
      (is (
        let
          c = (import ../lib { inherit lib; }).cron.toCalendar "test";
          refused = cron: !(builtins.tryEval (c cron)).success;
        in
        c "15 2 * * *" == "*-*-* 2:15:00 UTC"
        && c "0 3 * * 0" == "Sun *-*-* 3:0:00 UTC"
        && c "30 1 * * 1-5" == "Mon..Fri *-*-* 1:30:00 UTC"
        && c "0 */6 * * *" == "*-*-* 0/6:0:00 UTC"
        && c "*/15 * * * *" == "*-*-* *:0/15:00 UTC"
        && c "0 1,13 * * *" == "*-*-* 1,13:0:00 UTC"
        && refused "0 2 1 * *"
        && refused "@daily"
        && refused "0 2-4 * * *"
      ) "a backup cron becomes a systemd calendar, or is refused (not silently daily)")
      (is (
        (import ../lib/build/apps-data.nix {
          inherit lib pkgs;
          inherit (lab.nixidyEnv) config;
        }).native.kuma.nativeDirs."/var/lib/uptime-kuma" == "/var/lib/private/uptime-kuma"
      ) "move-app knows where a DynamicUser app's state is kept on its node (as the node persists it)")
      (is (
        !((master labs.default).virtualisation.oci-containers.containers ? whoami)
      ) "nothing native without native apps")
      (is (
        lib.hasInfix "uptime-kuma.service" (master labs.native-apps-monitored)
        .systemd.services.nixlab-native-apps-metrics.script
        && lib.hasInfix "podman-whoami.service" (master labs.native-apps-monitored)
        .systemd.services.nixlab-native-apps-metrics.script
      ) "monitored: its unit's state goes to node-exporter")
      (is (refused { node = "nope"; }) "an unknown node is refused")
      (is (refused { runtime = "nativ"; }) "an unknown runtime is refused")
    ];

  # Natively, webApp's settings carry over or are refused by name, never
  # dropped: resources, runAsUser, hostAliases, args as Podman options,
  # responseHeaders on the gateway (Kubernetes' and Caddy).
  native-settings =
    let
      app =
        extra:
        { nixlab, ... }:
        nixlab.app (
          {
            name = "web";
            port = 8080;
            image = "docker.io/traefik/whoami:v1.11.0";
            state."/data" = "1Gi";
            runtime = "native";
            node = "tmaster";
            resources = {
              limits = {
                memory = "512Mi";
                cpu = "500m";
              };
              requests.memory = "64Mi";
            };
            runAsUser = 1000;
            hostAliases = [
              {
                ip = "10.0.0.1";
                hostnames = [ "db.lan" ];
              }
            ];
            args = [
              "--port"
              "8080"
            ];
            responseHeaders."X-Frame-Options" = "DENY";
          }
          // extra
        );
      lab = mkTestLab {
        overrides.nodes.tmaster.address = "192.168.1.10";
        extraAppModules = [ (app { }) ];
      };
      c = (master lab).virtualisation.oci-containers.containers.web;
      route = object lab "web" "HTTPRoute" "web";
      noKube = mkTestLab {
        overrides = {
          kubernetes.enable = false;
          nodes.tmaster.address = "192.168.1.10";
        };
        extraAppModules = [ (app { }) ];
      };
      vhost = (master noKube).services.caddy.virtualHosts."web.yourdomain.example.com".extraConfig;
      inherit
        (import ../lib/apps {
          inherit lib;
          userVars = baseVars;
        })
        nativeSettings
        ;
      errorsOf =
        args: container:
        (nativeSettings {
          who = "nixlab.app x";
          inherit args container;
          own = [ "name" ];
        }).errors;
      refused =
        changes:
        !(builtins.tryEval
          (mkTestLab {
            overrides.nodes.tmaster.address = "192.168.1.10";
            extraAppModules = [ (app changes) ];
          }).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "native-settings" [
      (is (lib.all (o: lib.elem o c.extraOptions) [
        "--memory=536870912"
        "--memory-reservation=67108864"
        "--cpus=0.500"
        "--user=1000:1000"
        "--add-host=db.lan:10.0.0.1"
      ]) "resources, runAsUser and hostAliases become Podman options: ${builtins.toJSON c.extraOptions}")
      (is (
        c.cmd == [
          "--port"
          "8080"
        ]
      ) "args reach the container (the image's entrypoint stays)")
      (is (lib.elem "d /var/lib/nixlab/web/data 0750 1000 1000 -" (master lab).systemd.tmpfiles.rules) "with runAsUser, its data is its user's")
      (is (lib.elem {
        type = "ResponseHeaderModifier";
        responseHeaderModifier.set = [
          {
            name = "X-Frame-Options";
            value = "DENY";
          }
        ];
      } (lib.head route.spec.rules).filters) "responseHeaders: on its route, as a webApp's")
      (is (lib.hasInfix ''X-Frame-Options "DENY"'' vhost) "responseHeaders without Kubernetes: Caddy sets them")
      (is (
        lib.any (lib.hasInfix "vpnEgress isn't available natively") (
          errorsOf {
            vpnEgress.provider = "mullvad";
          } true
        )
        && lib.any (lib.hasInfix "nixlab.app x (runtime = \"native\"): tpyo: unknown setting") (
          errorsOf {
            tpyo = 1;
          } true
        )
        && lib.any (lib.hasInfix "resources is for a container") (
          errorsOf {
            resources.limits.memory = "1Gi";
          } false
        )
        &&
          errorsOf {
            replicas = 1;
            serviceAccountToken = false;
            responseHeaders.A = "b";
          } true == [ ]
      ) "the error names the app and the setting (and what to do instead)")
      (is (refused {
        vpnEgress.provider = "mullvad";
      }) "vpnEgress is refused natively (its traffic would go out directly)")
      (is (refused { sidecars = [ { name = "x"; } ]; }) "sidecars are refused natively")
      (is (refused { replicas = 2; }) "replicas other than 1 are refused natively")
      (is (refused { tpyo = 1; }) "a typo is refused natively, as on Kubernetes")
      (is (refused {
        image = null;
        nixos.services.uptime-kuma.enable = true;
      }) "container settings with a NixOS module are refused (set them in the module)")
      (is (refused { resources.limits.memory = "1.5Gi"; }) "a quantity Podman can't take is refused")
    ];
  native-settings-caddy =
    pkgs.runCommand "native-settings-caddy" { nativeBuildInputs = [ pkgs.caddy ]; }
      ''
        export HOME=$TMPDIR
        caddy adapt --config ${pkgs.writeText "Caddyfile" "web.yourdomain.example.com {\n${
          (master (mkTestLab {
            overrides = {
              kubernetes.enable = false;
              nodes.tmaster.address = "192.168.1.10";
            };
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.app {
                  name = "web";
                  port = 8080;
                  image = "x";
                  runtime = "native";
                  node = "tmaster";
                  responseHeaders."X-Frame-Options" = "DENY";
                }
              )
            ];
          })).services.caddy.virtualHosts."web.yourdomain.example.com".extraConfig
        }\n}\n"} --adapter caddyfile > adapted.json
        grep -q '"X-Frame-Options":\["DENY"\]' adapted.json || { cat adapted.json; exit 1; }
        grep -q '"deferred":true' adapted.json || { echo "not deferred: the app's own header would win"; exit 1; }
        touch $out
      '';

  # A NixOS-module app's env and secretEnv reach its systemd service.
  native-module-env =
    let
      lab = mkTestLab {
        overrides.nodes.tmaster.address = "192.168.1.10";
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.app {
              name = "kuma";
              port = 3001;
              state."/var/lib/uptime-kuma" = "1Gi";
              nixos.services.uptime-kuma.enable = true;
              env.NIXLAB_TEST = "yes";
              secretEnv.API_KEY = {
                secret = "myapp-credentials";
                key = "api-key";
              };
              runtime = "native";
              node = "tmaster";
            }
          )
        ];
      };
      m = master lab;
      svc = m.systemd.services.uptime-kuma;
    in
    expect "native-module-env" [
      (is (svc.environment.NIXLAB_TEST == "yes") "env: on the app's service (the one with its state)")
      (is (
        lib.elem m.sops.templates."native-kuma.env".path (lib.toList svc.serviceConfig.EnvironmentFile)
        && lib.hasInfix "API_KEY=" m.sops.templates."native-kuma.env".content
      ) "secretEnv: its sops env file, on the same service")
      (is (
        let
          bad = mkTestLab {
            overrides.nodes.tmaster.address = "192.168.1.10";
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.app {
                  name = "other";
                  port = 3001;
                  nixos.services.uptime-kuma.enable = true;
                  env.X = "y";
                  runtime = "native";
                  node = "tmaster";
                }
              )
            ];
          };
        in
        !(builtins.tryEval (master bad).system.build.toplevel.drvPath).success
      ) "when its service can't be told (no service named like the app, no state), env is refused")
    ];

  # Continuous deploys: comin instead of the nightly upgrade.
  continuous =
    let
      m = master labs.continuous;
      remote = lib.head m.services.comin.remotes;
      dirs = map (d: d.directory or d) m.environment.persistence."/persist".directories;
    in
    expect "continuous" [
      (is (m.services.comin.enable && !m.system.autoUpgrade.enable) "comin replaces the nightly upgrade")
      (is (
        remote.url == baseVars.gitRepository
        && remote.branches.main.name == "main"
        && remote.poller.period == 30
      ) "it follows main of gitRepository, every pollSeconds")
      (is (m.services.comin.hostname == "tmaster") "each node deploys its own configuration")
      (is (lib.all (d: lib.elem d dirs) [
        "/var/lib/comin"
        "/var/lib/nixlab"
        "/var/lib/nixlab-metrics"
      ]) "what it deployed is kept across reboots")
      (is (lib.hasInfix "nixlab_upgrade_success" (builtins.readFile m.services.comin.postDeploymentCommand)) "each deploy's result feeds NixlabUpgradeFailed")
      (is (
        let
          built = builtins.readFile m.services.comin.postBuildCommand;
        in
        lib.hasInfix ''[ "$COMIN_STATUS" = failed ] || exit 0'' built
        && lib.hasInfix "nixlab_upgrade_success" built
        && (master labs.default).services.comin.postBuildCommand == null
      ) "a commit that fails to build feeds NixlabUpgradeFailed too")
      (is (
        m.services.comin.deployConfirmer.mode == "without"
        && (
          labs.continuous.nixosConfigurations.tworker.config.services.comin.deployConfirmer == {
            mode = "auto";
            autoconfirm_duration = 60;
          }
        )
      ) "staggered: the master deploys at once, the worker a minute later")
      (is (
        !(master labs.default).services.comin.enable && (master labs.default).system.autoUpgrade.enable
      ) "nightly stays the default")
    ];

  # The app catalog (catalog/): an app on with one line in vars.nix.
  catalog =
    let
      lab = labs.catalog;
      m = master lab;
      native = lab.nixidyEnv.config.nixlab.nativeApps;
      entries = import ../catalog { inherit lib; };
      # Forgejo with its mirrors as given.
      forgejo =
        apps:
        master (
          mkTestLab (
            lib.recursiveUpdate variants.catalog {
              overrides.apps.forgejo = {
                enable = true;
              }
              // apps;
            }
          )
        );
      forgejoDefault = forgejo { };
      forgejoTwo = forgejo {
        mirrors = [
          "https://github.com/thatbagu/nixlab"
          "https://codeberg.org/forgejo/forgejo.git"
        ];
      };
      forgejoNone = forgejo { mirrors = [ ]; };
      refused =
        changes:
        !(builtins.tryEval
          (mkTestLab (lib.recursiveUpdate variants.catalog { overrides = changes; }))
          .nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "catalog" [
      (is (
        lib.attrNames native == [
          "jellyfin"
          "uptime-kuma"
          "vaultwarden"
        ]
        && lib.all (a: a.node == "tmaster") (lib.attrValues native)
      ) "the apps turned on run natively, on the first master by default")
      (is (
        m.services.jellyfin.enable && m.services.vaultwarden.enable && m.services.uptime-kuma.enable
      ) "each through its NixOS module")
      (is
        (
          m.services.uptime-kuma.settings.HOST == "0.0.0.0"
          && m.services.vaultwarden.config.ROCKET_ADDRESS == "0.0.0.0"
        )
        "the catalog's values win over the NixOS modules' own defaults (here: listening beyond localhost)"
      )
      (is (
        m.services.caddy.virtualHosts ? "jellyfin.home.arpa"
        && m.services.caddy.virtualHosts ? "kuma.home.arpa"
      ) "at <name>.<domain> through the gateway, or the host you give")
      (is (
        !m.services.vaultwarden.config.SIGNUPS_ALLOWED
        && m.services.vaultwarden.config.DOMAIN == "https://vaultwarden.home.arpa"
      ) "an app's own settings reach it")
      (is (lib.elem "/var/lib/jellyfin" (
        map (d: d.directory or d) m.environment.persistence."/persist".directories
      )) "its data is kept across reboots")
      (is (
        lab.nixidyEnv.config.nixlab.healthchecks.vaultwarden == "/alive"
      ) "its health path goes to the status page")
      (is (refused { apps.nope.enable = true; }) "an app the catalog doesn't have is refused")
      (is (
        !(entries.vaultwarden.native.nixos { host = "v.example.com"; })
        .services.vaultwarden.config.SIGNUPS_ALLOWED
        && (master (
          mkTestLab (lib.recursiveUpdate variants.catalog { overrides.apps.vaultwarden.signups = true; })
        )).services.vaultwarden.config.SIGNUPS_ALLOWED
      ) "Vaultwarden: no sign-ups unless asked (signups = true)")
      (is (refused {
        apps.vaultwarden.singups = true;
      }) "a misspelled app setting is refused, not ignored")
      (is (
        (import ../modules/k8s/catalog.nix {
          inherit lib;
          userVars.apps.vaultwarden = {
            enable = true;
            singups = true;
          };
        }).unknownSettings == [
          "apps.vaultwarden.singups: unknown setting (known: auth, enable, exposure, host, nixos, node, runtime, signups)"
        ]
      ) "an unknown app setting is named, with the known ones")
      (is (
        (import ../modules/k8s/catalog.nix {
          inherit lib;
          userVars.apps = lib.mapAttrs (
            _: e:
            {
              enable = true;
              host = null;
              node = null;
              runtime = null;
              nixos = { };
              auth = false;
            }
            // lib.mapAttrs (_: _: null) (e.meta.settings or { })
          ) entries;
        }).unknownSettings == [ ]
      ) "every catalog app's typed and documented settings are accepted")
      (is (
        let
          lanOnly = "@outside not remote_ip 192.168.1.0/24 10.0.100.0/24 127.0.0.1/8 ::1";
          c = master (
            mkTestLab (lib.recursiveUpdate variants.catalog { overrides.apps.jellyfin.exposure = "public"; })
          );
        in
        lib.hasInfix lanOnly m.services.caddy.virtualHosts."kuma.home.arpa".extraConfig
        && lib.hasInfix lanOnly m.services.caddy.virtualHosts."jellyfin.home.arpa".extraConfig
        && !(lib.hasInfix "remote_ip" c.services.caddy.virtualHosts."jellyfin.home.arpa".extraConfig)
      ) "natively: the entry's exposure (lan) and apps.<name>.exposure reach Caddy")
      (is (refused { apps.jellyfin.exposure = "vpn"; }) "exposure = \"vpn\" is refused (a later release)")
      (is (
        let
          c = master (
            mkTestLab (
              lib.recursiveUpdate variants.catalog {
                overrides.apps.vaultwarden.nixos.services.vaultwarden.config = {
                  SMTP_HOST = "smtp.example.com";
                  SIGNUPS_ALLOWED = true;
                };
              }
            )
          );
        in
        c.services.vaultwarden.config.SMTP_HOST == "smtp.example.com"
        && c.services.vaultwarden.config.SIGNUPS_ALLOWED
        && c.services.vaultwarden.config.ROCKET_PORT == 8222
      ) "apps.<name>.nixos reaches the app's service, and wins over the catalog's values (the rest stay)")
      # Forgejo: no mirrors by default, as many as listed, none
      # with [ ]; its own module (native.extra) comes in with the settings.
      (is (!(forgejoDefault.systemd.services ? forgejo-mirrors)) "Forgejo: no mirrors by default")
      (is (
        forgejoTwo.systemd.timers.forgejo-mirrors.timerConfig.OnUnitActiveSec == "1h"
      ) "Forgejo: the mirrors are checked hourly")
      (is (lib.hasInfix "codeberg.org/forgejo/forgejo.git" forgejoTwo.systemd.services.forgejo-mirrors.script) "Forgejo: the mirrors you list")
      (is (!(forgejoNone.systemd.services ? forgejo-mirrors)) "Forgejo: no mirrors with [ ]")
      (is forgejoDefault.services.forgejo.settings.service.DISABLE_REGISTRATION "Forgejo: no sign-ups unless asked")
      (is (lib.hasPrefix "https://forgejo." forgejoDefault.services.forgejo.settings.server.ROOT_URL) "Forgejo: its URL is https://forgejo.<domain>/")
      (is
        (lib.all (
          e:
          lib.all (k: e.meta ? ${k}) [
            "category"
            "description"
            "homepage"
            "health"
          ]
          && (
            e ? native
            && lib.all (k: e.native ? ${k}) [
              "port"
              "state"
              "nixos"
            ]
            || e ? module && e.meta.runtimes == [ "kubernetes" ]
          )
        ) (lib.attrValues entries))
        "every catalog entry says what it is and how to check it: a complete NixOS form, or a module that says it's Kubernetes only"
      )
      (is (lib.all (
        e: !(e ? native) || lib.elem "kubernetes" ((import ../lib { inherit lib; }).catalog.runtimesOf e)
      ) (lib.attrValues entries)) "every app with a NixOS form runs both ways, from that one form")
      (is (refused {
        apps.jellyfin.runtime = "kubernetes";
      }) "Kubernetes asked for in a lab without k3s is refused")
      # Where an app runs (lib/catalog.nix runtimeFor), for every kind of app.
      (is
        (
          let
            r = (import ../lib { inherit lib; }).catalog.runtimeFor;
          in
          r {
            can = [
              "native"
              "kubernetes"
            ];
            kube = true;
          } == "kubernetes"
          &&
            r {
              can = [
                "native"
                "kubernetes"
              ];
              kube = false;
            } == "native"
          &&
            r {
              can = [ "native" ];
              kube = true;
            } == "native"
          &&
            r {
              can = [ "kubernetes" ];
              kube = false;
            } == "kubernetes"
          &&
            r {
              can = [
                "native"
                "kubernetes"
              ];
              kube = true;
              asked = "native";
            } == "native"
        )
        "with k3s an app runs on Kubernetes when it can, else natively (no setting needed); without k3s natively; asked, as asked"
      )
      (is
        (
          (import ../modules/k8s/catalog.nix {
            inherit lib;
            userVars.apps = {
              signal-proxy = {
                enable = true;
                host = "proxy.example.org";
              };
              telegram-proxy = {
                enable = true;
                node = "tmaster";
                auth = true;
              };
            };
          }).formErrors == [
            "apps.signal-proxy.host: signal-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
            "apps.telegram-proxy.node: telegram-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
            "apps.telegram-proxy.auth: telegram-proxy is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
          ]
          &&
            (import ../modules/k8s/catalog.nix {
              inherit lib;
              userVars.apps.signal-proxy.enable = true;
            }).formErrors == [ ]
        )
        "the proxies' host, node and auth are refused, not silently ignored (the platform places and routes them)"
      )
    ];

  # The shared library (lib/): pure functions, on made-up settings.
  shared-lib =
    let
      n = (import ../lib { inherit lib; }).nodes;
      p = (import ../lib { inherit lib; }).priorities;
      o = (import ../lib { inherit lib; }).oci;
      vars = {
        nodes = {
          b = {
            hostname = "beta";
            master = true;
            address = "192.168.1.2";
          };
          a = {
            hostname = "alpha";
            master = true;
          };
          c = {
            hostname = "gamma";
            master = true;
            clusterInit = true;
          };
          w = {
            hostname = "worker";
            master = false;
            address = "192.168.1.9";
          };
        };
      };
    in
    expect "shared-lib" [
      (is (
        map (x: x.hostname) (n.masters vars) == [
          "alpha"
          "beta"
          "gamma"
        ]
      ) "nodes.masters: the masters, by hostname")
      (is (
        (n.firstMaster vars).hostname == "alpha" && n.firstMaster { nodes = { }; } == null
      ) "nodes.firstMaster: the first by hostname, or null")
      (is (
        (n.primaryMaster vars).hostname == "gamma"
        && (n.primaryMaster { nodes = { inherit (vars.nodes) a b; }; }).hostname == "alpha"
      ) "nodes.primaryMaster: the clusterInit one, else the first by hostname")
      (is (
        (n.byRef vars "b").hostname == "beta"
        && (n.byRef vars "beta").hostname == "beta"
        && n.byRef vars "nope" == null
        && n.byRef vars null == null
      ) "nodes.byRef: by key or hostname, null if none")
      (is (
        n.sshAddress vars.nodes.b == "192.168.1.2" && n.sshAddress vars.nodes.a == "alpha.local"
      ) "nodes.sshAddress: the address, else mDNS")
      (is (
        n.addressFrom "beta" vars.nodes.b == "127.0.0.1"
        && n.addressFrom "alpha" vars.nodes.w == "192.168.1.9"
        && n.addressFrom "beta" vars.nodes.a == "alpha"
      ) "nodes.addressFrom: itself on localhost, another at its address, else its hostname")
      (is (
        let
          d = p.deepDefault {
            a.b = 1;
            c = [ 2 ];
          };
        in
        d.a.b._type == "override" && d.a.b.priority == 900 && d.c.priority == 900
      ) "priorities.deepDefault: each value at 900 (lists as a whole)")
      (is ((p.deepForce { x = "y"; }).x.priority == 50) "priorities.deepForce: each value at 50")
      (is (
        map o.seconds [
          "5m"
          "1h 30min"
          "300"
          "1h30m"
        ] == [
          300
          5400
          300
          null
        ]
      ) "oci.seconds: systemd time spans, null when not understood")
      (is (
        map o.calendar [
          "hourly"
          "*:0/15"
          "*-*-* *:00/10:00"
          "Mon 04:00"
        ] == [
          3600
          900
          600
          null
        ]
      ) "oci.calendar: the intervals services use, null otherwise")
      # A NixOS app's service graph: Nextcloud's (a database, its setup, a
      # setup after it, a timer, three users).
      (is
        (
          let
            g = o.graph {
              inherit pkgs;
              stateVersion = "26.05";
              nixos =
                { pkgs, ... }:
                {
                  services.nextcloud = {
                    enable = true;
                    package = pkgs.nextcloud32;
                    hostName = "nc.example.org";
                    config = {
                      adminpassFile = "/run/secrets/adminpass";
                      dbtype = "pgsql";
                    };
                    database.createLocally = true;
                    configureRedis = true;
                  };
                };
            };
            names = map (u: u.name) g.units;
            index = n: lib.lists.findFirstIndex (x: x == n) null names;
            before = a: b: index a < index b;
            cron = lib.findFirst (u: u.name == "nextcloud-cron") null g.units;
          in
          g.problems == [ ]
          && before "postgresql" "postgresql-setup"
          && before "postgresql-setup" "nextcloud-setup"
          && before "nextcloud-setup" "phpfpm-nextcloud"
          && cron.kind == "timer"
          && cron.timer.every == 300
          && lib.all (u: g.users ? ${u}) [
            "nextcloud"
            "nginx"
            "postgres"
          ]
          && lib.elem "nginx" g.groups.nextcloud.members
        )
        "oci.graph: every unit the app starts, after what it's ordered after (a target's members too), its timers, its users"
      )
    ];

  # Every catalog app that claims Kubernetes translates into a container
  # (lib/oci.nix): checked here, so the render never has to evaluate it.
  catalog-translates =
    let
      nixlabLib = import ../lib { inherit lib; };
      c = nixlabLib.catalog;
      claims = lib.filterAttrs (_: e: lib.elem "kubernetes" (c.runtimesOf e) && e ? native) c.entries;
      translated = lib.mapAttrs (
        name: _:
        c.translate {
          inherit pkgs name;
          stateVersion = "26.05";
          nixos = c.nixosOf name {
            host = "${name}.example.org";
            node = null;
            runtime = "kubernetes";
          };
        }
      ) claims;
      bad = lib.filterAttrs (_: p: p != [ ]) (lib.mapAttrs (_: t: t.problems) translated);
      # Settings of the apps' units that the container doesn't apply and the
      # catalog page doesn't list (what changes on Kubernetes).
      documented = lib.concatMap (g: g.keys) nixlabLib.oci.notEnforced;
      undocumented = lib.filterAttrs (_: v: v != { }) (
        lib.mapAttrs (
          _: t:
          lib.filterAttrs (_: ks: ks != [ ]) (
            lib.mapAttrs (_: lib.subtractLists documented) t.graph.unenforced
          )
        ) translated
      );
    in
    expect "catalog-translates" [
      (is (
        bad == { }
      ) "every app that claims Kubernetes translates (or it says native only): ${builtins.toJSON bad}")
      (is (undocumented == { })
        "every unit setting the container doesn't apply is on the catalog page: ${builtins.toJSON undocumented}"
      )
    ];

  # A catalog image's unit takes its state directory over, contents
  # included, when another owner left it (data move-app copied from a
  # node), and leaves it alone when it's already its own.
  oci-state-owner =
    let
      t = (import ../lib { inherit lib; }).oci.translate {
        inherit pkgs;
        name = "hello";
        stateVersion = "26.05";
        nixos = {
          systemd.services.hello = {
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              DynamicUser = true;
              StateDirectory = "hello";
              ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
            };
          };
        };
      };
    in
    pkgs.runCommand "oci-state-owner" { } ''
      scripts=$(grep -oE '/nix/store/[a-z0-9]{32}-hello-[^ "'"'"']*' ${t.entrypoint} | sort -u)
      grep -lE 'stat -c %U:%G .?/var/lib/hello' $scripts | xargs grep -c 'chown -R' >/dev/null \
        || { echo "no recursive chown of /var/lib/hello when its owner differs in: $scripts"; exit 1; }
      touch $out
    '';

  # The translator: Environment= values with quoted spaces, systemctl show
  # answering the properties asked, and each unit's settings the container
  # doesn't apply.
  oci-translator =
    let
      inherit (import ../lib { inherit lib; }) oci;
      t = oci.translate {
        inherit pkgs;
        name = "envy";
        stateVersion = "26.05";
        nixos = {
          systemd.services.envy = {
            wantedBy = [ "multi-user.target" ];
            unitConfig.ConditionPathExists = "/etc/envy";
            serviceConfig = {
              ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
              Environment = [
                "\"A=b c\" D=e"
                "F='g h' I=j\\ k"
              ];
              ProtectSystem = "strict";
              NoNewPrivileges = true;
            };
          };
        };
      };
    in
    assert lib.assertMsg (
      oci.envWords "\"A=b c\" D=e 'F=g \"h\"'" == [
        "A=b c"
        "D=e"
        "F=g \"h\""
      ]
    ) "envWords splits as systemd does";
    assert lib.assertMsg (
      lib.sort (a: b: a < b) t.graph.unenforced.envy == [
        "Condition*"
        "NoNewPrivileges"
        "ProtectSystem"
      ]
    ) "the unit's unapplied settings are listed: ${builtins.toJSON t.graph.unenforced}";
    pkgs.runCommand "oci-translator" { } ''
      script=$(grep -oE '/nix/store/[a-z0-9]{32}-envy-envy' ${t.entrypoint} | head -1)
      for e in "export 'A=b c'" "export 'D=e'" "export 'F=g h'" "export 'I=j k'"; do
        grep -qF "$e" $script || { echo "missing: $e in $script"; cat $script; exit 1; }
      done
      export NIXLAB_RUN=$PWD/run; mkdir run
      sc=${t.systemctl}/bin/systemctl
      sleep 100 & pid=$!
      echo $pid > run/app.active; echo done > run/setup.active; touch run/broken.failed
      check() { [ "$1" = "$2" ] || { echo "expected '$2', got '$1'"; exit 1; }; }
      check "$($sc show -p MainPID --value app.service)" "$pid"
      check "$($sc show app --property=ActiveState)" "ActiveState=active"
      check "$($sc show -p SubState,MainPID setup)" "$(printf 'SubState=exited\nMainPID=0')"
      check "$($sc show -P Result broken)" "exit-code"
      check "$($sc show -p ActiveState --value broken)" "failed"
      check "$($sc show -p ActiveState --value gone)" "inactive"
      $sc is-active -q app || { echo "app should be active"; exit 1; }
      kill $pid
      touch $out
    '';

  # Every Nix file is in nixfmt's style (`nix fmt` formats them).
  formatting = pkgs.runCommand "formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
    cd ${lib.cleanSource ../.}
    find . -name '*.nix' -print0 | xargs -0 nixfmt --check
    touch $out
  '';

  # nixlab's own tools (library = true: update, ...) accept nixlab's own
  # tree as the repository's root (Renovate's fixup runs `nix run
  # .#update`; after system/ moved, they refused it).
  tool-library-root = testLib.mkSandboxTest {
    name = "library-root";
    runtimeInputs = [
      (mkTools {
        vars = import ../template/vars.nix;
        mode = "library";
      }).update
      pkgs.gnugrep
    ];
    setup = "cp -r ${lib.cleanSource ../.} repo && chmod -R u+w repo && cd repo";
    steps = [
      {
        desc = "update runs in nixlab's repository";
        succeed = "out=$(nixlab-update list 2>&1 || true); [ \"$(grep -c 'Run this from the root' <<<\"$out\")\" = 0 ]";
      }
    ];
  };

  # nixlab status lists the catalog's apps and where each runs (before any
  # SSH: here it fails, on purpose).
  tool-status-catalog = testLib.mkSandboxTest {
    name = "status-catalog";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars variants.catalog-k8s.overrides; }).status
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "each catalog app, how it runs, and where";
        succeed = "NIXLAB_SSH=false nixlab-status > out 2>&1 || true; grep -qE '^jellyfin +kubernetes ' out && grep -qE '^uptime-kuma +native on tmaster ' out && grep -q 'vaultwarden.yourdomain.example.com' out";
      }
    ];
  };

  # The catalog in a lab with k3s: on Kubernetes by default.
  catalog-k8s =
    let
      lab = labs.catalog-k8s;
      obj =
        app: kind:
        lib.findFirst (o: o.kind == kind) null (lab.nixidyEnv.config.applications.${app}.objects or [ ]);
      container = app: lib.head (obj app "Deployment").spec.template.spec.containers;
      native = lab.nixidyEnv.config.nixlab.nativeApps;
    in
    expect "catalog-k8s" [
      (is
        (
          lib.hasPrefix "docker.io/nixlab-catalog/jellyfin:" (container "jellyfin").image
          && !(native ? jellyfin)
          && lib.any (m: m.mountPath == "/var/lib/jellyfin") (container "jellyfin").volumeMounts
        )
        "with k3s, an app runs on Kubernetes by default: its NixOS service as an image, its data at the same path as natively"
      )
      (is (lib.any (i: (i.name or "") == "jellyfin.tar.gz")
        (master lab).services.k3s.images
      ) "the nodes carry its image, for k3s to import")
      (is (
        let
          tag =
            l:
            lib.last (
              lib.splitString ":"
                (lib.head
                  (lib.findFirst (o: o.kind == "Deployment") null l.nixidyEnv.config.applications.vaultwarden.objects)
                  .spec.template.spec.containers
                ).image
            );
          other = mkTestLab (
            lib.recursiveUpdate variants.catalog-k8s {
              overrides.apps.vaultwarden.nixos.services.vaultwarden.config.SMTP_HOST = "other.example.com";
            }
          );
        in
        tag lab != tag other
      ) "apps.<name>.nixos changes the image (its tag), as it changes the native service")
      (is (
        native ? uptime-kuma
        && native.uptime-kuma.node == "tmaster"
        && obj "uptime-kuma" "Deployment" == null
      ) "runtime = \"native\" runs one natively, in a lab with k3s")
      (is (
        (obj "jellyfin" "HTTPRoute").metadata.annotations."nixlab.dev/exposure" == "lan"
        && obj "jellyfin" "Middleware" != null
        && native.uptime-kuma.exposure == "lan"
      ) "exposure: the entry's default applies (jellyfin, uptime-kuma: lan)")
      (is (
        let
          other = mkTestLab (
            lib.recursiveUpdate variants.catalog-k8s { overrides.apps.vaultwarden.exposure = "public"; }
          );
          of =
            l: kind: lib.findFirst (o: o.kind == kind) null l.nixidyEnv.config.applications.vaultwarden.objects;
        in
        (of other "HTTPRoute").metadata.annotations."nixlab.dev/exposure" == "public"
        && of other "Middleware" == null
        &&
          (lib.head (of other "Deployment").spec.template.spec.containers).image == (container "vaultwarden")
          .image
      ) "exposure: apps.<name>.exposure reaches the route (and doesn't change the image)")
      (is
        (lib.all
          (
            changes:
            !(builtins.tryEval
              (mkTestLab (lib.recursiveUpdate variants.catalog-k8s { overrides.apps = changes; }))
              .nixidyEnv.environmentPackage.drvPath
            ).success
          )
          [
            { jellyfin.exposure = "vpn"; }
            {
              signal-proxy = {
                enable = true;
                exposure = "lan";
              };
            }
          ]
        )
        "exposure: \"vpn\" is refused (a later release), and so is an exposure for the proxies (public by nature)"
      )
    ];

  # Your changes to nixlab's own apps and nodes (vars.nix overrides).
  overrides =
    let
      lab = mkTestLab {
        overrides.overrides = {
          traefik.values.deployment.replicas = 2;
          nextcloud.values.nextcloud = {
            username = "boss";
            mail.enabled = true;
          };
          nixos.time.timeZone = "Asia/Almaty";
        };
      };
      full = mkTestLab {
        overrides = {
          monitoring = {
            enable = true;
            flavor = "full";
          };
          overrides.monitoring.releases.kube-prometheus-stack.prometheus.prometheusSpec.retention = "90d";
        };
      };
      values =
        lab: app: rel:
        lab.nixidyEnv.config.applications.${app}.helm.releases.${rel}.values;
      refused =
        o:
        !(builtins.tryEval (mkTestLab { overrides.overrides = o; }).nixidyEnv.environmentPackage.drvPath)
        .success;
      messages =
        o:
        map (a: a.message) (
          lib.filter (a: !a.assertion)
            (mkTestLab { overrides.overrides = o; }).nixidyEnv.config.nixidy.assertions
        );
    in
    expect "overrides" [
      (is (lib.any (lib.hasPrefix "vars.nix overrides.traefk: there's no app traefk (the apps: ")
        (messages {
          traefk.values.x = 1;
        })
      ) "a misspelled app gets nixlab's message, with the app names")
      (is (
        (values lab "traefik" "traefik").deployment.replicas == 2
        && (values labs.default "traefik" "traefik").deployment.replicas == 1
      ) "an app's Helm value, over nixlab's")
      (is (
        (values lab "nextcloud" "nextcloud").nextcloud.username == "boss"
        && (values lab "nextcloud" "nextcloud").nextcloud.mail.enabled
        && (values lab "nextcloud" "nextcloud").nextcloud.host == "nextcloud.yourdomain.example.com"
      ) "a value nixlab sets is replaced, a new one added, the rest stay")
      (is (
        (values full "monitoring" "kube-prometheus-stack").prometheus.prometheusSpec.retention == "90d"
      ) "a release not named like its app (releases.<release>)")
      (is (
        (master lab).time.timeZone == "Asia/Almaty"
      ) "overrides.nixos reaches the nodes, over nixlab's")
      (is (refused { traefk.values.x = 1; }) "a misspelled app is refused, not made")
      (is (refused { monitoring.values.x = 1; }) "a release the app doesn't have is refused")
    ];

  # A native app's data on the NAS: mounted on its node, served by the NAS.
  native-nas =
    let
      lab = labs.native-nas;
      m = master lab;
      w = lab.nixosConfigurations.tworker.config;
      refused =
        changes:
        !(builtins.tryEval
          (mkTestLab (lib.recursiveUpdate variants.native-nas { overrides = changes; }))
          .nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "native-nas" [
      (is (lib.any (
        mt:
        mt.where == "/var/lib/nixlab/notes/data"
        && mt.what == "192.168.1.10:/tank/apps/notes/data"
        && mt.type == "nfs"
      ) w.systemd.mounts) "on its node, the data is an NFS mount from the NAS")
      (is (
        w.systemd.services.podman-notes.unitConfig.RequiresMountsFor == [ "/var/lib/nixlab/notes/data" ]
      ) "the app starts once its data is mounted")
      (is (
        !(lib.elem "/var/lib/nixlab/notes/data" (
          map (d: d.directory or d) w.environment.persistence."/persist".directories
        ))
        && !(w.services.restic.backups ? nixlab-notes)
      ) "no local copy or restic job: the NAS keeps it (with its snapshots)")
      (is (
        lib.hasInfix "/tank/apps/notes 192.168.1.10(rw,sync,no_subtree_check,no_root_squash) 192.168.1.11(rw" m.services.nfs.server.exports
        && m.services.nfs.server.enable
      ) "the NAS exports it to the nodes only (any node: the app can move)")
      (is (
        lib.hasInfix "zfs create tank/apps/notes" m.systemd.services.nixlab-nas-pool.script
        && lib.hasInfix "/tank/apps/notes/data" m.systemd.services.nixlab-nas-pool.script
      ) "a dataset per app on the NAS")
      (is (
        lib.any (
          mt: mt.where == "/var/lib/nixlab/shop/dbdata" && mt.what == "192.168.1.10:/tank/apps/shop/dbdata"
        ) m.systemd.mounts
        && lib.hasInfix "/tank/apps/shop/dbdata" m.systemd.services.nixlab-nas-pool.script
      ) "a Compose app's named volumes are on the NAS too (mounted, and made there)")
      (is (refused { nas.enable = false; }) "stateOn = nas without the NAS is refused")
      (is (refused { nodes.tmaster.address = null; }) "stateOn = nas needs the NAS node's address")
    ];

  # An app from a Compose file.
  compose-app =
    let
      lab = labs.compose-app;
      objs = lab.nixidyEnv.config.applications.shop.objects;
      of = kind: lib.filter (o: o.kind == kind) objs;
      pod = (lib.head (of "Deployment")).spec.template.spec;
      c = n: lib.findFirst (x: x.name == n) null pod.containers;
      refused =
        f:
        !(builtins.tryEval
          (mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.composeApp {
                  name = "x";
                  file = f;
                }
              )
            ];
          }).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "compose-app" [
      (is (
        (c "shop").image == "docker.io/library/nginx:1.29"
        && (lib.head (c "shop").ports).containerPort == 80
      ) "the service with ports is the app, on its container port")
      (is (
        (c "shop").args == [
          "nginx"
          "-g"
          "daemon off;"
        ]
      ) "its command becomes the container's arguments, split like a shell (quotes kept together)")
      (is (
        lib.elem {
          name = "DB_HOST";
          value = "db";
        } (c "shop").env
        && lib.elem {
          name = "DB_PORT";
          value = "5432";
        } (c "shop").env
      ) "its environment")
      (is (
        (c "db").image == "docker.io/library/postgres:17"
        && lib.elem {
          name = "POSTGRES_PASSWORD";
          value = "example";
        } (c "db").env
      ) "the other service runs next to it (list-style environment too)")
      (is (
        pod.hostAliases == [
          {
            ip = "127.0.0.1";
            hostnames = [
              "db"
              "web"
            ];
          }
        ]
      ) "services reach each other by name")
      (is (
        lib.sort (a: b: a < b) (map (p: p.metadata.name) (of "PersistentVolumeClaim")) == [
          "shop-dbdata"
          "shop-uploads"
        ]
        &&
          (lib.findFirst (p: p.metadata.name == "shop-dbdata") null (of "PersistentVolumeClaim"))
          .spec.resources.requests.storage == "5Gi"
      ) "named volumes become volumes, sized by volumeSizes")
      (is (
        lib.elem {
          name = "shop-dbdata";
          mountPath = "/var/lib/postgresql/data";
        } (c "db").volumeMounts
        && lib.elem {
          name = "shop-uploads";
          mountPath = "/var/www/uploads";
        } (c "shop").volumeMounts
      ) "each mounted where its service has it")
      (is (
        lib.length (lib.filter (v: v.namespace == "shop") lab.nixidyEnv.config.nixlab.backupVolumes) == 2
      ) "both volumes are backed up")
      (is (
        lib.elem "shop.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.hosts
        && of "HTTPRoute" != [ ]
      ) "it gets a route")
      (is (refused ./compose/bind-mount.yml) "a bind mount is refused")
      (is (refused ./compose/privileged.yml) "a Compose key nixlab can't carry over (privileged) is refused, not dropped")
      (is (
        let
          ex = mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.composeApp {
                  name = "shop";
                  file = ./compose/extras.yml;
                  node = "tmaster";
                }
              )
            ];
          };
          p =
            (lib.findFirst (o: o.kind == "Deployment") null ex.nixidyEnv.config.applications.shop.objects)
            .spec.template.spec;
          cx = n: lib.findFirst (x: x.name == n) null p.containers;
        in
        (cx "shop").workingDir == "/srv"
        && (cx "shop").securityContext.runAsUser == 101
        && (cx "shop").securityContext.runAsGroup == 101
        &&
          (cx "shop").securityContext.capabilities == {
            add = [ "NET_BIND_SERVICE" ];
            drop = [ "ALL" ];
          }
        &&
          (cx "cache").securityContext == {
            allowPrivilegeEscalation = false;
            runAsUser = 999;
            capabilities.add = [ "SYS_RESOURCE" ];
          }
        && lib.elem {
          ip = "192.168.1.50";
          hostnames = [ "printer.lan" ];
        } p.hostAliases
        && lib.elem {
          name = "tmp-web-0";
          emptyDir = {
            medium = "Memory";
            sizeLimit = "64Mi";
          };
        } p.volumes
        && lib.elem {
          name = "tmp-web-0";
          mountPath = "/var/cache/nginx";
        } (cx "shop").volumeMounts
        && lib.elem {
          name = "tmp-cache-0";
          mountPath = "/tmp";
        } (cx "cache").volumeMounts
        && lib.any (v: (v.hostPath.path or null) == "/dev/ttyUSB0") p.volumes
      ) "user, working_dir, cap_add/cap_drop, extra_hosts, tmpfs (in memory) and devices carry over")
    ];

  # The same Compose file natively: Podman containers sharing a network.
  compose-native =
    let
      lab = labs.compose-native;
      m = master lab;
      cs = m.virtualisation.oci-containers.containers;
      dirs = map (d: d.directory or d) m.environment.persistence."/persist".directories;
      objs = lab.nixidyEnv.config.applications.shop.objects;
      refused =
        !(builtins.tryEval
          (mkTestLab (
            lib.recursiveUpdate variants.compose-native {
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.composeApp {
                    name = "x";
                    file = ./compose/bind-mount.yml;
                    runtime = "native";
                    node = "tmaster";
                  }
                )
              ];
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "compose-native" [
      (is (
        cs.shop.image == "docker.io/library/nginx:1.29" && cs.shop.ports == [ "8080:80" ]
      ) "the routed service is the app, on the node's side of its ports entry")
      (is (
        cs.shop.cmd == [
          "nginx"
          "-g"
          "daemon off;"
        ]
        && !(cs.shop ? entrypoint && cs.shop.entrypoint != null)
      ) "its command: arguments to the image's entrypoint")
      (is (
        cs.shop.environment.DB_HOST == "db" && cs.shop-db.environment.POSTGRES_PASSWORD == "example"
      ) "each service's environment")
      (is (
        cs.shop-db.image == "docker.io/library/postgres:17"
        && cs.shop-db.extraOptions == [ "--network=container:shop" ]
        && cs.shop-db.dependsOn == [ "shop" ]
      ) "the other service runs in the app container's network, after it")
      (is (
        lib.elem "--add-host=db:127.0.0.1" cs.shop.extraOptions
        && lib.elem "--add-host=web:127.0.0.1" cs.shop.extraOptions
      ) "services reach each other by name")
      (is (
        lib.elem "/var/lib/nixlab/shop/uploads:/var/www/uploads" cs.shop.volumes
        && lib.elem "/var/lib/nixlab/shop/dbdata:/var/lib/postgresql/data" cs.shop-db.volumes
      ) "named volumes are directories on the node, mounted where each service has them")
      (is (
        lib.all (d: lib.elem d dirs) [
          "/var/lib/nixlab/shop/uploads"
          "/var/lib/nixlab/shop/dbdata"
        ]
        && lib.all (d: lib.elem d m.services.restic.backups.nixlab-shop.paths) [
          "/var/lib/nixlab/shop/uploads"
          "/var/lib/nixlab/shop/dbdata"
        ]
      ) "kept across reboots and backed up")
      (is (
        m.systemd.services.podman-shop-db.partOf == [ "podman-shop.service" ]
      ) "it restarts with the app container")
      (is (
        lib.any (o: o.kind == "HTTPRoute") objs
        && !(lib.any (o: o.kind == "Deployment") objs)
        && (lib.head (lib.findFirst (o: o.kind == "EndpointSlice") null objs).ports).port == 8080
      ) "routed to the node, no pods")
      (is refused "a bind mount is refused natively too")
      (is (
        let
          ex = master (
            mkTestLab (
              lib.recursiveUpdate variants.compose-native {
                extraAppModules = [
                  (
                    { nixlab, ... }:
                    nixlab.composeApp {
                      name = "shop";
                      file = ./compose/extras.yml;
                      runtime = "native";
                      node = "tmaster";
                    }
                  )
                ];
              }
            )
          );
          xs = ex.virtualisation.oci-containers.containers;
        in
        lib.all (o: lib.elem o xs.shop.extraOptions) [
          "--user=101:101"
          "--workdir=/srv"
          "--cap-add=NET_BIND_SERVICE"
          "--cap-drop=ALL"
          "--tmpfs=/var/cache/nginx:size=64m"
          "--add-host=printer.lan:192.168.1.50"
        ]
        && xs.shop.devices == [ "/dev/ttyUSB0" ]
        &&
          xs.shop-cache.extraOptions == [
            "--network=container:shop"
            "--user=999"
            "--cap-add=SYS_RESOURCE"
            "--tmpfs=/tmp"
          ]
      ) "natively the same keys become Podman options (devices: the app container's)")
      (is (
        !(builtins.tryEval
          (mkTestLab (
            lib.recursiveUpdate variants.compose-native {
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.composeApp {
                    name = "x";
                    file = ./compose/docker-compose.yml;
                    runtime = "native";
                    node = "tmaster";
                    vpnEgress.provider = "mullvad";
                  }
                )
              ];
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "webApp settings it can't carry natively (vpnEgress) are refused")
    ];

  # Host devices for apps (Zigbee sticks, serial adapters).
  devices =
    let
      lab = labs.devices;
      pod =
        (lib.findFirst (o: o.kind == "Deployment") null lab.nixidyEnv.config.applications.zigbee.objects)
        .spec.template.spec;
      c = lib.head pod.containers;
      refused =
        !(builtins.tryEval
          (mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.webApp {
                  name = "x";
                  image = "x";
                  port = 1;
                  devices = [ "/dev/ttyUSB0" ];
                }
              )
            ];
          }).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "devices" [
      (is (
        pod.nodeSelector == { "kubernetes.io/hostname" = "tmaster"; } && !(pod ? affinity)
      ) "on Kubernetes, the pod runs on the device's node")
      (is (
        lib.elem {
          name = "dev-0";
          mountPath = "/dev/ttyUSB0";
        } c.volumeMounts
        && lib.elem {
          name = "dev-0";
          hostPath.path = "/dev/ttyUSB0";
        } pod.volumes
      ) "the device is mounted from the host")
      (is (c.securityContext == { privileged = true; }) "privileged (needed to use a host device)")
      (is (
        (master lab).virtualisation.oci-containers.containers.serial.devices == [ "/dev/ttyACM0" ]
      ) "natively, Podman gets the device")
      (is refused "devices without node are refused")
    ];

  # The status page: a monitor per app route, from the render.
  status-page =
    let
      lab = labs.status-page;
      cm = lib.findFirst (o: o.kind == "ConfigMap") null lab.nixidyEnv.config.applications.status.objects;
      cfg = builtins.fromJSON cm.data."config.yaml";
      ep = n: lib.findFirst (e: e.name == n) null cfg.endpoints;
    in
    expect "status-page" [
      (is (
        (ep "whoami.yourdomain.example.com").url == "http://whoami.myapp.svc:80/"
      ) "a native app is checked through its Service (the node behind it)")
      (is (
        (ep "k8sapp.yourdomain.example.com").url == "http://k8sapp.k8sapp.svc:80/"
      ) "a Kubernetes app, at /")
      (is (
        (ep "checked.yourdomain.example.com").url == "http://checked.checked.svc:80/health"
      ) "an app's healthcheck path is used")
      (is (lib.elem "[CONNECTED] == true" (ep "k8sapp.yourdomain.example.com").conditions) "an app that doesn't answer counts as down (status 0 is below 400 too)")
      (is (
        ep "status.yourdomain.example.com" == null
        && lib.elem "status.yourdomain.example.com" lab.nixidyEnv.config.nixlab.gateway.hosts
      ) "the page itself is at status.<domain>, not monitoring itself")
      (is (
        let
          route =
            l: lib.findFirst (o: o.kind == "HTTPRoute") null l.nixidyEnv.config.applications.status.objects;
        in
        (route lab).metadata.annotations."nixlab.dev/exposure" == "lan"
        &&
          (route (
            mkTestLab (lib.recursiveUpdate variants.status-page { overrides.statusPage.exposure = "public"; })
          )).metadata.annotations."nixlab.dev/exposure" == "public"
      ) "exposure: the page is lan by default, statusPage.exposure changes it")
      (is (!(labs.default.nixidyEnv.config.applications ? status)) "off by default")
    ];

  # An app's outgoing traffic through a VPN (gluetun).
  vpn-egress =
    let
      pod =
        (lib.findFirst (
          o: o.kind == "Deployment"
        ) null labs.vpn-egress.nixidyEnv.config.applications.dl.objects).spec.template.spec;
      vpn = lib.head pod.initContainers;
      env = lib.listToAttrs (map (e: lib.nameValuePair e.name (e.value or e.valueFrom)) vpn.env);
    in
    expect "vpn-egress" [
      (is (
        vpn.name == "vpn" && vpn.restartPolicy == "Always"
      ) "gluetun runs as a native sidecar: it's up before the app, so nothing leaks at start")
      (is (
        vpn.securityContext.capabilities.add == [ "NET_ADMIN" ] && !(vpn.securityContext ? privileged)
      ) "it needs NET_ADMIN, not privileged")
      (is (
        env.VPN_SERVICE_PROVIDER == "mullvad"
        && env.SERVER_COUNTRIES == "Netherlands"
        && env.VPN_TYPE == "wireguard"
      ) "the provider and settings")
      (is (
        env.WIREGUARD_PRIVATE_KEY == {
          secretKeyRef = {
            name = "dl-vpn";
            key = "private-key";
          };
        }
      ) "the credentials come from a Secret")
      (is (
        env.FIREWALL_INPUT_PORTS == "8080"
        && env.FIREWALL_OUTBOUND_SUBNETS == "10.42.0.0/16,10.43.0.0/16"
        && env.DNS_KEEP_NAMESERVER == "on"
      ) "the gateway still reaches the app, and the app still uses cluster DNS and Services")
      (is (vpn ? startupProbe) "the app starts once the tunnel is up")
    ];

  # No Kubernetes: native apps behind Caddy on the master.
  no-kubernetes =
    let
      m = master labs.no-kubernetes;
      cf = mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.cloudflare.enable = true; });
      mcf = master cf;
      internal = mkTestLab (
        lib.recursiveUpdate variants.no-kubernetes { overrides.cloudflare.enable = false; }
      );
      mi = master internal;
      refused =
        !(builtins.tryEval
          (mkTestLab (
            variants.no-kubernetes
            // {
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.webApp {
                    name = "kubeapp";
                    image = "x";
                    port = 80;
                  }
                )
              ];
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "no-kubernetes" [
      (is (!m.services.k3s.enable) "no k3s")
      (is (
        !(m.systemd.services ? argocd-bootstrap) && !(m.systemd.services ? nixlab-age-key)
      ) "no cluster setup on the master")
      (is (
        lib.hasInfix "reverse_proxy 127.0.0.1:8080"
          mi.services.caddy.virtualHosts."whoami.yourdomain.example.com".extraConfig
        &&
          lib.hasInfix "tls internal"
            mi.services.caddy.virtualHosts."whoami.yourdomain.example.com".extraConfig
      ) "Caddy serves the native app, with its internal CA")
      (is (
        mcf.services.caddy.virtualHosts."whoami.yourdomain.example.com".useACMEHost
        == "whoami.yourdomain.example.com"
        && mcf.security.acme.certs."whoami.yourdomain.example.com".dnsProvider == "cloudflare"
      ) "with Cloudflare: Let's Encrypt over DNS-01")
      (is (
        m.virtualisation.oci-containers.containers.whoami.image == "docker.io/traefik/whoami:v1.11.0"
      ) "the app runs under Podman")
      (is (lib.elem 443 m.networking.firewall.allowedTCPPorts) "the gateway's ports are open")
      (is
        (
          let
            lab = mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides.cloudflare.enable = true;
                extraAppModules = variants.no-kubernetes.extraAppModules ++ [
                  (
                    { nixlab, ... }:
                    {
                      imports =
                        map
                          (
                            a:
                            nixlab.app (
                              {
                                port = 8090;
                                image = "docker.io/traefik/whoami:v1.11.0";
                                runtime = "native";
                                node = "tmaster";
                              }
                              // a
                            )
                          )
                          [
                            {
                              name = "open";
                              exposure = "public";
                              port = 8091;
                            }
                            {
                              name = "hidden";
                              exposure = "none";
                              port = 8092;
                            }
                          ];
                    }
                  )
                ];
              }
            );
            c = master lab;
            vh = c.services.caddy.virtualHosts;
            sc = c.systemd.services.nixlab-ddns.script;
          in
          lib.hasInfix "@outside not remote_ip 192.168.1.0/24 10.0.100.0/24 127.0.0.1/8 ::1"
            vh."whoami.yourdomain.example.com".extraConfig
          && lib.hasInfix "respond @outside 403" vh."whoami.yourdomain.example.com".extraConfig
          && !(lib.hasInfix "remote_ip" vh."open.yourdomain.example.com".extraConfig)
          && !(vh ? "hidden.yourdomain.example.com")
          && !(c.security.acme.certs ? "hidden.yourdomain.example.com")
          && lib.hasInfix ''"open.yourdomain.example.com" false'' sc
          && !(lib.hasInfix "whoami.yourdomain" sc)
          && !(lib.hasInfix "hidden.yourdomain" sc)
        )
        "exposure: lan apps answer only the LAN, the VPN and the machine (403 otherwise; no global IPv6), public ones anyone; DDNS only for public ones; none: no route"
      )
      (is (
        !(builtins.tryEval
          (master (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides.tunnel = {
                  enable = true;
                  server = "vps.example.com:2333";
                };
              }
            )
          )).system.build.toplevel.drvPath
        ).success
      ) "exposure: the tunnel refuses lan apps (it hides the clients' addresses)")
      (is refused "a Kubernetes app is refused without Kubernetes")
      (is (
        let
          c = master (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides = {
                  statusPage.enable = true;
                  cloudflare.enable = false;
                };
              }
            )
          );
        in
        c.services.gatus.enable
        && (lib.head c.services.gatus.settings.endpoints).url == "http://127.0.0.1:8080/"
        && lib.elem "[CONNECTED] == true" (lib.head c.services.gatus.settings.endpoints).conditions
        &&
          lib.hasInfix "reverse_proxy 127.0.0.1:8099"
            c.services.caddy.virtualHosts."status.yourdomain.example.com".extraConfig
      ) "with statusPage.enable: Gatus at status.<domain>, a monitor per native app")
      (is
        (
          let
            c = master (
              mkTestLab (
                lib.recursiveUpdate variants.no-kubernetes {
                  overrides = {
                    cloudflare.enable = true;
                    vpn.enable = true;
                    cloudflare.ddns.records = [
                      {
                        name = "pinned.yourdomain.example.com";
                        ip = "198.51.100.4";
                      }
                    ];
                  };
                }
              )
            );
            s = c.systemd.services.nixlab-ddns;
          in
          lib.hasInfix ''update_record "$ZONE_ID_0" "vpn.yourdomain.example.com" false'' s.script
          && lib.hasInfix ''"pinned.yourdomain.example.com" false 198.51.100.4'' s.script
          && lib.hasInfix "curl -sf https://api.ipify.org" s.script
          && s.serviceConfig.LoadCredential == "token:${c.sops.secrets.nixlab-cloudflare-token.path}"
          && c.systemd.timers.nixlab-ddns.timerConfig.OnUnitActiveSec == "5min"
        )
        "with Cloudflare: DDNS keeps the VPN's endpoint on your public IP, and a pinned record at its own address"
      )
      (is (
        let
          c = master (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides = {
                  cloudflare = {
                    enable = true;
                    publicIp = "203.0.113.7";
                  };
                  vpn.enable = true;
                };
              }
            )
          );
          s = c.systemd.services.nixlab-ddns.script;
        in
        lib.hasInfix "CURRENT_IP=203.0.113.7" s
        && !(lib.hasInfix "ipify" s)
        && c.systemd.timers.nixlab-ddns.timerConfig.OnUnitActiveSec == "60min"
      ) "cloudflare.publicIp: the records at the static IP, no lookups, checked hourly")
      (is (
        !(
          (master (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides = {
                  cloudflare = {
                    enable = true;
                    ddns.enable = false;
                  };
                  vpn.enable = true;
                };
              }
            )
          )).systemd.services ? nixlab-ddns
        )
      ) "cloudflare.ddns.enable = false: no DDNS (natively)")
      (is (
        let
          p = mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.pihole.enable = true; });
          c = master p;
        in
        c.services.pihole-ftl.enable
        && lib.elem "192.168.1.10 whoami.yourdomain.example.com" c.services.pihole-ftl.settings.dns.hosts
      ) "with pihole.enable: Pi-hole natively, the app's name pointing at the gateway")
      (is (
        let
          c = master (
            mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.pihole.enable = true; })
          );
        in
        lib.hasInfix "stevenblack-blocklist" c.systemd.services.nixlab-pihole-blocklist.script
        && c.services.pihole-ftl.lists == [ ]
      ) "...with Steven Black's blocklist, loaded by nixlab (not the module's broken list loading)")
      (is (
        !((master (
          mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.pihole.enable = false; })
        )).services.pihole-ftl.enable or false
        )
      ) "pihole.enable = false: no Pi-hole")
      (is (
        (master labs.default).services.k3s.enable && !((master labs.default).services.caddy.enable or false)
      ) "with Kubernetes (the default), nothing changes")
    ];

  # The VPN without Kubernetes: wg0 on the master, from the same users and keys.
  native-vpn =
    let
      lab = mkTestLab {
        overrides = {
          profile = "single";
          kubernetes.enable = false;
          vpn.enable = true;
        };
        replace.nodes.tmaster = {
          hostname = "tmaster";
          master = true;
          disk = "/dev/vda";
          tags = [
            "homelab"
            "master"
          ];
          address = "192.168.1.10";
        };
      };
      m = master lab;
      conf = m.sops.templates."nixlab-wg0.conf".content;
      # The script a wg-quick hook runs (the path cut out of conf, which
      # keeps its context, so it can be read).
      hook =
        name:
        let
          parts = builtins.match "(.*${name} = )([^\n]*)\n.*" conf;
        in
        builtins.readFile (
          builtins.substring (builtins.stringLength (lib.elemAt parts 0)) (builtins.stringLength (
            lib.elemAt parts 1
          )) conf
        );
      up = hook "PostUp";
      down = hook "PostDown";
      fw = m.networking.firewall.extraCommands;
    in
    expect "native-vpn" [
      (is (
        m.networking.wg-quick.interfaces.wg0.configFile == m.sops.templates."nixlab-wg0.conf".path
      ) "wg0 from a sops template (keys never in the store)")
      (is (
        m.sops.templates."nixlab-wg0.conf".restartUnits == [ "wg-quick-wg0.service" ]
      ) "a change of peers restarts wg0 (a removed user loses access at the deploy)")
      (is (
        lib.hasInfix "AllowedIPs = 10.0.100.2/32" conf && lib.hasInfix "AllowedIPs = 10.0.100.3/32" conf
      ) "a peer per enabled user, at its VPN address")
      (is (
        m.sops.secrets.nixlab-wg-peer-alice.key == "stringData/alice_wg_public_key"
        && lib.hasSuffix "wireguard-system/wireguard-secrets.yaml" (
          toString m.sops.secrets.nixlab-wg-server-key.sopsFile
        )
      ) "the same encrypted keys as the cluster's VPN")
      (is (
        lib.elem 51820 m.networking.firewall.allowedUDPPorts
        && m.boot.kernel.sysctl."net.ipv4.ip_forward" == 1
      ) "its port is open, and it forwards")
      (is (
        !(master labs.default).networking.wg-quick.interfaces ? wg0
      ) "not with Kubernetes (the cluster runs the VPN)")
      (is
        (
          lib.hasInfix "iptables -N NIXLAB-WG-PEERS 2>/dev/null || iptables -F NIXLAB-WG-PEERS" up
          && lib.hasInfix "iptables -I FORWARD 1 -i wg0 -j NIXLAB-WG-PEERS" up
          && lib.hasInfix "iptables -X NIXLAB-WG-PEERS" down
          && !lib.hasInfix "-A FORWARD" up
        )
        "the peers' rules are a chain of their own, emptied whenever wg0 comes up (a demoted or removed peer loses its rules)"
      )
      (is (
        lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.2/32 -j ACCEPT" up
        && !lib.hasInfix "-s 10.0.100.2/32 -d" up
      ) "admin (alice) reaches everything, whatever its allowedNetworks, as on Kubernetes")
      (is (
        lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.3/32 -d 192.168.1.0/24 -j ACCEPT" up
        && !lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.3/32 -j ACCEPT" up
        && lib.hasInfix "-s 10.0.100.3/32 -d 192.168.1.0/24 -j ACCEPT\niptables -A NIXLAB-WG-PEERS -j DROP\n" up
      ) "family (bob) is forwarded only to its networks, the rest dropped")
      (is
        (
          m.networking.firewall.interfaces.wg0.allowedTCPPorts == [ 53 ]
          && lib.hasInfix "-i wg0 -s 10.0.100.2/32 -p tcp -m multiport --dports 80,443 -j nixos-fw-accept" fw
          && lib.hasInfix "-i wg0 -s 10.0.100.3/32 -d 192.168.1.0/24 -p tcp -m multiport --dports 80,443 -j nixos-fw-accept" fw
        )
        "the master's gateway: admins, and others only at an address in their networks (not 80/443 for every peer)"
      )
      (is (
        (k8sVars {
          kubernetes.enable = false;
          pihole.enable = true;
        }).vpn.dns == "10.0.100.1"
        &&
          (k8sVars {
            kubernetes.enable = false;
            pihole.enable = false;
          }).vpn.dns == baseVars.upstreamDns
        && (k8sVars { }).vpn.dns == baseVars.piholeIp
      ) "VPN clients' DNS natively: the master's Pi-hole at the VPN address, else upstreamDns")
      (is (lib.hasInfix "-s 10.0.100.3/32 -d 10.0.100.1 -p udp --dport 53 -j ACCEPT" up) "restricted peers reach their DNS server (here the master's Pi-hole, at the VPN address)")
    ];

  # Monitoring without Kubernetes: Prometheus and Alertmanager on the master.
  native-monitoring =
    let
      lab = mkTestLab {
        overrides = {
          profile = "single";
          kubernetes.enable = false;
          monitoring = {
            enable = true;
            alerts = {
              telegram = {
                enable = true;
                chatId = 42;
              };
              deadMansSwitch.enable = true;
            };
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
          address = "192.168.1.10";
        };
      };
      m = master lab;
      rules = builtins.fromJSON (lib.head m.services.prometheus.rules);
      alertNames = lib.concatMap (g: map (r: r.alert) g.rules) rules.groups;
      am = m.services.prometheus.alertmanager.configuration;
    in
    expect "native-monitoring" [
      (is (
        m.services.prometheus.enable && m.services.prometheus.exporters.node.enable
      ) "Prometheus and node-exporter on the master")
      (is (
        lib.any (
          c: c.job_name == "smartctl" && (lib.head c.static_configs).targets == [ "127.0.0.1:9633" ]
        ) m.services.prometheus.scrapeConfigs
        && m.services.prometheus.exporters.smartctl.enable
      ) "disk health is scraped (nixlab.disks' alerts have data)")
      (is (
        lib.all (a: lib.elem a alertNames) [
          "NixlabNativeAppDown"
          "NixlabUpgradeFailed"
          "NodeDown"
          "NodeSystemdUnitFailed"
          "Watchdog"
        ]
        && !(lib.elem "BackupNotRecent" alertNames)
        && lib.elem "systemd" m.services.prometheus.exporters.node.enabledCollectors
      ) "nixlab's rules that don't need Kubernetes, plus node health (failed units included)")
      (is (
        (lib.head (lib.findFirst (r: r.name == "notify") null am.receivers).telegram_configs).bot_token_file
        == "/run/credentials/alertmanager.service/telegram-bot-token"
      ) "the cluster's receivers, reading their secrets as systemd credentials")
      (is (
        lib.elem "telegram-bot-token:${m.sops.secrets.nixlab-alertmanager-telegram-bot-token.path}" m.systemd.services.alertmanager.serviceConfig.LoadCredential
        && lib.hasSuffix "monitoring/alertmanager-notifications.yaml" (
          toString m.sops.secrets.nixlab-alertmanager-telegram-bot-token.sopsFile
        )
      ) "from the same encrypted file as the cluster's")
      (is (lib.elem "--collector.textfile.directory=/var/lib/nixlab-metrics" m.services.prometheus.exporters.node.extraFlags) "nixlab's textfile metrics (upgrades, native apps)")
      (is (
        !((master labs.default).services.prometheus.enable or false)
      ) "not with Kubernetes (the cluster runs monitoring)")
    ];

  # The tunnel to a VPS: a rathole client on the master.
  tunnel =
    let
      m = master (mkTestLab {
        overrides.tunnel = {
          enable = true;
          server = "vps.example.com:2333";
        };
      });
    in
    expect "tunnel" [
      (is (
        m.services.rathole.enable
        && m.services.rathole.role == "client"
        && m.services.rathole.settings.client.remote_addr == "vps.example.com:2333"
      ) "the master connects out to the VPS")
      (is (
        m.services.rathole.settings.client.services.https.local_addr == "192.168.1.193:443"
      ) "with Kubernetes: the VPS's 443 reaches the gateway's address")
      (is (
        lib.hasInfix "[client.services.https]" m.sops.templates."nixlab-tunnel.toml".content
        && m.sops.secrets.nixlab-tunnel-token.key == "stringData/token"
      ) "the token from secrets/k8s, merged in at start (never in the store)")
      (is (!((master labs.default).services.rathole.enable or false)) "off by default")
    ];

  # Logging in to apps: oauth2-proxy and a forward-auth middleware per app.
  auth =
    let
      env = labs.auth.nixidyEnv.config;
      obj = app: kind: lib.findFirst (o: o.kind == kind) null env.applications.${app}.objects;
      rule = app: lib.head (obj app "HTTPRoute").spec.rules;
      proxyEnv = lib.listToAttrs (
        map (
          e: lib.nameValuePair e.name (e.value or e.valueFrom)
        ) (lib.head (obj "oauth2-proxy" "Deployment").spec.template.spec.containers).env
      );
      traefik = env.applications.traefik.helm.releases.traefik.values;
      renders =
        changes:
        (builtins.tryEval
          (mkTestLab (lib.recursiveUpdate variants.auth { overrides = changes; }))
          .nixidyEnv.environmentPackage.drvPath
        ).success;
    in
    expect "auth" [
      (is (
        !(renders {
          auth = {
            provider = "oidc";
            oidcIssuer = "";
          };
        })
        && renders {
          auth = {
            provider = "oidc";
            oidcIssuer = "https://accounts.example.com";
          };
        }
      ) "an OIDC login needs its issuer URL")
      (is (
        lib.elem {
          type = "ExtensionRef";
          extensionRef = {
            group = "traefik.io";
            kind = "Middleware";
            name = "nixlab-auth";
          };
        } (rule "private").filters
        && !(lib.any (f: (f.extensionRef.name or "") == "nixlab-auth") ((rule "public").filters or [ ]))
      ) "the protected app's route goes through the login, the other's doesn't")
      (is (
        let
          e =
            (mkTestLab (
              lib.recursiveUpdate variants.auth {
                overrides.apps.vaultwarden = {
                  enable = true;
                  auth = true;
                };
              }
            )).nixidyEnv.config;
          route = lib.findFirst (o: o.kind == "HTTPRoute") null e.applications.vaultwarden.objects;
        in
        lib.any (f: f.type == "ExtensionRef") (lib.head route.spec.rules).filters
      ) "apps.<name>.auth puts the login in front of a catalog app")
      (is (
        (obj "private" "Middleware").metadata.namespace == "private"
        &&
          (obj "private" "Middleware").spec.forwardAuth.address
          == "http://oauth2-proxy.auth.svc.cluster.local/"
      ) "its middleware, in its namespace, asks oauth2-proxy")
      (is (
        proxyEnv.OAUTH2_PROXY_PROVIDER == "github"
        && proxyEnv.OAUTH2_PROXY_REDIRECT_URL == "https://login.yourdomain.example.com/oauth2/callback"
        && proxyEnv.OAUTH2_PROXY_COOKIE_DOMAINS == ".yourdomain.example.com"
      ) "oauth2-proxy at login.<domain>, one session for every app")
      (is (
        !(proxyEnv ? OAUTH2_PROXY_EMAIL_DOMAINS)
        && proxyEnv.OAUTH2_PROXY_AUTHENTICATED_EMAILS_FILE == "/etc/oauth2-proxy/emails"
      ) "only the allowed emails get in (an email domain \"*\" would let every account in)")
      (is (
        !(obj "private" "Middleware").spec.forwardAuth.trustForwardHeader
      ) "the login trusts Traefik's X-Forwarded-* headers, not the client's")
      (is (
        proxyEnv.OAUTH2_PROXY_CLIENT_SECRET == {
          secretKeyRef = {
            name = "oauth2-proxy";
            key = "client-secret";
          };
        }
        && (obj "oauth2-proxy" "ConfigMap").data.emails == "alice@example.com\n"
      ) "its credentials from a Secret; only the allowed emails")
      (is traefik.providers.kubernetesCRD.enabled "Traefik reads the middlewares")
      (is (
        !(labs.default.nixidyEnv.config.applications ? oauth2-proxy)
      ) "without auth apps: nothing of it")
      (is (
        let
          inherit (rule "private") filters;
        in
        (lib.head filters).extensionRef.name == "nixlab-lan-private"
        && (lib.last filters).extensionRef.name == "nixlab-auth"
      ) "a lan app's allow-list comes before its login (outsiders get 403, not a login page)")
      (is (
        let
          login =
            changes:
            (lib.findFirst (o: o.kind == "HTTPRoute") null
              (mkTestLab (lib.recursiveUpdate variants.auth changes))
              .nixidyEnv.config.applications.oauth2-proxy.objects
            ).metadata.annotations."nixlab.dev/exposure";
        in
        (obj "oauth2-proxy" "HTTPRoute").metadata.annotations."nixlab.dev/exposure" == "lan"
        &&
          login {
            extraAppModules = variants.auth.extraAppModules ++ [
              (
                { nixlab, ... }:
                nixlab.webApp {
                  name = "shared";
                  image = "docker.io/traefik/whoami:v1.11.0";
                  port = 80;
                  auth = true;
                  exposure = "public";
                }
              )
            ];
          } == "public"
      ) "the login (login.<domain>) is lan while every protected app is, public once one is public")
    ];

  # A binary cache for the nodes' upgrades.
  binary-cache =
    let
      m = master (mkTestLab {
        overrides.binaryCache = {
          url = "https://mylab.cachix.org";
          publicKey = "mylab.cachix.org-1:testkey=";
        };
      });
      d = master labs.default;
    in
    expect "binary-cache" [
      (is (lib.elem "https://mylab.cachix.org" m.nix.settings.substituters) "nodes download from it")
      (is (lib.elem "mylab.cachix.org-1:testkey=" m.nix.settings.trusted-public-keys) "and trust only what it signed")
      (is (!(lib.elem "https://mylab.cachix.org" d.nix.settings.substituters)) "unset: nothing changes")
    ];

  # Bad settings are refused with a clear message.
  validation =
    let
      # vars.nix against its typed options, with some settings changed.
      typedVars =
        changes: import ../modules/vars { inherit lib; } { vars = lib.recursiveUpdate baseVars changes; };
    in
    expect "validation" [
      (is (
        (k8sVars { statusPage.exposure = "vpn"; }).errors == [
          "statusPage: exposure = \"vpn\" comes in a later release; use \"lan\" for now"
        ]
        &&
          (k8sVars { statusPage.exposure = "everyone"; }).errors == [
            "statusPage: exposure must be \"public\", \"lan\" or \"none\", not \"everyone\""
          ]
        && (k8sVars { statusPage.exposure = "public"; }).errors == [ ]
      ) "exposure: \"vpn\" (a later release) and unknown levels are refused, with what to use")
      (is (lib.all
        (
          exposure:
          !(builtins.tryEval
            (mkTestLab {
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.webApp {
                    name = "x";
                    image = "x";
                    port = 80;
                    inherit exposure;
                  }
                )
              ];
            }).nixidyEnv.environmentPackage.drvPath
          ).success
        )
        [
          "vpn"
          "everyone"
        ]
      ) "exposure: a webApp with \"vpn\" or an unknown level is refused")
      (is (
        !(builtins.tryEval ((typedVars { apps.jellyfin.exposure = "everyone"; }).check true)).success
      ) "exposure: apps.<name>.exposure is typed")
      (is (lib.elem
        "backups.apps needs an S3 target: backups.target (or backups.offsite.target) = s3://<bucket>@<region>/<path>"
        (k8sVars {
          backups = {
            target = "nfs://192.168.1.10:/backups";
            apps.enable = true;
          };
        }).backups.errors
      ) "per-app backups need an S3 target")
      (is (lib.elem "backups.apps.volumes: \"nope\" must look like <namespace>/<claim>"
        (k8sVars {
          backups = {
            target = "s3://b@r/p";
            apps = {
              enable = true;
              volumes = [ "nope" ];
            };
          };
        }).backups.errors
      ) "a malformed per-app backup volume is refused")
      (is (lib.elem "gitops.engine must be \"argocd\" or \"flux\", got \"fluxcd\""
        (k8sVars { gitops.engine = "fluxcd"; }).errors
      ) "an unknown GitOps engine is refused")
      (is (lib.elem
        "network.stack = \"cilium\" needs the first master's fixed address (nodes.<name>.address): Cilium replaces kube-proxy and reaches the API server there"
        (k8sVars { network.stack = "cilium"; }).errors
      ) "Cilium needs the first master's address")
      (is (lib.elem
        "network.stack = \"cilium\": leave metallb off (Cilium gives services their addresses)"
        (k8sVars {
          network.stack = "cilium";
          metallb.enable = true;
          nodes.tmaster.address = "192.168.1.10";
        }).errors
      ) "Cilium refuses MetalLB alongside")
      (is (lib.elem
        "network.stack = \"cilium\" needs metallbPool: Cilium gives services (nginxIp, piholeIp, wireguardIp) their addresses from it"
        (k8sVars {
          network.stack = "cilium";
          metallbPool = "";
          nodes.tmaster.address = "192.168.1.10";
        }).errors
      ) "Cilium without metallbPool is refused (its address pool would be empty)")
      (is (lib.any (lib.hasPrefix "network.stack = \"cilium\" doesn't work with profile = \"single\"")
        (import ../modules/vars/derive.nix (
          lib.recursiveUpdate baseVars singleNode.overrides
          // {
            inherit (singleNode.replace) nodes;
          }
          // {
            network.stack = "cilium";
          }
        )).errors
      ) "Cilium on one machine is refused (services are on the node's address)")
      (is (
        !lib.any (lib.hasPrefix "network.stack = \"cilium\" needs metallbPool")
          (k8sVars {
            network.stack = "cilium";
            nodes.tmaster.address = "192.168.1.10";
          }).errors
      ) "Cilium with metallbPool is fine")
      (is (lib.elem
        "wireguardUsers.bob.group = \"nope\" isn't a VPN group: admin, family, friends, guests (vpn.groups adds more)"
        (k8sVars { wireguardUsers.bob.group = "nope"; }).vpn.errors
      ) "an unknown VPN group is refused (natively it would mean no access, silently)")
      (is (
        (k8sVars {
          wireguardUsers.bob.group = "work";
          vpn.groups.work.allowedNetworks = [ "192.168.1.0/24" ];
        }).vpn.errors == [ ]
      ) "a group from vpn.groups is known")
      (is (lib.elem "ingress.implementation = \"cilium\" needs network.stack = \"cilium\""
        (k8sVars { ingress.implementation = "cilium"; }).errors
      ) "Cilium's gateway needs Cilium")
      (is (lib.any (lib.hasPrefix "edge.enable doesn't work with ingress.implementation = \"cilium\"")
        (k8sVars {
          network.stack = "cilium";
          ingress.implementation = "cilium";
          edge.enable = true;
          nodes.tmaster.address = "192.168.1.10";
        }).errors
      ) "Cilium's gateway refuses the edge proxy")
      # Typed settings (modules/vars/options.nix).
      (is (
        !(builtins.tryEval ((typedVars { profile = "duo"; }).check true)).success
      ) "a setting of the wrong value is refused by its type")
      (is (
        !(builtins.tryEval ((typedVars { nodes.tmaster.master = "yes"; }).check true)).success
      ) "a node setting of the wrong type is refused")
      (is (
        !lib.any (lib.hasInfix "isn't a nixlab setting") (typedVars { }).warnings
      ) "the template's settings are all known")
      (is (lib.any (lib.hasInfix "\"montoring\" isn't a nixlab setting")
        (typedVars { montoring.enable = true; }).warnings
      ) "a misspelled setting is pointed out")
      (is (lib.elem
        "vars.nix: \"monitoring.enabel\" isn't a nixlab setting: did you mean \"monitoring.enable\"? (It's ignored as it is.)"
        (typedVars { monitoring.enabel = true; }).warnings
      ) "a misspelled setting inside a section gets a suggestion")
      (is (lib.any (lib.hasInfix "did you mean \"nodes.tmaster.hostname\"")
        (typedVars { nodes.tmaster.hostnmae = "x"; }).warnings
      ) "a misspelled node setting gets a suggestion")
      (is (
        !lib.any (lib.hasInfix "did you mean") (typedVars { }).warnings
      ) "the template's section settings aren't taken for typos")
      (is (lib.any (lib.hasInfix "clusterSshKey is still the template's placeholder")
        (typedVars { clusterSshKey = "ssh-ed25519 REPLACE_WITH_YOUR_PUBLIC_KEY you@example.com"; }).warnings
      ) "the placeholder SSH key is pointed out")
      (is (lib.any (lib.hasInfix "domain is still the template's example")
        (typedVars { }).warnings
      ) "the example domain with Cloudflare is pointed out")
      (is (
        !lib.any (lib.hasInfix "domain is still") (typedVars { cloudflare.enable = false; }).warnings
      ) "the example domain without Cloudflare is fine")
      (is (
        let
          r = builtins.tryEval (builtins.deepSeq ((typedVars { pihole.enable = "yes"; }).check true) true);
        in
        !r.success
      ) "a wrong type is refused")
      (is (lib.elem
        "nodes.tmaster.disk must be a device path like \"/dev/sda\" or \"/dev/nvme0n1\" (lsblk lists them), got \"sda\""
        (k8sVars { nodes.tmaster.disk = "sda"; }).errors
      ) "a disk without /dev/ is refused")
      (is (lib.any (lib.hasPrefix "timezone = \"Moscow\" isn't a time zone")
        (k8sVars { timezone = "Moscow"; }).errors
      ) "a city alone isn't a time zone")
      (is (
        !lib.any (lib.hasPrefix "timezone") (
          (k8sVars { timezone = "America/Argentina/Buenos_Aires"; }).errors
          ++ (k8sVars { timezone = "UTC"; }).errors
          ++ (k8sVars { timezone = "Etc/GMT+5"; }).errors
        )
      ) "real time zones are accepted")
      (is (
        let
          t = import ../modules/vars { inherit lib; } {
            vars = baseVars // {
              myapp.replicas = 3;
            };
            extraVarsModules = [
              {
                options.myapp.replicas = lib.mkOption {
                  type = lib.types.int;
                  default = 2;
                };
              }
            ];
          };
        in
        t.vars.myapp.replicas == 3
        && !lib.any (lib.hasInfix "isn't a nixlab setting") t.warnings
        && (t.check true)
      ) "extraVarsModules: settings of your own are typed and passed on")
      (is (lib.elem "profile = \"single\" is for one node: nodes has 2"
        (k8sVars { profile = "single"; }).errors
      ) "the single profile refuses two nodes")
      (is (lib.elem
        "profile = \"single\": give the node its fixed address (nodes.tmaster.address): every service is reached there"
        (import ../modules/vars/derive.nix (
          baseVars
          // {
            profile = "single";
            nodes.tmaster = {
              hostname = "tmaster";
              master = true;
              disk = "/dev/vda";
            };
          }
        )).errors
      ) "the single profile needs the node's address")
      (is (lib.elem "edge.enable needs its own address: not with profile = \"single\""
        (import ../modules/vars/derive.nix (
          baseVars
          // {
            profile = "single";
            edge.enable = true;
            nodes.tmaster = {
              hostname = "tmaster";
              master = true;
              disk = "/dev/vda";
              address = "192.168.1.50";
            };
          }
        )).errors
      ) "the single profile refuses the edge proxy")
      (is (lib.elem "nas.pool.layout = \"mirror\" needs at least 2 disks in nas.pool.disks"
        (k8sVars {
          nas = {
            enable = true;
            node = "tmaster";
            pool.disks = [ "/dev/sdb" ];
          };
        }).errors
      ) "a mirror of one disk is refused")
      (is (lib.elem "nas.shares.media: \"carol\" isn't in nas.users"
        (k8sVars {
          nas = {
            enable = true;
            node = "tmaster";
            pool = {
              layout = "single";
              disks = [ "/dev/sdb" ];
            };
            users = [ "alice" ];
            shares.media.users = [ "carol" ];
          };
        }).errors
      ) "a share user without an account is refused")
      (is (lib.elem "nas.node must be the node with the NAS disks (one of your nodes)"
        (k8sVars {
          nas = {
            enable = true;
            node = "nope";
            pool = {
              layout = "single";
              disks = [ "/dev/sdb" ];
            };
          };
        }).errors
      ) "a NAS on an unknown node is refused")
      (is (lib.elem "ups.node must be the node the UPS is plugged into (one of your nodes)"
        (k8sVars {
          ups = {
            enable = true;
            node = "nope";
          };
        }).errors
      ) "a UPS on an unknown node is refused")
      (is (lib.elem "nodes.tworker.wakeOnLan.mac must look like \"aa:bb:cc:dd:ee:ff\""
        (k8sVars {
          nodes.tworker.wakeOnLan = {
            interface = "eth0";
            mac = "nope";
          };
        }).errors
      ) "a malformed Wake-on-LAN MAC is refused")
      (is (lib.elem "tailscale.routers: \"nope\" isn't one of your nodes"
        (k8sVars {
          tailscale = {
            enable = true;
            routers = [ "nope" ];
          };
        }).errors
      ) "an unknown Tailscale router is refused")
      (is (lib.any (e: lib.hasPrefix "nodes: use an odd number of masters" e)
        (k8sVars { nodes.tworker.master = true; }).errors
      ) "two masters are refused")
      (is (lib.elem "nodes: at least one node needs master = true"
        (k8sVars { nodes.tmaster.master = false; }).errors
      ) "no master is refused")
      (is (lib.elem "nodes.tmaster.address must be an IPv4 address like \"192.168.1.10\", got \"tmaster\""
        (k8sVars { nodes.tmaster.address = "tmaster"; }).errors
      ) "a malformed address is refused")
      (is (lib.elem "edge.enable needs ingress.enable = true"
        (k8sVars {
          edge.enable = true;
          ingress.enable = false;
        }).errors
      ) "the edge proxy needs ingress")
      (is (
        (lib.head
          (k8sVars {
            cloudflare.ddns.records = [
              {
                name = "app.yourdomain.example.com";
                ip = "203.0.113.5";
              }
            ];
          }).ddns.records
        ).ip == "203.0.113.5"
      ) "a DDNS record pinned to an address keeps it (the tunnel's VPS)")
      (is (lib.elem "cloudflare.ddns.records: www.other.org isn't in its zone example.org"
        (k8sVars {
          cloudflare.ddns.records = [
            {
              name = "www.other.org";
              zone = "example.org";
            }
          ];
        }).errors
      ) "a DDNS record outside its zone")
      (is (lib.elem "cloudflare.publicIp: home isn't an IPv4 address (like 203.0.113.7)"
        (k8sVars { cloudflare.publicIp = "home"; }).errors
      ) "a public IP that isn't one is reported")
      (is (
        (k8sVars {
          vpn.enable = false;
          pihole.enable = false;
        }).errors == [
          "nextcloud.enable needs vpn.enable = true"
          "nextcloud.enable needs pihole.enable = true"
        ]
      ) "Nextcloud without its layers is reported")
      (is (
        (k8sVars {
          ingress.enable = false;
          apps.signal-proxy.enable = true;
        }).errors == [ "apps.signal-proxy needs ingress.enable = true" ]
      ) "the Signal proxy without ingress is reported")
      (is (lib.elem
        "apps.signal-proxy needs Cloudflare (cloudflare.enable): a public certificate and DNS name"
        (k8sVars {
          cloudflare.enable = false;
          apps.signal-proxy.enable = true;
        }).errors
      ) "the Signal proxy without Cloudflare is reported, not skipped")
      (is (lib.elem "telegramProxy moved to the App Catalog: apps.telegram-proxy.enable = true"
        (k8sVars { telegramProxy.enable = true; }).errors
      ) "the old settings say where they went")
      (is (
        (import ../modules/k8s/catalog.nix {
          inherit lib;
          userVars = {
            kubernetes.enable = false;
            apps.telegram-proxy.enable = true;
          };
        }).formErrors == [ "apps.telegram-proxy (Kubernetes only): needs kubernetes.enable = true" ]
      ) "a proxy without k3s is reported: it runs only on Kubernetes")
      (is (
        (import ../modules/k8s/catalog.nix {
          inherit lib;
          userVars.apps.signal-proxy = {
            enable = true;
            nixos.foo = 1;
          };
        }).formErrors == [
          "apps.signal-proxy.nixos: signal-proxy has no NixOS form to apply it to (it runs only on Kubernetes)"
        ]
      ) "apps.<name>.nixos on an app without a NixOS form is reported, not ignored")
      (is (
        (k8sVars {
          longhorn.enable = false;
          backups.enable = true;
        }).errors == [ "backups.enable needs longhorn.enable = true" ]
      ) "backups without Longhorn are reported")
      (is ((k8sVars allLayersOff).errors == [ ]) "everything off is a valid setup")
      (is (
        (k8sVars {
          sso.enable = true;
          nextcloud.enable = false;
          vpn.enable = false;
        }).errors == [ "sso.enable needs vpn.enable = true" ]
      ) "single sign-on without the VPN is reported")
      (is (
        !(builtins.tryEval
          (mkTestLab { overrides.vpn.enable = false; }).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "the render refuses a broken combination")
      (is (
        !(builtins.tryEval
          (mkTestLab { overrides.vpn.enable = false; })
          .nixosConfigurations.tmaster.config.system.build.toplevel.drvPath
        ).success
      ) "the nodes refuse a broken combination")
      (is (
        (k8sVars { vpn.subnet = "10.8.0.0/16"; }).vpn.errors
        == [ "vpn.subnet must be a /24 like \"10.0.100.0/24\", got \"10.8.0.0/16\"" ]
      ) "a VPN subnet that isn't a /24 is reported")
      (is (
        (k8sVars { vpn.subnet = "10.8.0.0/24"; }).vpn.errors == [
          "wireguardUsers.alice.ip (10.0.100.2) isn't in vpn.subnet 10.8.0.0/24"
          "wireguardUsers.bob.ip (10.0.100.3) isn't in vpn.subnet 10.8.0.0/24"
        ]
      ) "VPN users outside the subnet are reported")
      (is (
        !(builtins.tryEval
          (mkTestLab { overrides.vpn.subnet = "10.8.0.0/24"; }).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "the render refuses VPN users outside the subnet")
      (is (
        (k8sVars {
          backups = {
            enable = true;
            target = "ftp://nope";
          };
        }).backups.errors == [
          "backups.target must look like s3://<bucket>@<region>/<path> or nfs://<host>:/<path>, got \"ftp://nope\""
        ]
      ) "an unknown backup target is reported")
      (is (
        (k8sVars {
          backups = {
            enable = true;
            offsite.enable = true;
          };
        }).backups.errors == [
          "backups.offsite needs an nfs:// backups.target and an s3://<bucket>@<region>/<path> offsite.target"
        ]
      ) "an off-site copy without an NFS target is reported")
      (is (
        (k8sVars variants.backups-nfs-offsite.overrides).backups.errors == [ ]
      ) "a valid NFS + off-site setup has no errors")
      (is (
        !(builtins.tryEval
          (mkTestLab {
            overrides.backups = {
              enable = true;
              target = "ftp://nope";
            };
          }).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "the render refuses an invalid backup target")
    ];

  # NixOS VM test: the real master boots, runs k3s, pushes secrets, installs
  # Argo CD and runs an app (tests/vm/cluster.nix).
  # The starter repo (template/): its flake, made by mkFlake, renders as is;
  # and with nodes, users and secrets filled in, its nodes evaluate.
  template-render = (mkFlake { src = ../template; }).checks.x86_64-linux.manifests;
  # tools/nixlab.sh (nixlab without Nix installed): POSIX sh, for Linux and
  # macOS. It runs for real in CI's "portable" job.
  nixlab-sh = pkgs.runCommand "nixlab-sh" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
    shellcheck -s sh ${../tools/nixlab.sh}
    touch $out
  '';
  # The Renovate preset (renovate/default.json5) is a valid Renovate config.
  renovate-config = pkgs.runCommand "renovate-config" { nativeBuildInputs = [ pkgs.renovate ]; } ''
    export HOME=$TMPDIR
    renovate-config-validator --strict ${../renovate/default.json5}
    touch $out
  '';
  # nixlab's own update tool (shellchecked when built).
  update-library =
    (mkTools {
      vars = templateVars;
      mode = "library";
    }).update;
  # Your own secrets (mkFlake's extraSecrets) reach the cluster too.
  extra-secrets = expect "extra-secrets" [
    (is (lib.hasInfix "myapp-credentials" (
      secretsScriptOf
        (mkFlake {
          src = ../template;
          vars = baseVars;
          secretsFile = builtins.toFile "secrets.yaml" (
            builtins.readFile testSecrets + "myapp_api_key: test\n"
          );
          allowUnencryptedSecrets = true;
          hardwareConfig = _: ../template/hosts/example/hardware-configuration.nix;
          extraSecrets = [
            {
              namespace = "myapp";
              secretName = "myapp-credentials";
              secretKey = "api-key";
              sopsSecretName = "myapp_api_key";
            }
          ];
        }).nixidyEnvs.x86_64-linux.homelab
    )) "extraSecrets are delivered")
    (is (
      !(lib.elem "myapp" (
        map (o: o.metadata.name) (
          lib.filter (
            o: o.kind == "Namespace"
          ) foreignLab.nixidyEnv.config.applications.nixlab-secrets.objects
        )
      ))
      && lib.hasInfix "myapp-credentials" (secretsScript foreignLab)
    ) "extraSecrets: a namespace its own app declares is left to that app (no shared resource)")
  ];

  # The Gateway health check, run by Lua as Argo CD would: accepted (even with
  # its certificates still missing) is Healthy, rejected is Degraded, not yet
  # seen by a controller is Progressing.
  gateway-health =
    let
      script =
        labs.default.nixidyEnv.config.applications.argocd.helm.releases.argocd.values.configs.cm."resource.customizations.health.gateway.networking.k8s.io_Gateway";
      test = pkgs.writeText "gateway-health.lua" ''
        local function check(obj)
          ${script}
        end
        local function expect(name, obj, want)
          local got = check(obj).status
          if got ~= want then error(name .. ": " .. got .. ", expected " .. want) end
          print("ok: " .. name .. " -> " .. got)
        end
        expect("accepted, listeners still without certificates", { status = { conditions = {
          { type = "Accepted", status = "True" }, { type = "Programmed", status = "False" } } } }, "Healthy")
        expect("rejected only for certificates not issued yet (as Traefik reports it)", { status = {
          conditions = { { type = "Accepted", status = "False", reason = "ListenersNotValid" } },
          listeners = {
            { name = "http", conditions = { { type = "ResolvedRefs", status = "True", reason = "ResolvedRefs" } } },
            { name = "https", conditions = { { type = "ResolvedRefs", status = "False", reason = "InvalidCertificateRef" },
                                             { type = "Programmed", status = "False", reason = "Invalid" } } } } } }, "Healthy")
        expect("rejected for another reason", { status = {
          conditions = { { type = "Accepted", status = "False", reason = "ListenersNotValid" } },
          listeners = { { name = "https", conditions = { { type = "ResolvedRefs", status = "False", reason = "InvalidRouteKinds" } } } } } }, "Degraded")
        expect("rejected outright", { status = { conditions = { { type = "Accepted", status = "False", reason = "Invalid", message = "bad" } } } }, "Degraded")
        expect("not seen yet", { status = {} }, "Progressing")
        expect("no status", {}, "Progressing")
      '';
    in
    pkgs.runCommand "test-gateway-health" {
      nativeBuildInputs = [ pkgs.lua ];
    } "lua ${test} && touch $out";

  # Your Secrets go in nixlab-secrets-apps, at your apps' sync wave: their
  # namespace may be one your app creates. One nobody declares, it creates.
  foreign-namespaces =
    let
      app = foreignLab.nixidyEnv.config.applications.nixlab-secrets-apps;
      namespaces = map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") app.objects);
      flux =
        builtins.fromJSON
          (mkTestLab (foreignLabArgs // { overrides.gitops.engine = "flux"; }))
          .nixidyEnv.config.nixidy.extraFiles."flux-apps/Kustomization-nixlab-secrets-apps.yaml".text;
    in
    expect "foreign-namespaces" [
      (is (
        !(lib.elem "myapp" namespaces) && lib.elem "other" namespaces
      ) "the app's namespace isn't declared here (no shared resource); a namespace nobody declares is")
      (is (
        app.syncWave >= foreignLab.nixidyEnv.config.applications.myapp.syncWave
      ) "it syncs with your apps, not before them")
      (is (
        (flux.spec.dependsOn or [ ]) == [ ]
      ) "Flux: it waits for nothing and retries until the namespace exists")
      (is (
        !(lib.any (
          o: o.metadata.name == "myapp"
        ) foreignLab.nixidyEnv.config.applications.nixlab-secrets.objects)
      ) "the platform's Secrets app doesn't touch it")
      # An app with a backed-up volume (its VolSync Secret: the platform's) and
      # a Secret of its own (yours), in one namespace.
      (is (
        let
          apps =
            (mkTestLab {
              overrides.backups = {
                target = "s3://homelab-backup@us-east-1/apps";
                s3Endpoint = "http://192.168.1.1:9000";
                apps.enable = true;
              };
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.webApp {
                    name = "shop";
                    image = "docker.io/traefik/whoami:v1.11.0";
                    port = 80;
                    storage."/data" = "1Gi";
                    secrets.shop-credentials.api-key = {
                      generate = 32;
                    };
                  }
                )
              ];
            }).nixidyEnv.config.applications;
          declares = app: lib.any (o: o.kind == "Namespace" && o.metadata.name == "shop") apps.${app}.objects;
        in
        declares "nixlab-secrets" && !(declares "nixlab-secrets-apps")
      ) "a namespace with both kinds of Secrets has one owner, nixlab-secrets (no shared resource)")
    ];

  template-node =
    (mkFlake {
      src = ../template;
      vars = baseVars;
      secretsFile = testSecrets;
      allowUnencryptedSecrets = true;
      hardwareConfig = _: ../template/hosts/example/hardware-configuration.nix;
    }).checks.x86_64-linux.node-tmaster;

  # nix run .#vm builds: the template's master as a local VM.
  local-vm =
    let
      inherit
        ((mkFlake {
          src = ../template;
          vars = baseVars;
          secretsFile = testSecrets;
          allowUnencryptedSecrets = true;
          hardwareConfig = _: ../template/hosts/example/hardware-configuration.nix;
        }).apps.x86_64-linux.vm
        )
        program
        ;
    in
    pkgs.runCommand "local-vm" { } ''
      grep -q 'run-tmaster-vm' ${program}
      grep -q 'NIXLAB_VM_AGE_DIR' ${program}
      touch $out
    '';

  # The `nix run` helpers, for real, in the build sandbox (tests/tools.nix).
  tools = import ./tools.nix {
    inherit pkgs tools testLib;
    formatTools = lib.genAttrs [ "toml" "yaml" ] (
      format:
      mkTools {
        vars = templateVars;
        secretsData = templateSecretsData;
        paths.vars = "vars.${format}";
      }
    );
  };
  # nixlab start, with scripted answers and stand-in tools (tests/start.nix).
  start = import ./start.nix { inherit pkgs testLib; };
  # The install tool (with the test nodes: the template has none yet).
  # Finished pods: those a controller replaced go, Job pods stay.
  gc-failed-pods =
    let
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          *"get pods"*) cat <<'J'
        {"items": [
          {"metadata": {"namespace": "longhorn-system", "name": "csi-attacher-1", "ownerReferences": [{"kind": "ReplicaSet"}]}},
          {"metadata": {"namespace": "db", "name": "pg-0", "ownerReferences": [{"kind": "StatefulSet"}]}},
          {"metadata": {"namespace": "nextcloud", "name": "dump-1", "ownerReferences": [{"kind": "Job"}]}},
          {"metadata": {"namespace": "default", "name": "bare"}}
        ]}
        J
          ;;
          *delete*) echo "$*" >> deleted ;;
        esac
      '';
    in
    testLib.mkSandboxTest {
      name = "gc-failed-pods";
      runtimeInputs = [
        (import ../modules/nixos/cluster/failed-pods.nix { inherit pkgs kubectl; })
        pkgs.gnugrep
      ];
      steps = [
        {
          desc = "it runs";
          succeed = "nixlab-gc-failed-pods >/dev/null";
        }
        {
          desc = "a ReplicaSet's failed pod is deleted";
          succeed = "grep -c 'longhorn-system delete pod csi-attacher-1' deleted >/dev/null";
        }
        {
          desc = "a StatefulSet's failed pod is deleted";
          succeed = "grep -c 'db delete pod pg-0' deleted >/dev/null";
        }
        {
          desc = "a Job's failed pod stays";
          fail = "grep -q dump-1 deleted";
        }
        {
          desc = "a pod without a controller stays";
          fail = "grep -q bare deleted";
        }
      ];
    };
  # nixlab restore and restore-db, against a stand-in kubectl: what they
  # stop (a chart's StatefulSet by its volumeClaimTemplates, a Deployment
  # whose pod mounts the volume, the apps reading a database's Secret), the
  # GitOps engine paused and resumed, and a restore that replaces.
  restore-tools =
    let
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        echo "$*" >> "$HOME/calls"
        case "$*" in
          "-n gitea get deployments,statefulsets,replicasets,pods -o json") cat <<'J'
        {"items": [
          {"kind": "StatefulSet", "metadata": {"name": "gitea", "labels": {"kustomize.toolkit.fluxcd.io/name": "gitea", "kustomize.toolkit.fluxcd.io/namespace": "flux-system"}},
           "spec": {"replicas": 1, "template": {"spec": {"volumes": []}}, "volumeClaimTemplates": [{"metadata": {"name": "data"}}]}},
          {"kind": "Deployment", "metadata": {"name": "runner"}, "spec": {"replicas": 2, "template": {"spec": {}}}},
          {"kind": "ReplicaSet", "metadata": {"name": "runner-abc", "ownerReferences": [{"kind": "Deployment", "name": "runner", "controller": true}]}, "spec": {}},
          {"kind": "Pod", "metadata": {"name": "runner-abc-1", "ownerReferences": [{"kind": "ReplicaSet", "name": "runner-abc", "controller": true}]},
           "spec": {"volumes": [{"name": "d", "persistentVolumeClaim": {"claimName": "data-gitea-0"}}]}},
          {"kind": "Deployment", "metadata": {"name": "unrelated"}, "spec": {"replicas": 1, "template": {"spec": {"volumes": [{"persistentVolumeClaim": {"claimName": "other"}}]}}}},
          {"kind": "StatefulSet", "metadata": {"name": "gitea-x"}, "spec": {"replicas": 1, "template": {"spec": {}}, "volumeClaimTemplates": [{"metadata": {"name": "data"}}]}}
        ]}
        J
          ;;
          "-n myapp get statefulset myapp-db -o json") cat <<'J'
        {"spec": {"template": {"spec": {"containers": [{"image": "postgres:17-alpine", "env": [{"name": "POSTGRES_USER", "value": "app"}, {"name": "POSTGRES_DB", "value": "appdb"}]}]}}}}
        J
          ;;
          "-n myapp get deployments,statefulsets -o json") cat <<'J'
        {"items": [
          {"kind": "StatefulSet", "metadata": {"name": "myapp-db"}, "spec": {"replicas": 1, "template": {"spec": {"containers": [{"env": [{"name": "POSTGRES_PASSWORD", "valueFrom": {"secretKeyRef": {"name": "myapp-db", "key": "password"}}}]}]}}}},
          {"kind": "Deployment", "metadata": {"name": "myapp", "annotations": {"argocd.argoproj.io/tracking-id": "myapp:apps/Deployment:myapp/myapp"}},
           "spec": {"replicas": 1, "template": {"spec": {"containers": [{"env": [{"name": "DB_PASSWORD", "valueFrom": {"secretKeyRef": {"name": "myapp-db", "key": "password"}}}]}]}}}},
          {"kind": "Deployment", "metadata": {"name": "web"}, "spec": {"replicas": 1, "template": {"spec": {"containers": [{"env": []}]}}}}
        ]}
        J
          ;;
          *"get pods -o json"*) echo '{"items": []}' ;;
          *"jsonpath={.status.lastManualSync}"*) sed -n 's/.*manual: "\(.*\)".*/\1/p' "$HOME/applied" ;;
          *"jsonpath={.status.phase}"*) echo Succeeded ;;
          *jsonpath*) ;;
          "apply -f -") cat >> "$HOME/applied" ;;
        esac
        exit 0
      '';
      t = import ../modules/nixos/cluster/app-backups-tools.nix {
        inherit pkgs kubectl;
      };
    in
    testLib.mkSandboxTest {
      name = "restore-tools";
      setup = "cd $HOME";
      runtimeInputs = [
        t.restore
        t.restoreDb
        pkgs.gnugrep
      ];
      steps = [
        {
          desc = "nixlab restore runs";
          succeed = "nixlab-restore gitea/data-gitea-0 --yes >/dev/null";
        }
        {
          desc = "it stops the chart's StatefulSet (its volumeClaimTemplates volume) and the Deployment whose pod mounts it, and only those";
          succeed = ''
            grep -cx -- '-n gitea scale statefulset/gitea --replicas=0' calls >/dev/null &&
            grep -cx -- '-n gitea scale deployment/runner --replicas=0' calls >/dev/null &&
            ! grep -q 'unrelated\|gitea-x' calls
          '';
        }
        {
          desc = "it suspends the app's Flux Kustomization meanwhile, and resumes it with the apps";
          succeed = ''
            grep -c -- '-n flux-system patch kustomization gitea .*"suspend":true' calls >/dev/null &&
            grep -c -- '-n flux-system patch kustomization gitea .*"suspend":false' calls >/dev/null &&
            grep -cx -- '-n gitea scale statefulset/gitea --replicas=1' calls >/dev/null &&
            grep -cx -- '-n gitea scale deployment/runner --replicas=2' calls >/dev/null
          '';
        }
        {
          desc = "the restore replaces the volume's contents (files newer than the backup go)";
          succeed = "grep -c 'enableFileDeletion: true' applied >/dev/null && grep -c 'destinationPVC: data-gitea-0' applied >/dev/null";
        }
        {
          desc = "nixlab restore-db runs";
          succeed = ": > calls; : > applied; nixlab-restore-db myapp/myapp-db --yes >/dev/null";
        }
        {
          desc = "it stops the apps reading the database's Secret (not the database), pausing Argo CD for them, and starts them again";
          succeed = ''
            grep -cx -- '-n myapp scale deployment/myapp --replicas=0' calls >/dev/null &&
            grep -cx -- '-n myapp scale deployment/myapp --replicas=1' calls >/dev/null &&
            ! grep -q 'scale statefulset/myapp-db\|deployment/web' calls &&
            grep -c -- '-n argocd annotate application myapp argocd.argoproj.io/skip-reconcile=true' calls >/dev/null &&
            grep -c -- '-n argocd annotate application myapp argocd.argoproj.io/skip-reconcile-' calls >/dev/null
          '';
        }
        {
          desc = "it restores the newest dump from <name>-dumps as the database's user, into its database";
          succeed = "grep -c 'claimName: myapp-db-dumps' applied >/dev/null && grep -c 'pg_restore --clean --if-exists --no-owner' applied >/dev/null && grep -c 'value: \"appdb\"' applied >/dev/null && grep -c 'image: postgres:17-alpine' applied >/dev/null";
        }
      ];
    };
  # The bootstrap's first Longhorn sync, its jq program run on the rendered
  # Application: the operation must carry the app's sync options (the
  # namespace gets created) and its retry (a failure isn't final).
  bootstrap-longhorn-sync =
    let
      inherit ((master labs.default).systemd.services.argocd-bootstrap) script;
      program = lib.head (lib.splitString "' \\" (lib.last (lib.splitString "jq -c '" script)));
    in
    testLib.mkSandboxTest {
      name = "bootstrap-longhorn-sync";
      runtimeInputs = with pkgs; [
        jq
        yq-go
      ];
      setup = ''
        yq -o json ${labs.default.nixidyEnv.environmentPackage}/apps/Application-longhorn.yaml > app.json
        jq -c ${lib.escapeShellArg program} app.json > op.json
      '';
      steps = [
        {
          desc = "it creates the namespace";
          succeed = "jq -e '.operation.sync.syncOptions | index(\"CreateNamespace=true\")' op.json";
        }
        {
          desc = "it retries without giving up";
          succeed = "jq -e '.operation.retry.limit == -1' op.json";
        }
        {
          desc = "it syncs the rendered branch";
          succeed = "jq -e '.operation.sync.revision == \"k8s-rendered\"' op.json";
        }
      ];
    };
  # Replacing the age key (two steps; the old one goes only once pushed).
  # add-node, upgrade, status, doctor (tests/lifecycle.nix).
  tool-lifecycle = import ./lifecycle.nix { inherit pkgs testLib tools; };
  # nix run .#status with nodes (the test vars): a node with continuous
  # deploys shows its last deployed commit, one without shows nothing more.
  tool-status =
    let
      inherit ((mkTools { vars = baseVars; })) status;
      # The master's kubectl: backup CronJobs, and (with FAIL_PODS set) a
      # query that fails.
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          "get crd"*) ;;
          "get cronjobs"*)
            echo "longhorn-system backup-daily 2026-11-29T03:00:12Z 0 3 * * *"
            echo "longhorn-system backup-offsite-copy <none> 0 5 * * *"
            echo "myapp myapp-db-dump 2026-11-29T02:00:05Z 0 2 * * *"
            echo "dns ddns 2026-11-29T03:05:00Z */5 * * * *"
            ;;
          "get pods"*)
            if [ -n "''${FAIL_PODS:-}" ]; then echo "The connection to the server was refused" >&2; exit 1; fi
            echo "myapp myapp-x 1/1 Running 0 1d"
            ;;
        esac
      '';
      ssh = pkgs.writeShellScriptBin "fake-ssh" ''
        cmd="''${@: -1}"; host="''${@: -2:1}"
        case "$cmd" in
          *nixos-upgrade*)
            printf 'success Thu 2026-11-26 03:30:00 UTC\n0\n'
            printf 'system-42-link /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos-system-x-26.05 26.05.20261120.abcdef (Yarara)\n'
            if [[ "$host" == *tmaster* ]]; then printf 'abcdef1234567890 done\n'; fi
            ;;
          'bash -s') PATH=${kubectl}/bin:$PATH ${pkgs.bash}/bin/bash -s; exit $? ;;
        esac
        exit 0
      '';
    in
    testLib.mkSandboxTest {
      name = "status";
      runtimeInputs = [
        status
        pkgs.gnugrep
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_SSH=${ssh}/bin/fake-ssh";
      steps = [
        {
          desc = "a node with continuous deploys: its last commit and the result";
          succeed = "nixlab-status > out.txt 2>&1; grep -cE '^ +deployed abcdef1 [(]done[)]$' out.txt >/dev/null";
        }
        {
          desc = "only for that node";
          succeed = "[ \"$(grep -c deployed out.txt)\" = 1 ]";
        }
        {
          desc = "each node's NixOS generation";
          succeed = "grep -cE '^ +NixOS 26.05.20261120.abcdef [(]Yarara[)], generation 42, running aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos-system-x-26.05$' out.txt >/dev/null";
        }
        {
          desc = "the backup CronJobs' last success: Longhorn's, the off-site copy, the dumps (not other CronJobs)";
          succeed = "grep -cE '^longhorn-system +backup-daily +2026-11-29T03:00:12Z' out.txt >/dev/null && grep -cE 'backup-offsite-copy +<none>' out.txt >/dev/null && grep -cE '^myapp +myapp-db-dump ' out.txt >/dev/null && ! grep -q ddns out.txt";
        }
        {
          desc = "a kubectl query that fails is an error and the exit status, not \"none\"";
          succeed = "! FAIL_PODS=1 nixlab-status > fail.txt 2>&1 && grep -c 'ERROR: kubectl get pods -A --no-headers: The connection to the server was refused' fail.txt >/dev/null && ! sed -n '/Pods not running/,$p' fail.txt | grep -qx none";
        }
        {
          desc = "and a working one isn't";
          succeed = "nixlab-status >/dev/null 2>&1";
        }
      ];
    };
  # move-app with a catalog app (its runtime is in vars.nix, not apps/):
  # the data moves, to where its node keeps a DynamicUser service's state,
  # and it prints what to set.
  tool-move-app-catalog =
    let
      data = pkgs.writeText "apps.json" (
        builtins.toJSON {
          native = { };
          kubernetes.uptime-kuma = {
            namespace = "uptime-kuma";
            volumes = [
              {
                path = "/var/lib/uptime-kuma";
                claim = "uptime-kuma-var-lib-uptime-kuma";
              }
            ];
            nativeDirs."/var/lib/uptime-kuma" = "/var/lib/private/uptime-kuma";
          };
        }
      );
      recordingSsh = pkgs.writeShellScriptBin "fake-ssh" ''echo "$@" >> "$HOME/ssh.log"; cat >/dev/null'';
    in
    testLib.mkSandboxTest {
      name = "move-app-catalog";
      runtimeInputs = [
        (mkTools { vars = lib.recursiveUpdate templateVars { apps.uptime-kuma.enable = true; }; }).move-app
        pkgs.gnugrep
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${data} NIXLAB_SSH=${recordingSsh}/bin/fake-ssh";
      steps = [
        {
          desc = "a catalog app moves without an app file";
          succeed = "nixlab-move-app uptime-kuma native --node box > out.txt";
        }
        {
          desc = "its data goes where its node keeps it";
          succeed = "grep -cF 'd=/persist/var/lib/private/uptime-kuma;' $HOME/ssh.log >/dev/null";
        }
        {
          desc = "it says what to set in vars.nix";
          succeed = "grep -cF 'apps.uptime-kuma = { ...; runtime = \"native\"; node = \"box\"; };' out.txt >/dev/null";
        }
        {
          desc = "an app that's neither in apps/ nor the catalog is refused";
          succeed = "! nixlab-move-app nope native --node box 2>err.txt && grep -c 'catalog app' err.txt >/dev/null";
        }
      ];
    };
  # nix run .#routes, on the native-apps lab's render (a native app, a
  # NixOS-module one, and one on Kubernetes).
  tool-routes =
    let
      dataOf =
        lab:
        pkgs.writeText "apps.json" (
          builtins.toJSON (
            import ../lib/build/apps-data.nix {
              inherit lib;
              inherit (lab.nixidyEnv) config;
            }
          )
        );
      data = dataOf labs.native-apps;
      apps =
        { nixlab, charts, ... }:
        lib.mkMerge [
          (nixlab.app {
            name = "nat";
            port = 8081;
            image = "x";
            state."/data" = "1Gi";
            runtime = "native";
            node = "tmaster";
          })
          (nixlab.webApp {
            name = "vol";
            image = "x";
            port = 80;
            storage."/data" = "1Gi";
          })
          # A chart's StatefulSet: its volume comes from a claim template.
          (nixlab.chartApp {
            name = "sts";
            chart = charts.metallb.metallb;
            host = "sts.yourdomain.example.com";
            backupClaims = [ "data-sts-0" ];
            extraResources = [
              {
                apiVersion = "apps/v1";
                kind = "StatefulSet";
                metadata = {
                  name = "sts";
                  namespace = "sts";
                };
                spec.volumeClaimTemplates = [ { metadata.name = "data"; } ];
              }
            ];
          })
        ];
      # Per-app backups off: nothing is backed up, whatever the app.
      off = dataOf (mkTestLab {
        overrides.nodes.tmaster.address = "192.168.1.10";
        extraAppModules = [ apps ];
      });
      on = dataOf (mkTestLab {
        overrides = {
          nodes.tmaster.address = "192.168.1.10";
          backups = {
            target = "s3://homelab-backup@auto/longhorn";
            s3Endpoint = "https://r2.example.com";
            apps.enable = true;
          };
        };
        extraAppModules = [ apps ];
      });
    in
    testLib.mkSandboxTest {
      name = "routes";
      runtimeInputs = [
        tools.routes
        pkgs.jq
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${data}";
      steps = [
        {
          desc = "a native app: its host, the node it runs on, its data backed up";
          succeed = "nixlab-routes | grep -E '^whoami.yourdomain.example.com +whoami +node tmaster +1 volume[(]s[)], backed up' >/dev/null";
        }
        {
          desc = "an app on Kubernetes";
          succeed = "nixlab-routes | grep -E '^k8sapp.yourdomain.example.com +k8sapp +kubernetes +-' >/dev/null";
        }
        {
          desc = "--json for scripts";
          succeed = "[ \"$(nixlab-routes --json | jq -r '.[] | select(.app == \"kuma\") | .node')\" = tmaster ]";
        }
        {
          desc = "per-app backups off: native and Kubernetes volumes show as not backed up";
          succeed = "NIXLAB_APPS_DATA=${off} nixlab-routes > out; grep -E '^nat[.].* NOT backed up' out && grep -E '^vol[.].* NOT backed up' out && ! grep -E ', backed up' out";
        }
        {
          desc = "a chart's StatefulSet volume (backupClaims) counts, and is backed up with backups on";
          succeed = "NIXLAB_APPS_DATA=${on} nixlab-routes > out; grep -E '^sts[.].* 1 volume[(]s[)], backed up' out && grep -E '^vol[.].* 1 volume[(]s[)], backed up' out";
        }
      ];
    };
  tool-rekey = import ./rekey.nix {
    inherit pkgs testLib;
    tools = {
      inherit (tools) init secrets;
      inherit ((mkTools { vars = baseVars; })) rekey;
    };
  };
  # An existing lab's migration to the cluster's own age key.
  tool-split-key = import ./split-key.nix {
    inherit pkgs testLib;
    inherit (tools) secrets;
  };
  # Backups of volumes that no longer exist: old ones go once confirmed,
  # recent ones (a rebuild's) and live volumes' stay.
  longhorn-prune-backups =
    let
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          *"get volumes.longhorn.io"*) echo '{"items":[{"metadata":{"name":"pvc-live"}}]}' ;;
          *"get backupvolumes.longhorn.io"*) cat <<J
        {"items":[
          {"metadata":{"name":"pvc-live-aaaa"},"status":{"lastBackupAt":"2020-01-01T00:00:00Z"}},
          {"metadata":{"name":"pvc-gone-bbbb"},"status":{"lastBackupAt":"2020-01-01T02:00:00.123Z"}},
          {"metadata":{"name":"pvc-rebuilt-cccc"},"status":{"lastBackupAt":"$(date -u -d '-1 day' +%Y-%m-%dT%H:%M:%SZ)"}},
          {"metadata":{"name":"pvc-going-dddd","deletionTimestamp":"2020-01-01T00:00:00Z"},"status":{"lastBackupAt":"2020-01-01T00:00:00Z"}}
        ]}
        J
          ;;
          *delete*) echo "$*" >> deleted ;;
        esac
      '';
    in
    testLib.mkSandboxTest {
      name = "longhorn-prune-backups";
      runtimeInputs = [
        (import ../modules/nixos/cluster/longhorn-prune.nix { inherit pkgs kubectl; })
        pkgs.gnugrep
      ];
      steps = [
        {
          desc = "it lists the old backup of a deleted volume";
          succeed = "echo n | nixlab-longhorn-prune-backups > out; grep -c 'pvc-gone-bbbb' out >/dev/null";
        }
        {
          desc = "declined: nothing deleted";
          succeed = "[ ! -e deleted ]";
        }
        {
          desc = "with --yes, only the old orphan goes";
          succeed = "nixlab-longhorn-prune-backups --yes >/dev/null && [ \"$(cat deleted)\" = '-n longhorn-system delete backupvolumes.longhorn.io pvc-gone-bbbb --wait=false' ]";
        }
        {
          desc = "a live volume's backups and a recent orphan stay";
          fail = "grep -qE 'pvc-live|pvc-rebuilt|pvc-going' deleted";
        }
        {
          desc = "--older-than 0 takes the recent orphan too";
          succeed = "rm deleted; nixlab-longhorn-prune-backups --older-than 0 --yes >/dev/null && grep -c pvc-rebuilt-cccc deleted >/dev/null && ! grep -q pvc-live deleted";
        }
      ];
    };
  # docs/cli.md, generated from the commands (tools/cli.nix): every node
  # command shows with per-app backups, Longhorn backups and Nextcloud on.
  cli-reference = cliReferencePage;
  # The page in docs/ is that one (regenerate: see its first lines).
  cli-docs = pkgs.runCommand "cli-docs" { } ''
    diff -u ${../docs/cli.md} ${cliReferencePage} || { echo "docs/cli.md is out of date: nix build .#checks.x86_64-linux.cli-reference -o result && cp result docs/cli.md"; exit 1; }
    touch $out
  '';
  # docs/catalog.md, generated from catalog/ (catalog/page.nix).
  catalog-reference = catalogPage;
  catalog-docs = pkgs.runCommand "catalog-docs" { } ''
    diff -u ${../docs/catalog.md} ${catalogPage} || { echo "docs/catalog.md is out of date: nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md"; exit 1; }
    touch $out
  '';
  # nixlab <command> runs nixlab-<command>; help lists them; old names stay.
  cli = testLib.mkSandboxTest {
    name = "cli";
    runtimeInputs = [
      tools.nixlab
      tools.wake
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "nixlab help lists every command";
        succeed = "nixlab help > out && for c in init doctor install add-node netboot reinstall unlock wake upgrade status new-app move-app add-wg-user secrets rekey render update; do grep -qE \"^  $c \" out || exit 1; done";
      }
      {
        desc = "no command: the list";
        succeed = "nixlab | grep -c 'nixlab <command>' >/dev/null";
      }
      {
        desc = "a command's --help: its usage";
        succeed = "nixlab rekey --help | grep -c '^Usage: nixlab rekey' >/dev/null";
      }
      {
        desc = "an unknown command is refused";
        succeed = "! nixlab nosuch 2>err && grep -c 'no command' err >/dev/null";
      }
      {
        desc = "nixlab wake runs nixlab-wake (same exit code)";
        succeed = "set +e; nixlab wake >/dev/null 2>&1; a=$?; nixlab-wake >/dev/null 2>&1; b=$?; [ $a = 2 ] && [ $a = $b ]";
      }
    ];
  };
  tool-install = import ./install.nix {
    inherit pkgs testLib;
    inherit ((mkTools { vars = baseVars; })) install;
  };
  # The template's placeholder SSH key: install refuses, before touching anything.
  tool-install-placeholder-key = testLib.mkSandboxTest {
    name = "install-placeholder-key";
    runtimeInputs = [
      (mkTools {
        vars = baseVars // {
          inherit (templateVars) clusterSshKey;
        };
      }).install
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "install refuses the placeholder key, and says how to fix it";
        succeed = "! nixlab-install tmaster root@10.0.0.9 --dry-run 2> err; grep -q \"still the template's placeholder\" err && grep -q 'id_ed25519.pub' err";
      }
    ];
  };
  # The template's example names nodes apart from their hostnames, and a
  # node may get encrypt = true after init ran: the tools take either name,
  # and a rerun of init adds the disk passphrase.
  tool-node-names =
    let
      renamed = mkTools {
        secretsData = templateSecretsData;
        vars = baseVars // {
          nodes = renamedNodes.replace.nodes // {
            master = renamedNodes.replace.nodes.master // {
              wakeOnLan = {
                interface = "enp1s0";
                mac = "aa:bb:cc:dd:ee:ff";
              };
            };
          };
        };
      };
    in
    testLib.mkSandboxTest {
      name = "node-names";
      runtimeInputs = [
        tools.init
        renamed.unlock
        renamed.install
        renamed.reinstall
        renamed.wake
        pkgs.sops
        pkgs.gnugrep
      ];
      setup = "cp -r ${../template} repo && chmod -R u+w repo && cd repo";
      steps = [
        {
          desc = "init, before any node is encrypted";
          succeed = "printf 'pw-test-1\\npw-test-1\\n' | nixlab-init >/dev/null";
        }
        {
          desc = "no disk passphrase yet";
          fail = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d --extract '[\"disk_encryption_passphrase\"]' secrets.yaml >/dev/null 2>&1";
        }
        {
          desc = "a rerun of init, now with an encrypted node, adds it";
          succeed = "${renamed.init}/bin/nixlab-init </dev/null | grep -c 'added disk_encryption_passphrase' >/dev/null && SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d --extract '[\"disk_encryption_passphrase\"]' secrets.yaml | grep -cE '^[0-9a-f]{64}$' >/dev/null";
        }
        {
          desc = "unlock takes the hostname";
          succeed = "nixlab-unlock mymaster --dry-run | grep -c \"master's boot stage\" >/dev/null";
        }
        {
          desc = "install takes the hostname";
          succeed = "nixlab-install mymaster root@192.0.2.1 --dry-run | grep -c 'repo#master ' >/dev/null";
        }
        {
          desc = "reinstall takes the hostname (the only master: refused without --new-cluster)";
          succeed = "! nixlab-reinstall mymaster --dry-run 2>err && grep -c 'only master' err >/dev/null";
        }
        {
          desc = "wake takes the hostname";
          succeed = "nixlab-wake mymaster 2>&1 | grep -vc 'no wakeOnLan' >/dev/null";
        }
      ];
    };
  # Remote unlock of an encrypted node (tmaster encrypted here).
  tool-unlock = import ./unlock.nix {
    inherit pkgs testLib;
    inherit ((mkTools { vars = lib.recursiveUpdate baseVars { nodes.tmaster.encrypt = true; }; }))
      unlock
      ;
  };
  # The remote reinstall (a stub installer image: the real one is big).
  tool-reinstall = import ./reinstall.nix {
    inherit pkgs testLib;
    inherit
      (
        (mkTools {
          vars = baseVars;
          installerImage =
            pkgs.runCommand "installer-stub" { }
              "mkdir $out && touch $out/bzImage $out/initrd && echo init=/stub > $out/cmdline";
        })
      )
      reinstall
      ;
  };
  # --new-cluster with per-app backups: back everything up first, restore it
  # into the new cluster as of then.
  tool-reinstall-new-cluster = testLib.mkSandboxTest {
    name = "reinstall-new-cluster";
    runtimeInputs = [
      (mkTools {
        vars = lib.recursiveUpdate baseVars {
          backups = {
            target = "s3://homelab-backup@auto/longhorn";
            s3Endpoint = "https://r2.example.com";
            apps.enable = true;
          };
        };
        installerImage =
          pkgs.runCommand "installer-stub" { }
            "mkdir $out && touch $out/bzImage $out/initrd && echo init=/stub > $out/cmdline";
      }).reinstall
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "every volume is backed up before the old cluster goes, Nextcloud's dump included";
        succeed = "nixlab-reinstall tmaster --new-cluster --dry-run | grep -c 'back up every volume now (per-app backups, and Nextcloud' >/dev/null";
      }
      {
        desc = "and restored into the new cluster as of that time (its first backups are of empty volumes)";
        succeed = "nixlab-reinstall tmaster --new-cluster --dry-run | grep -c 'nixlab-restore-all --as-of' >/dev/null";
      }
    ];
  };
  # An encrypted node: the passphrase from secrets.yaml formats the disk.
  tool-install-encrypted = testLib.mkSandboxTest {
    name = "install-encrypted";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars { nodes.tworker.encrypt = true; }; }).install
    ]
    ++ (with pkgs; [
      age
      sops
      gnugrep
    ]);
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      mkdir -p $HOME/.config/sops/age && age-keygen -o $HOME/.config/sops/age/keys.txt 2>/dev/null
    '';
    steps = [
      {
        desc = "no recovery passphrase in secrets.yaml: refused";
        fail = "nixlab-install tworker root@10.0.0.9 --dry-run >/dev/null 2>&1";
      }
      {
        desc = "with one";
        succeed = "printf 'disk_encryption_passphrase: test-passphrase\\n' | sops -e --age \"$(age-keygen -y $HOME/.config/sops/age/keys.txt)\" --input-type yaml --output-type yaml /dev/stdin > secrets.yaml";
      }
      {
        desc = "it formats the disk with it (only in the installer's /tmp)";
        succeed = "nixlab-install tworker root@10.0.0.9 --dry-run | grep -c -- '--disk-encryption-keys /tmp/disk.key ' >/dev/null";
      }
      {
        desc = "and enrolls the TPM before rebooting";
        succeed = "nixlab-install tworker root@10.0.0.9 --dry-run | grep -c 'TPM enrolled to unlock it' >/dev/null";
      }
      {
        desc = "an unencrypted node doesn't need a passphrase";
        succeed = "nixlab-install tmaster root@10.0.0.9 --dry-run | grep -vc -- --disk-encryption-keys >/dev/null";
      }
    ];
  };

  vm-cluster = import ./vm/cluster.nix { inherit pkgs mkTestLab testLib; };
  # NixOS VM test: every layer off; k3s alone deploys an app (tests/vm/minimal.nix).
  vm-minimal = import ./vm/minimal.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      allLayersOff
      ;
  };
  # NixOS VM test: single sign-on end to end, with a WireGuard client VM
  # (tests/vm/sso.nix).
  vm-sso = import ./vm/sso.nix {
    inherit pkgs mkTestLab testLib;
    overrides = ssoVmOverrides;
  };
  # NixOS VM test: three masters, no mDNS, losing one (tests/vm/ha.nix).
  vm-ha = import ./vm/ha.nix {
    inherit pkgs mkTestLab testLib;
    overrides = haOverrides;
  };
  # A master and a worker: cross-node pod traffic, Services, DNS, kubelet.
  vm-multinode = import ./vm/multinode.nix {
    inherit pkgs mkTestLab testLib;
    overrides = multinodeOverrides;
  };
  # NixOS VM test: a Longhorn backup to NFS, restored into a new volume
  # (tests/vm/longhorn.nix).
  vm-longhorn = import ./vm/longhorn.nix {
    inherit pkgs mkTestLab testLib;
    overrides = longhornVmOverrides;
  };
  # NixOS VM test: `nix run .#install` installs a blank machine over SSH
  # (tests/vm/install.nix).
  vm-install = import ./vm/install.nix {
    inherit pkgs mkTestLab testLib;
    overrides = installVmOverrides;
    inherit ((mkTools { vars = lib.recursiveUpdate baseVars installVmOverrides; })) install;
  };
  # The same, for an encrypted node on a machine with a TPM.
  vm-install-encrypted = import ./vm/install.nix {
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
  vm-gateway = import ./vm/gateway.nix {
    inherit pkgs mkTestLab testLib;
    overrides = gatewayVmOverrides;
    extraAppModules = [ gatewayVmApp ];
  };
  # A fresh cluster bootstrapping every layer through Argo CD, from git.
  vm-bootstrap = import ./vm/bootstrap.nix {
    inherit pkgs mkTestLab testLib;
    inherit (bootstrapVm) overrides extraAppModules;
  };
  vm-move-app = import ./vm/move-app.nix {
    inherit
      pkgs
      mkTestLab
      mkTools
      testLib
      ;
    # The same lab with the app on Kubernetes or native (the master: the
    # test network's only machine, .1).
    labArgs = runtime: {
      secretsFile = ./vm/secrets.yaml;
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
  vm-status-page = import ./vm/status-page.nix {
    inherit pkgs mkTestLab testLib;
    inherit (statusPageVm) overrides extraAppModules;
  };
  vm-native-monitoring = import ./vm/native-monitoring.nix {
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
  vm-auth = import ./vm/auth.nix {
    inherit pkgs mkTestLab testLib;
    inherit (authVm) overrides extraAppModules;
  };
  vm-tunnel = import ./vm/tunnel.nix {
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
  vm-native-vpn = import ./vm/native-vpn.nix {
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
  vm-no-kubernetes = import ./vm/no-kubernetes.nix {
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
  vm-devices = import ./vm/devices.nix {
    inherit pkgs mkTestLab testLib;
    overrides = allLayersOff // {
      nodes.tmaster.address = "192.168.1.1";
    };
  };
  vm-compose-native = import ./vm/compose-native.nix {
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
  vm-catalog-1 = import ./vm/catalog.nix {
    inherit pkgs mkTestLab testLib;
    name = "catalog-1";
    apps = [
      "jellyfin"
      "vaultwarden"
      "uptime-kuma"
      "forgejo"
    ];
  };
  vm-compose-app = import ./vm/compose-app.nix {
    inherit pkgs mkTestLab testLib;
    overrides = allLayersOff;
  };
  vm-nas-app = import ./vm/nas-app.nix { inherit pkgs mkTestLab testLib; };
  vm-no-kubernetes-multi = import ./vm/no-kubernetes-multi.nix { inherit pkgs mkTestLab testLib; };
  vm-exposure = import ./vm/exposure.nix { inherit pkgs mkTestLab testLib; };
  vm-native-app = import ./vm/native-app.nix {
    inherit pkgs mkTestLab testLib;
    inherit (nativeAppVm) overrides extraAppModules;
  };
  # Switching GitOps engines on a running cluster, both ways (tests/vm/gitops-switch.nix).
  # Switching the gateway on a running cluster, both ways (tests/vm/gateway-switch.nix).
  vm-gateway-switch = import ./vm/gateway-switch.nix {
    inherit pkgs mkTestLab testLib;
    labArgs = impl: {
      secretsFile = ./vm/secrets.yaml;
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
  vm-gitops-switch = import ./vm/gitops-switch.nix {
    inherit pkgs mkTestLab testLib;
    labArgs = engine: {
      secretsFile = ./vm/secrets.yaml;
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
            image = import ./vm/image-ref.nix "vm-app-backups" "alpine";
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
  vm-flux-bootstrap = import ./vm/bootstrap.nix {
    inherit pkgs mkTestLab testLib;
    inherit (variants.flux-bootstrap-vm) overrides extraAppModules;
    engine = "flux";
  };
  vm-cilium-bootstrap = import ./vm/bootstrap.nix {
    inherit pkgs mkTestLab testLib;
    inherit (variants.cilium-bootstrap-vm) overrides extraAppModules;
    name = "vm-cilium-bootstrap";
  };
  # Upgrading from the previous release: its render, then the current one over it.
  vm-upgrade = import ./vm/upgrade.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      inputs
      allLayersOff
      ;
    labArgs = testLabArgs { };
  };
  # NixOS VM test: monitoring on the real master, alerts delivered to a
  # stand-in webhook (tests/vm/monitoring.nix).
  # NixOS VM test: the UPS shuts the cluster down in order (tests/vm/power.nix).
  vm-power = import ./vm/power.nix { inherit pkgs mkTestLab testLib; };
  # NixOS VM test: remote access over Tailscale (against Headscale), the LAN
  # reached through the master (tests/vm/tailscale.nix).
  vm-tailscale = import ./vm/tailscale.nix { inherit pkgs mkTestLab testLib; };
  # NixOS VM test: the NAS (ZFS mirror, SMB, NFS, snapshots) (tests/vm/nas.nix).
  vm-nas = import ./vm/nas.nix { inherit pkgs mkTestLab testLib; };
  # NixOS VM test: a per-app backup to S3 (rclone serve s3), and a restore
  # (tests/vm/app-backups.nix).
  vm-app-backups = import ./vm/app-backups.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      appBackupsVm
      ;
  };
  # The ready-made installer's pairing (tools/installer-pairing.nix), what
  # `nixlab start` relies on: found by mDNS, the code on screen, keys only after.
  vm-pairing = import ./vm/pairing.nix { inherit pkgs; };
  # The ready-made installer's USB image builds (its own CI job: it's big).
  installer-iso = import ../tools/installer-iso.nix { inherit pkgs; };
  vm-netboot = import ./vm/netboot.nix {
    inherit pkgs mkTools;
    vars = baseVars;
  };
  vm-cold-restore = import ./vm/cold-restore.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      appBackupsVm
      ;
  };
  # NixOS VM test: the platform on one machine (profile = "single"), and
  # what it uses (tests/vm/single.nix).
  vm-single = import ./vm/single.nix {
    inherit
      pkgs
      mkTestLab
      testLib
      singleVm
      ;
  };
  vm-monitoring = import ./vm/monitoring.nix { inherit pkgs mkTestLab testLib; };
  vm-monitoring-full = import ./vm/monitoring.nix {
    inherit pkgs mkTestLab testLib;
    flavor = "full";
  };

  # docs/options/ matches the typed settings (modules/vars/options.nix).
  options-doc = pkgs.runCommand "options-doc" { } ''
    diff -ru ${../docs/options} ${import ../modules/vars/doc.nix { inherit pkgs; }} \
      || { echo "docs/options/ is out of date: rm -r docs/options && cp -r \"\$(nix build --print-out-paths .#options-doc)\" docs/options && chmod -R u+w docs/options"; exit 1; }
    touch $out
  '';

  # The monitoring alerts (nixlab's, and the light flavor's essentials): valid
  # PromQL, and promtool unit tests (synthetic metrics in, expected alerts out).
  monitoring-rules =
    pkgs.runCommand "monitoring-rules"
      {
        nativeBuildInputs = [ pkgs.prometheus.cli ];
        rules = builtins.toJSON (import ../modules/k8s/platform/core/monitoring-rules.nix);
        tests = builtins.toJSON (import ./promtool/monitoring-rules-test.nix);
        essentialRules = builtins.toJSON (
          import ../modules/k8s/platform/core/monitoring-rules-essential.nix {
            scrapeJobs = [
              "longhorn"
              "cert-manager"
            ];
          }
        );
        essentialTests = builtins.toJSON (import ./promtool/monitoring-rules-essential-test.nix);
        passAsFile = [
          "rules"
          "tests"
          "essentialRules"
          "essentialTests"
        ];
      }
      ''
        mkdir nixlab essential
        cp "$rulesPath" nixlab/rules.yaml; cp "$testsPath" nixlab/tests.yaml
        cp "$essentialRulesPath" essential/rules.yaml; cp "$essentialTestsPath" essential/tests.yaml
        for d in nixlab essential; do
          promtool check rules $d/rules.yaml
          (cd $d && promtool test rules tests.yaml)
        done
        touch $out
      '';
}
