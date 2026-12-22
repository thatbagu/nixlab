# Shared test fixtures: the fake homelab (two nodes, two VPN users, example
# secrets), the lab builder every area file below uses, and small generic
# helpers (app builders, core-module parity, VM test machines). Each area
# file takes the names it needs from here as arguments; tests/labs/default.nix
# wires them together and keeps the exact interface tests/labs.nix used to.
{
  pkgs,
  mkNixlab,
  mkTools,
  testLib,
}:

let
  inherit (pkgs) lib;

  # What lib/ no longer imports from modules/ itself (tests/nixlab-deps.nix):
  # handover, interfaces.
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };

  templateVars = import ../../template/vars.nix;
  # The helpers as a homelab repo made from template/ gets them.
  # The template's Kubernetes Secrets, as mkFlake builds them into the tools
  # (so `init` and `secrets` work offline, in the sandbox tests).
  templateSecretsData = {
    inherit
      ((mkNixlab {
        vars = templateVars;
        secretsFile = ../../template/secrets.yaml.example;
        hardwareConfig = _: ../../template/hosts/example/hardware-configuration.nix;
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
  inherit (import ../../lib/images.nix { inherit lib; }) testImages;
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
    builtins.readFile ../../template/secrets.yaml.example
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
      secretsDir = if secretsFile == testSecrets then ../secrets/k8s else ../vm/secrets/k8s;
      # The unit tests' secrets are fake and plaintext; the VM tests' are encrypted.
      allowUnencryptedSecrets = secretsFile == testSecrets;
      hardwareConfig = _: ../../template/hosts/example/hardware-configuration.nix;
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
  # dns.dnssec defaults to on (modules/vars/options.nix) and every VM
  # test's upstream is an offline stand-in (coredns answering every name
  # with one address, or a documentation address over a fake port: none of
  # them speak DNSSEC) - off here, in the one place every VM lab is built,
  # rather than in each DNS test file (a caller's own overrides.dns.dnssec
  # still wins: lib.recursiveUpdate).
  mkVmLab =
    args:
    mkTestLab (
      {
        secretsFile = ../vm/secrets.yaml;
      }
      // args
      // {
        overrides = lib.recursiveUpdate { dns.dnssec = false; } (args.overrides or { });
      }
    );

  # For the core-*.nix parity checks: one lab natively and the same lab on
  # Kubernetes (kubernetes.enable flipped). kubeTwin: a variant's twin;
  # twins: both as labs.
  kubeTwin = variant: lib.recursiveUpdate variant { overrides.kubernetes.enable = true; };
  twins = variant: {
    native = mkTestLab variant;
    kube = mkTestLab (kubeTwin variant);
  };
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
          install -D -m 0400 ${../vm/age-key.txt} /persist/etc/sops-nix/keys.txt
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

  # Two apps without a route, for isolation (friend may call whoami, stranger
  # may not): shared by every VM test that sits behind a gateway.
  gatewayVmApp =
    { nixlab, ... }:
    {
      imports = [
        (whoamiApp nixlab "whoami" { allowFrom = [ "friend" ]; })
        (whoamiApp nixlab "friend" { host = null; })
        (whoamiApp nixlab "stranger" { host = null; })
      ];
    };

  # Per-app backups to S3 (Cloudflare R2).
  s3AppBackups = {
    target = "s3://homelab-backup@auto/longhorn";
    s3Endpoint = "https://r2.example.com";
    apps.enable = true;
  };
in
{
  inherit
    nixlabDeps
    templateVars
    templateSecretsData
    tools
    testImages
    mkNode
    baseVars
    testSecrets
    testLabArgs
    mkTestLab
    renders
    refused
    hostRefused
    mkVmLab
    kubeTwin
    twins
    coreInputs
    coreParity
    vmNode
    soloMaster
    whoamiApp
    authApps
    nativeApp
    whoamiNative
    allLayersOff
    gatewayVmApp
    s3AppBackups
    ;
}
