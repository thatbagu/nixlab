# The test labs: a small fake homelab (two nodes, two VPN users, example
# secrets) and variants of it, each made with the same mkNixlab your real
# config uses (the template's vars.nix has only placeholders); the setups the
# VM tests start from; and helpers for reading a lab. tests/default.nix hands
# every name this returns to the test files that ask for it.
{
  pkgs,
  mkNixlab,
  mkFlake,
  mkTools,
  testLib,
}:

let
  inherit (pkgs) lib;

  # What lib/ no longer imports from modules/ itself (tests/nixlab-deps.nix):
  # handover, interfaces.
  nixlabDeps = import ./nixlab-deps.nix { inherit lib; };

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

  # The VM tests' own images by name (whoami: an app to route to).
  inherit (import ../lib/images.nix { inherit lib; }) testImages;
  # A node of vars.nix (its tags by its role); extra: more of its settings.
  mkNode =
    hostname: master: extra:
    {
      inherit hostname master;
      disk = "/dev/vda";
      tags = [
        "homelab"
        (if master then "master" else "worker")
      ];
    }
    // extra;

  # The fake homelab every variant starts from: your vars.nix (placeholders in
  # the template) with test nodes and VPN users in place of yours.
  baseVars = templateVars // {
    username = "ci";
    # Well-formed, not the template's placeholder (install refuses that); no
    # test logs in with it.
    clusterSshKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl ci-test";
    nodes = {
      tmaster = mkNode "tmaster" true { };
      tworker = mkNode "tworker" false { };
    };
    wireguardUsers = {
      alice = {
        ip = "10.0.100.2";
        group = "admin";
        publicKeySecret = "alice_wg_public_key";
        allowedIPs = "0.0.0.0/0";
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
      backup_prune_s3_access_key_id: "test"
      backup_prune_s3_secret_access_key: "test"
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
      extraCatalog ? null,
    }:
    {
      vars = lib.recursiveUpdate baseVars overrides // replace;
      inherit secretsFile;
      secretsDir = if secretsFile == testSecrets then ./secrets/k8s else ./vm/secrets/k8s;
      # The unit tests' secrets are fake and plaintext; the VM tests' are encrypted.
      allowUnencryptedSecrets = secretsFile == testSecrets;
      hardwareConfig = _: ../template/hosts/example/hardware-configuration.nix;
      inherit
        extraAppModules
        extraNixosModules
        extraSecrets
        extraCatalog
        ;
    };
  mkTestLab = args: mkNixlab (testLabArgs args);
  # Whether a lab renders (it isn't refused), and whether mkTestLab refuses
  # these arguments.
  renders = lab: (builtins.tryEval lab.nixidyEnv.environmentPackage.drvPath).success;
  refused = args: !(renders (mkTestLab args));
  # Whether a node's configuration (a NixOS config) is refused.
  hostRefused = config: !(builtins.tryEval config.system.build.toplevel.drvPath).success;
  # A VM test's lab, with the VM tests' encrypted secrets (vm/secrets.yaml).
  mkVmLab = args: mkTestLab ({ secretsFile = ./vm/secrets.yaml; } // args);

  # For the core-*.nix parity checks: one lab natively and the same lab on
  # Kubernetes (kubernetes.enable flipped). kubeTwin: a variant's twin;
  # twins: both as labs; catalogTwin: the catalog's, its apps as NixOS
  # images there (fresh: no native data to hand over); catalogKube: the
  # catalog lab's.
  kubeTwin = variant: lib.recursiveUpdate variant { overrides.kubernetes.enable = true; };
  twins = variant: {
    native = mkTestLab variant;
    kube = mkTestLab (kubeTwin variant);
  };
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
  catalogKube = mkTestLab (catalogTwin variants.catalog);
  # What a core module (modules/core/<name>) computes its interface from.
  coreInputs = lab: {
    inherit (lab.vars._nixlab) derived;
    nixidy = lab.nixidyEnv.config;
    userVars = lab.vars;
  };
  # Every implementation of core module `core` (modules/core/<dir>, `what`
  # in the messages) provides its whole interface, and the runtime picks
  # one: of (its values for a lab) is Kubernetes' for kube, native's for
  # native.
  coreParity =
    {
      core,
      what,
      dir,
      of,
      kube,
      native,
    }:
    [
      (testLib.is (lib.all (impl: lib.all (f: impl ? ${f}) core.interface) (
        lib.attrValues core.implementations
      )) "every ${what} implementation provides the whole interface (core/${dir}/default.nix)")
      (testLib.is (
        (of kube).name == core.implementations.kubernetes.name
        && (of native).name == core.implementations.native.name
      ) "the runtime picks the implementation: Kubernetes, or natively")
    ];

  # A lab's node as a VM test machine (a module; memory, cores and diskSize
  # as virtualisation's). The VM replaces the disko layout: /persist gets its
  # own disk like on a real node (/dev/vdb, persist MiB; extraDisks come
  # after it), where k3s' datastore and images live (impermanence). The
  # published test-only key (vm/secrets.yaml is encrypted to it) goes where
  # real nodes keep theirs, before sops-nix decrypts anything (sops-nix
  # refuses a key file in the Nix store). images: preloaded into k3s, with
  # its own (the VMs have no internet). unsafeCache: QEMU ignores the
  # guest's flushes to /persist (cache=unsafe; nothing outlives the test),
  # so etcd's fsyncs and k3s' image imports don't wait for the runner's disk
  # (a slow fsync stalls etcd until k3s loses its lease). On by default for
  # a node that runs k3s; false for a test where data surviving on /persist
  # is the point. A clean shutdown still writes everything back (QEMU
  # flushes when it exits), only a host crash would lose it.
  vmNode =
    lab: name:
    {
      memory ? 2048,
      persist ? 2048,
      cores ? null,
      diskSize ? null,
      extraDisks ? [ ],
      images ? null,
      unsafeCache ? null,
    }:
    { config, ... }:
    let
      unsafe = if unsafeCache == null then config.services.k3s.enable else unsafeCache;
    in
    {
      imports = lab.modulesFor name;
      virtualisation = {
        memorySize = memory;
        emptyDiskImages = [
          {
            size = persist;
            driveConfig.driveExtraOpts = lib.optionalAttrs unsafe { cache = "unsafe"; };
          }
        ]
        ++ extraDisks;
        fileSystems."/persist" = {
          device = "/dev/vdb";
          fsType = "ext4";
          autoFormat = true;
          neededForBoot = true;
        };
      }
      // lib.optionalAttrs (cores != null) { inherit cores; }
      // lib.optionalAttrs (diskSize != null) { inherit diskSize; };
      system.activationScripts = {
        vmTestAgeKey.text = ''
          install -D -m 0400 ${./vm/age-key.txt} /persist/etc/sops-nix/keys.txt
        '';
        setupSecrets.deps = [ "vmTestAgeKey" ];
        setupSecretsForUsers.deps = [ "vmTestAgeKey" ];
      };
    }
    // lib.optionalAttrs (images != null) {
      services.k3s.images = [ pkgs.k3s.passthru.airgap-images ] ++ images;
    };

  # The master alone, at a fixed address (replace.nodes.tmaster).
  soloMaster = address: mkNode "tmaster" true { inherit address; };
  # One machine with the whole platform (profile = "single").
  singleNode = {
    overrides.profile = "single";
    replace.nodes.tmaster = soloMaster "192.168.1.50";
  };
  # One machine without Kubernetes (with soloMaster): no Cloudflare (the
  # internal CA) and no Pi-hole.
  nativeSingle = {
    profile = "single";
    kubernetes.enable = false;
    cloudflare.enable = false;
    pihole.enable = false;
  };
  # whoami as a web app (on port 80); extra: more of its settings.
  whoamiApp =
    nixlab: name: extra:
    nixlab.webApp (
      {
        inherit name;
        image = testImages.whoami;
        port = 80;
      }
      // extra
    );
  # An app behind the login and one without.
  authApps =
    { lib, nixlab, ... }:
    lib.mkMerge [
      (whoamiApp nixlab "private" { auth = true; })
      (whoamiApp nixlab "public" { })
    ];
  # whoami as a native app on the master, at port; extra: more of its
  # settings.
  nativeApp =
    nixlab: name: port: extra:
    nixlab.app (
      {
        inherit name port;
        image = testImages.whoami;
        runtime = "native";
        node = "tmaster";
      }
      // extra
    );
  # The native whoami, on 8080 (and listening there).
  whoamiNative =
    extra:
    { nixlab, ... }:
    nativeApp nixlab "whoami" 8080 ({ env.WHOAMI_PORT_NUMBER = 8080; } // extra);

  # Node names differ from hostnames, as in the template's example
  # (nodes.master.hostname = "mymaster").
  renamedNodes = {
    replace.nodes = {
      master = mkNode "mymaster" true {
        address = "192.168.1.10";
        encrypt = true;
      };
      worker1 = mkNode "worker1" false { address = "192.168.1.11"; };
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
        # A confidential one: its generated secret is in Dex's environment
        # and in the Secret vm-secret/sso-vm-secret (tests/vm/secrets/k8s).
        {
          id = "vm-secret";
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
    edge.enable = true;
  };
  # (And two apps without a route, for isolation: friend may call whoami,
  # stranger may not.)
  gatewayVmApp =
    { nixlab, ... }:
    {
      imports = [
        (whoamiApp nixlab "whoami" { allowFrom = [ "friend" ]; })
        (whoamiApp nixlab "friend" { host = null; })
        (whoamiApp nixlab "stranger" { host = null; })
      ];
    };

  # Apps at each exposure level: lan (the default), public, none, vpn (every
  # VPN user, and only the family group), one under an edge.domains entry
  # (public by default), and native ones (lan, vpn).
  exposureApps =
    { nixlab, ... }:
    let
      whoami = whoamiApp nixlab;
    in
    {
      imports = [
        (whoami "private" { })
        (whoami "open" { exposure = "public"; })
        (whoami "hidden" { exposure = "none"; })
        (whoami "vault" { exposure = "vpn"; })
        (whoami "fam" {
          exposure = "vpn";
          vpnGroups = [ "family" ];
        })
        (whoami "site" { host = "blog.example.org"; })
        (nativeApp nixlab "nat" 8080 { })
        (nativeApp nixlab "natvpn" 8082 { exposure = "vpn"; })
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
          (whoamiApp nixlab "works" { healthcheck = "/health"; })
          (whoamiApp nixlab "broken" { port = 81; })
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
      nodes.tmaster.address = "192.168.1.1";
      auth = {
        provider = "github";
        allowedEmails = [ "alice@example.com" ];
      };
    };
    extraAppModules = [ authApps ];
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

  # The single-node VM test: the platform on one machine (its address: the
  # test network numbers machines in name order, client .1, tmaster .2), with
  # a web app; no internet, so the internal CA.
  singleVm = {
    overrides = {
      profile = "single";
      cloudflare.enable = false;
    };
    replace.nodes.tmaster = soloMaster "192.168.1.2";
    extraAppModules = [ gatewayVmApp ];
  };

  # Three masters with fixed addresses (the VM test network numbers machines
  # in name order: tmaster .1, tmaster2 .2, tmaster3 .3), and just k3s.
  haNode = name: n: mkNode name true { address = "192.168.1.${toString n}"; };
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
      longhorn.enable = true;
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
          image = testImages.alpine;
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

  # Per-app backups to S3 (Cloudflare R2).
  s3AppBackups = {
    target = "s3://homelab-backup@auto/longhorn";
    s3Endpoint = "https://r2.example.com";
    apps.enable = true;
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
    # Single sign-on, without Cloudflare (internal CA), with a catalog app
    # that has it (Nextcloud, as a NixOS image).
    sso.overrides = {
      apps.nextcloud = {
        enable = true;
        nixosImage = true;
      };
      sso = {
        enable = true;
        clients = [
          {
            id = "grafana";
            redirectURIs = [ "https://grafana.yourdomain.example.com/login/generic_oauth" ];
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
    # Argo CD's, with single sign-on and monitoring too: the platform's web
    # UIs behind nixlab's login (tests/vm/bootstrap.nix, a VPN client logs
    # in). Prometheus' volume small: three Longhorn replicas on one machine.
    bootstrap-vm = bootstrapVm // {
      overrides = bootstrapVm.overrides // {
        sso.enable = true;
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
        longhorn.enable = false;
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
    core-only.overrides.backups.enable = true;
    backups-s3.overrides.backups = {
      enable = true;
      s3Endpoint = "https://s3.example.com";
    };
    # Per-app backups only (no Longhorn backups), with a webApp's volume and
    # one listed by hand; on Longhorn, and on local storage.
    app-backups = {
      overrides = {
        backups = {
          target = "s3://homelab-backup@auto/longhorn";
          s3Endpoint = "https://r2.example.com";
          apps = {
            enable = true;
            volumes = [ "custom/my-data" ];
          };
        };
        # A catalog app with a volume left out (its database: its dumps
        # are backed up).
        apps.nextcloud = {
          enable = true;
          nixosImage = true;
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
      extraAppModules = [ authApps ];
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
          image = testImages.alpine;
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
          ({ nixlab, ... }: whoamiApp nixlab "checked" { healthcheck = "/health"; })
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
          file = ./compose/docker-compose.yml;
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
    # Native apps (nixlab.app runtime = "native"): a container and a NixOS
    # module on the master, backed up, next to a Kubernetes one.
    native-apps = {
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
    app-backups-local = {
      overrides = {
        longhorn.enable = false;
        backups = s3AppBackups;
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
      replace.nodes.tmaster = mkNode "mybox" true { address = "192.168.1.10"; };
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
        builtins.replaceStrings [ "@NAME@" "@IMAGE@" "@PORT@" ] [ "scaffolded" testImages.whoami "80" ]
          tools.new-app.templateText
      ))
    ];
  };
  labs = builtins.mapAttrs (_: mkTestLab) variants;
  # Labs several test files read, made once (a lab is a large evaluation):
  # Nextcloud natively next to k3s, with per-app backups.
  nativeNextcloudLab = mkTestLab (
    lib.recursiveUpdate variants.native-apps {
      overrides.apps.nextcloud = {
        enable = true;
        runtime = "native";
      };
    }
  );
  # The tunnel to a VPS (a rathole client on the master).
  tunnelLab = mkTestLab {
    overrides.tunnel = {
      enable = true;
      server = "vps.example.com:2333";
    };
  };

  # The deployed apps (not nixidy's own app-of-apps entries).
  apps = env: lib.subtractLists [ "apps" "__bootstrap" ] (lib.attrNames env.config.applications);
  hasApp = env: name: lib.elem name (apps env);
  master = lab: lab.nixosConfigurations.tmaster.config;
  # docs/catalog.md, generated from catalog/ (catalog/_page.nix).
  catalogPage = pkgs.writeText "catalog.md" (
    import ../catalog/_page.nix {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    }
  );
  # docs/platform-services.md, generated from the platform services' own
  # docs fields (modules/k8s/platform/_page.nix).
  platformServicesPage =
    let
      nixlab = import ../lib {
        inherit lib;
        inherit (nixlabDeps) handover interfaces;
      };
      pinOwners = import ../lib/pin-owners.nix { inherit lib; };
      pinIndex = pinOwners.definitions {
        decisions = import ../pins/default.nix;
        catalogDirs = [ ../catalog ];
      };
    in
    pkgs.writeText "platform-services.md" (
      import ../modules/k8s/platform/_page.nix {
        inherit lib pinIndex;
        inherit (nixlab.platformServices) services;
        platformDocs = labs.default.nixidyEnv.config.docs.services;
        inherit (labs.default.vars._nixlab.derived) namespaces;
      }
    );
  # docs/interfaces.md, generated from the interfaces' own docs fields
  # (modules/core/_page.nix), through nixlab.interfaces.
  interfacesPage =
    let
      nixlab = import ../lib {
        inherit lib;
        inherit (nixlabDeps) handover interfaces;
      };
    in
    pkgs.writeText "interfaces.md" (
      import ../modules/core/_page.nix {
        inherit lib;
        inherit (nixlab) interfaces;
      }
    );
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
  # A check running promtool's unit tests (promtool/lib.nix).
  promtoolRules = (import ./promtool/lib.nix).check pkgs;
  # The images a lab's Helm charts render without a digest, as they render
  # them (before pin-chart-images: modules/k8s/nixidy.nix), each with the
  # chart that renders it ("<repo>/<chart>"; the first by name when several
  # do): what pins/default.nix pins as the charts' images (`nix run .#fix`
  # reads it from the renders' checks, as chartImages). Not those that run
  # by tag (byDigest = false).
  chartImagesOf =
    lab:
    let
      inherit (import ../lib/images.nix { inherit lib; }) objectImages runsByTag;
      inherit (lab.nixidyEnv) config;
      # Each chart by its derivation name: its name in charts.<repo>.<chart>.
      chartNames = lib.listToAttrs (
        lib.concatLists (
          lib.mapAttrsToList (
            repo:
            lib.mapAttrsToList (
              chart: drv: {
                inherit (drv) name;
                value = "${repo}/${chart}";
              }
            )
          ) config.nixidy.charts
        )
      );
      pairs = lib.concatMap (
        r:
        map
          (image: {
            inherit image;
            chart = chartNames.${r.chart.name} or r.chart.name;
          })
          (lib.filter (i: !lib.hasInfix "@sha256:" i && !runsByTag i) (lib.concatMap objectImages r.objects))
      ) (lib.concatMap (app: lib.attrValues app.helm.releases) (lib.attrValues config.applications));
    in
    lib.foldl' (
      acc: p:
      if acc ? ${p.image} && acc.${p.image} <= p.chart then acc else acc // { ${p.image} = p.chart; }
    ) { } pairs;
  # A rendered object of an app, by kind and name (null if there's none).
  object =
    lab: app: kind: name:
    lib.findFirst (
      o: o.kind == kind && o.metadata.name == name
    ) null lab.nixidyEnv.config.applications.${app}.objects;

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
  # vars.nix through its typed options (modules/vars: { vars,
  # extraVarsModules }, its catalog nixlab's with extraCatalog): .vars,
  # .check and .warnings.
  typeVars =
    {
      extraCatalog ? null,
      ...
    }@args:
    import ../modules/vars {
      inherit lib;
      nixlab = import ../lib {
        inherit lib extraCatalog;
        inherit (nixlabDeps) handover interfaces;
      };
    } (removeAttrs args [ "extraCatalog" ]);
  # vars.nix as typed settings, the way mkNixlab hands them to the modules
  # (userVars); typedVarsWith: with your catalog entries (extraCatalog).
  typedVarsWith = extraCatalog: vars: (typeVars { inherit vars extraCatalog; }).vars;
  typedVars = typedVarsWith null;
  # A whole vars.nix -> internal settings, the way the modules see them;
  # k8sVars: baseVars with these overrides.
  derivedOf = vars: (typedVars vars)._nixlab.derived;
  k8sVars = overrides: derivedOf (lib.recursiveUpdate baseVars overrides);
in
{
  inherit
    templateVars
    templateSecretsData
    tools
    baseVars
    testImages
    mkNode
    whoamiApp
    authApps
    s3AppBackups
    typeVars
    typedVarsWith
    typedVars
    testSecrets
    testLabArgs
    mkTestLab
    renders
    refused
    hostRefused
    mkVmLab
    kubeTwin
    twins
    catalogTwin
    catalogKube
    coreInputs
    coreParity
    vmNode
    soloMaster
    singleNode
    nativeSingle
    nativeApp
    whoamiNative
    renamedNodes
    allLayersOff
    ssoVmOverrides
    gatewayVmOverrides
    gatewayVmApp
    exposureApps
    statusPageVm
    authVm
    nativeAppVm
    singleVm
    haNode
    haOverrides
    multinodeOverrides
    longhornVmOverrides
    bootstrapVm
    appBackupsVm
    allChannels
    variants
    labs
    nativeNextcloudLab
    tunnelLab
    apps
    hasApp
    master
    catalogPage
    platformServicesPage
    interfacesPage
    cliReferencePage
    chartImagesOf
    object
    promtoolRules
    foreignLabArgs
    foreignLab
    secretsScriptOf
    secretsScript
    derivedOf
    k8sVars
    ;
}
