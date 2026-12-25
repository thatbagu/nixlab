# How catalog entries run on Kubernetes: their own image or chart (entries
# v2), or a NixOS image (lib/oci.nix).
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  mkTools,
  pkgs,
  refused,
  renders,
  typedVars,
  typedVarsWith,
  variants,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
in
{
  # The catalog in a lab with k3s: on Kubernetes by default, an entry
  # without a Kubernetes side of its own as a NixOS image when allowed.
  catalog-k8s =
    let
      lab = labs.catalog-k8s;
      obj =
        app: kind:
        lib.findFirst (o: o.kind == kind) null (lab.nixidyEnv.config.applications.${app}.objects or [ ]);
      container = app: lib.head (obj app "Deployment").spec.template.spec.containers;
      pod = (obj "nextcloud" "Deployment").spec.template.spec;
      native = lab.nixidyEnv.config.nixlab.nativeApps;
      inherit
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        })
        oci
        ;
      catalogOf =
        apps:
        import ../../modules/apps/catalog.nix {
          inherit lib;
          userVars = typedVars (
            lib.recursiveUpdate baseVars {
              nodes.tmaster.address = "192.168.1.10";
              inherit apps;
            }
          );
        };
      m = master lab;
      # The k3s drop-in, linked from the runtime's file.
      dropIn = lib.any (
        r:
        lib.hasPrefix "L+ /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d/50-nixlab-systemd.toml - - - - /nix/store/" r
        && lib.hasSuffix "-nixlab-systemd.toml" r
      );
    in
    expect "catalog-k8s" [
      (is
        (
          lib.hasPrefix "docker.io/nixlab-catalog/nextcloud:" (container "nextcloud").image
          && !(native ? nextcloud)
          && lib.any (m: m.mountPath == "/var/lib/nextcloud") (container "nextcloud").volumeMounts
        )
        "with k3s and nixosImage, an entry without a Kubernetes side of its own runs as its NixOS image, its data at the same path as natively"
      )
      (is
        (
          (catalogOf { nextcloud.enable = true; }).formErrors == [
            "apps.nextcloud has no Kubernetes deployment of its own (no chart or image). Run it natively (apps.nextcloud.runtime = \"native\"), or allow a NixOS image on Kubernetes: apps.nextcloud.nixosImage = true."
          ]
          &&
            (catalogOf {
              nextcloud = {
                enable = true;
                runtime = "kubernetes";
              };
            }).formErrors == (catalogOf { nextcloud.enable = true; }).formErrors
          &&
            (catalogOf {
              nextcloud = {
                enable = true;
                runtime = "native";
              };
            }).formErrors == [ ]
        )
        "without nixosImage, such an entry on Kubernetes (by default with k3s, or asked) is an error offering both choices; natively it's fine"
      )
      (is
        (
          pod.runtimeClassName == "nixlab-systemd"
          && pod.terminationGracePeriodSeconds == 60
          && pod.securityContext.seccompProfile.type == "RuntimeDefault"
          && (container "nextcloud").tty
          && (container "nextcloud").imagePullPolicy == "Never"
          &&
            (container "nextcloud").securityContext == {
              allowPrivilegeEscalation = false;
              capabilities.add = [ "SYS_ADMIN" ];
            }
          && (container "nextcloud").livenessProbe.httpGet.path == "/status.php"
          && (container "nextcloud").startupProbe.httpGet.path == "/status.php"
          && (obj "nextcloud" "Deployment").metadata.labels."nixlab.dev/kind" == "nixos-image"
          && (obj "nextcloud" "Deployment").spec.template.metadata.labels."nixlab.dev/kind" == "nixos-image"
          &&
            (obj "nextcloud" "Deployment").spec.selector.matchLabels == {
              "app.kubernetes.io/name" = "nextcloud";
            }
        )
        "its pod: the RuntimeClass, a terminal, never pulled (built on the nodes), time to stop, no privilege escalation, RuntimeDefault seccomp, its health path restarting it, the label nixlab.dev/kind: nixos-image"
      )
      (is (
        lib.elem {
          name = "run";
          emptyDir.medium = "Memory";
        } pod.volumes
        && lib.elem {
          name = "tmp";
          emptyDir = { };
        } pod.volumes
        && lib.elem {
          name = "run";
          mountPath = "/run";
        } (container "nextcloud").volumeMounts
        && lib.elem {
          name = "tmp";
          mountPath = "/tmp";
        } (container "nextcloud").volumeMounts
      ) "its /run (in memory) and /tmp: emptyDirs")
      (is (
        obj "nixos-images" "RuntimeClass" == {
          apiVersion = "node.k8s.io/v1";
          kind = "RuntimeClass";
          metadata.name = "nixlab-systemd";
          handler = "nixlab-systemd";
        }
        && !(labs.default.nixidyEnv.config.applications ? nixos-images)
      ) "the RuntimeClass nixlab-systemd, with a NixOS image (none without)")
      (is
        (
          lib.all (x: dropIn x.systemd.tmpfiles.rules) [
            m
            (master labs.default)
          ]
          && lib.hasInfix "[plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.nixlab-systemd]" oci.containerdRuntime
          && lib.hasInfix ''runtime_type = "io.containerd.runc.v2"'' oci.containerdRuntime
          && lib.hasInfix "cgroup_writable = true" oci.containerdRuntime
          && lib.hasInfix "SystemdCgroup = true" oci.containerdRuntime
          && m.systemd.services.k3s.restartTriggers != [ ]
        )
        "every Kubernetes node has the containerd runtime (a writable cgroup, systemd's cgroup driver) as a k3s drop-in, and k3s restarts for it"
      )
      (is (lib.any (i: (i.name or "") == "nextcloud.tar.gz")
        (master lab).services.k3s.images
      ) "the nodes carry its image, for k3s to import")
      (is
        (
          let
            names = l: host: map (i: i.name) l.nixosConfigurations.${host}.config.services.k3s.images;
            has = l: host: lib.elem "nextcloud.tar.gz" (names l host);
            pinned =
              node: lib.recursiveUpdate variants.catalog-k8s { overrides.apps.nextcloud = { inherit node; }; };
            onWorker = mkTestLab (pinned "tworker");
          in
          has lab "tmaster"
          && has lab "tworker"
          && has onWorker "tworker"
          && !(has onWorker "tmaster")
          && refused (pinned "nope")
        )
        "a NixOS image is loaded on the nodes that can run it: every node when it isn't pinned, only its node when it is (apps.<name>.node naming no node is refused)"
      )
      (is
        (
          let
            imageOf =
              l:
              builtins.unsafeDiscardStringContext
                (lib.findFirst (i: (i.name or "") == "nextcloud.tar.gz") null (master l).services.k3s.images)
                .drvPath;
            other = mkTestLab (
              variants.catalog-k8s
              // {
                extraNixosModules = [
                  {
                    system.stateVersion = lib.mkForce "25.05";
                    nixpkgs.overlays = [ (_: prev: { nixlab-test-overlay = prev.hello; }) ];
                  }
                ];
              }
            );
          in
          imageOf lab == imageOf other
        )
        "a node's stateVersion and overlays don't change the image under its tag (the render can't see them)"
      )
      (is (
        let
          tag =
            l:
            lib.last (
              lib.splitString ":"
                (lib.head
                  (lib.findFirst (o: o.kind == "Deployment") null l.nixidyEnv.config.applications.nextcloud.objects)
                  .spec.template.spec.containers
                ).image
            );
          other = mkTestLab (
            lib.recursiveUpdate variants.catalog-k8s {
              overrides.apps.nextcloud.native.services.nextcloud.settings.loglevel = 2;
            }
          );
        in
        tag lab != tag other
      ) "apps.<name>.native changes a NixOS image (its tag), as it changes the native service")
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
      (is
        (
          obj "vaultwarden" "HTTPRoute" == null
          && obj "vaultwarden" "Service" != null
          &&
            lib.findFirst (
              o: o.kind == "Certificate" && o.metadata.name == "vpn-vaultwarden-yourdomain-example-com"
            ) null lab.nixidyEnv.config.applications.wireguard.objects != null
        )
        "exposure: Vaultwarden is VPN-only by default (no route; the VPN serves it, with its certificate)"
      )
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
        (lib.all (changes: refused (lib.recursiveUpdate variants.catalog-k8s { overrides.apps = changes; }))
          [
            { jellyfin.vpnGroups = [ "family" ]; }
            {
              vaultwarden = {
                enable = true;
                vpnGroups = [ "nobody" ];
              };
            }
            {
              signal-proxy = {
                enable = true;
                exposure = "lan";
              };
            }
          ]
        )
        "exposure: vpnGroups without \"vpn\", or naming an unknown group, is refused, and so is an exposure for the proxies (public by nature)"
      )
    ];

  # Catalog entries v2 (catalog/default.nix), with the test-only entries of
  # tests/catalog/ as a repo's own (extraCatalog): a Kubernetes side of
  # their own, nixlab's settings typed, overrides per runtime, the data's
  # paths for the runtime switch, and an entry of yours over nixlab's.
  catalog-entries =
    let
      extraCatalog = ../catalog;
      c =
        (import ../../lib {
          inherit lib extraCatalog;
          inherit (nixlabDeps) handover interfaces;
        }).catalog;
      labWith =
        apps:
        mkTestLab {
          inherit extraCatalog;
          overrides = { inherit apps; };
        };
      lab = labWith {
        whoami = {
          enable = true;
          greeting = "hello";
          kubernetes.env.EXTRA = "1";
        };
        jellyfin = {
          enable = true;
          runtime = "native";
        };
      };
      env = lab.nixidyEnv.config;
      obj = kind: lib.findFirst (o: o.kind == kind) null env.applications.whoami.objects;
      container = lib.head (obj "Deployment").spec.template.spec.containers;
      envOf = c: lib.listToAttrs (map (e: lib.nameValuePair e.name e.value) c.env);
      # Natively, with a NixOS override.
      native = master (labWith {
        whoami = {
          enable = true;
          runtime = "native";
          native.systemd.services.whoami.environment.WHOAMI_NAME = "mine";
        };
      });
      catalogOf =
        apps:
        import ../../modules/apps/catalog.nix {
          inherit lib extraCatalog;
          userVars = typedVarsWith extraCatalog (lib.recursiveUpdate baseVars { inherit apps; });
        };
      refusedWith = apps: !(renders (labWith apps));
      appsData = import ../../lib/build/apps-data.nix {
        inherit lib;
        config = env;
        catalog = catalogOf {
          whoami.enable = true;
          jellyfin = {
            enable = true;
            runtime = "native";
          };
        };
      };
      chart = labWith {
        chartdemo = {
          enable = true;
          kubernetes.deployment = {
            replicas = 2;
            podAnnotations = null;
          };
        };
      };
      release = chart.nixidyEnv.config.applications.chartdemo.helm.releases.chartdemo;
      # An image entry without a NixOS form (echo): with single sign-on and
      # lists of your own for its pod; with null for a webApp argument.
      objsOf =
        apps: overrides:
        (mkTestLab {
          inherit extraCatalog;
          overrides = lib.recursiveUpdate overrides { inherit apps; };
        }).nixidyEnv.config.applications.echo.objects;
      podOf = objs: (lib.findFirst (o: o.kind == "Deployment") null objs).spec.template.spec;
      echo = objsOf { echo.enable = true; } { };
      echoSso = objsOf {
        echo = {
          enable = true;
          kubernetes = {
            extraVolumes = [
              {
                name = "mine";
                emptyDir = { };
              }
            ];
            extraMounts = [
              {
                name = "mine";
                mountPath = "/mine";
              }
            ];
          };
        };
      } variants.sso.overrides;
      echoRoot = objsOf {
        echo = {
          enable = true;
          kubernetes.runAsUser = null;
        };
      } { };
      # The NixOS image's tag of an entry, with the catalog as given.
      tagWith =
        extra:
        (import ../../lib {
          inherit lib;
          extraCatalog = extra;
          inherit (nixlabDeps) handover interfaces;
        }).catalog.tagOf
          {
            name = "helped";
            settings = { };
            nixpkgs = "";
          };
      # The documented lib.mkNixlab + lib.mkTools pattern (docs/customizing.md),
      # with a typed setting of an entry of yours.
      toolsWith =
        args:
        mkTools (
          {
            vars = lib.recursiveUpdate baseVars {
              apps.whoami = {
                enable = true;
                greeting = "hi";
              };
            };
            paths = {
              vars = "homelab/vars.nix";
              secrets = "secrets/secrets.yaml";
              hosts = "homelab/hosts";
            };
          }
          // args
        );
      evaluates = x: (builtins.tryEval (builtins.unsafeDiscardStringContext x)).success;
    in
    expect "catalog-entries" [
      (is (
        c.kinds.whoami == "image"
        && c.kinds.chartdemo == "chart"
        && c.kinds.vaultwarden == "image"
        && c.kinds.jellyfin == "nixos-image"
        && c.kinds.uptime-kuma == "image"
        && c.kinds."telegram-proxy" == "module"
        && c.runtimesOf c.entries.chartdemo == [ "kubernetes" ]
      ) "an entry's Kubernetes side is its image, its chart, its NixOS image, or a platform module")
      (is (
        container.image == "docker.io/traefik/whoami:v1.11.0"
        && !(lib.any (i: lib.hasPrefix "whoami" (i.name or "")) (master lab).services.k3s.images)
      ) "on Kubernetes an image entry runs its image (pulled: nothing built on the nodes)")
      (is
        (
          (envOf container).WHOAMI_NAME == "hello"
          && (envOf container).WHOAMI_PORT_NUMBER == "8080"
          && native.systemd.services.whoami.environment.WHOAMI_PORT_NUMBER == "8080"
          && (c.withSettings "whoami" { }).greeting == "nixlab"
        )
        "nixlab's setting for it (typed, with its default) reaches its Kubernetes side, as its native one"
      )
      (is
        ((envOf container).EXTRA == "1" && native.systemd.services.whoami.environment.WHOAMI_NAME == "mine")
        "each runtime's overrides, in its own words: apps.<name>.kubernetes (webApp arguments) and apps.<name>.native (NixOS)"
      )
      (is (
        lib.any (m: m.mountPath == "/data" && m.name == "whoami-data") container.volumeMounts
        && (obj "PersistentVolumeClaim").spec.resources.requests.storage == "1Gi"
        && lib.any (v: v.namespace == "whoami" && v.claim == "whoami-data") (
          lib.attrValues env.nixlab.backupVolumes
        )
      ) "its volume, data: mounted at its Kubernetes path, its claim whoami-data, backed up")
      (is (
        (obj "HTTPRoute").metadata.annotations."nixlab.dev/exposure" == "lan"
        && (obj "HTTPRoute").spec.hostnames == [ "whoami.yourdomain.example.com" ]
        && env.nixlab.healthchecks.whoami == "/health"
      ) "the platform's part is applied for it: its host, exposure and health path")
      (is (
        (lib.mapAttrs (_: v: [
          v.native
          v.kubernetes
        ]) appsData.catalog.whoami.volumes) == {
          data = [
            "/var/lib/whoami"
            "/data"
          ];
        }
        && appsData.catalog.whoami.kind == "image"
        && appsData.catalog.whoami.move.enable
        && appsData.catalog.jellyfin.volumes.var-lib-jellyfin.kubernetes == "/var/lib/jellyfin"
      ) "where each app's volumes are on either side is in the render's data, for the runtime switch")
      (is (
        env.nixlab.nativeApps.jellyfin.port == 8097
        && c.entries.jellyfin.meta.description == "Jellyfin, from your own catalog."
      ) "an entry of yours wins over nixlab's of the same name")
      (is
        (
          # (Not the runtime switch's, tests/unit/handover.nix.)
          (lib.filter (w: !lib.hasInfix "won't carry its data" w)
            (catalogOf {
              whoami = {
                enable = true;
                nixosImage = true;
                native.services.foo = 1;
              };
              jellyfin = {
                enable = true;
                nixosImage = true;
                kubernetes.env.X = "1";
              };
              vaultwarden = {
                enable = true;
                runtime = "native";
                kubernetes.env.X = "1";
              };
            }).warnings
          ) == [
            "apps.jellyfin.kubernetes is set, but jellyfin has no Kubernetes side of its own (it runs as a NixOS image): it won't apply (apps.jellyfin.native does)"
            "apps.vaultwarden.kubernetes is set, but vaultwarden runs natively: it won't apply (apps.vaultwarden.native does)"
            "apps.whoami.native is set, but whoami runs on Kubernetes (its image): it won't apply (apps.whoami.kubernetes does)"
            "apps.whoami.nixosImage is set, but whoami has a Kubernetes deployment of its own (its image), which it uses: it's ignored (remove it)"
          ]
        )
        "overrides for the side an app doesn't run on are warned about (kept for a switch, not applied), and so is nixosImage for an entry with a Kubernetes side of its own"
      )
      (is
        (
          refusedWith {
            whoami = {
              enable = true;
              kubernetes.host = "x.example.org";
            };
          }
          && refusedWith {
            whoami = {
              enable = true;
              greeting = 1;
            };
          }
          && refusedWith {
            chartdemo = {
              enable = true;
              auth = true;
            };
          }
        )
        "the platform's part can't be set through apps.<name>.kubernetes; nixlab's settings are typed; a chart can't have auth (yet)"
      )
      (is
        (
          release.values.deployment.replicas == 2
          && !release.values.ingressRoute.dashboard.enabled
          && chart.nixidyEnv.config.nixlab.healthchecks.chartdemo == "/ping"
          && release.values.persistence.existingClaim == "chartdemo-data"
          && lib.any (v: v.namespace == "chartdemo" && v.claim == "chartdemo-data") (
            lib.attrValues chart.nixidyEnv.config.nixlab.backupVolumes
          )
        )
        "a chart entry: its values, apps.<name>.kubernetes over them (Helm values), its health path and backed-up claims"
      )
      (is (
        (podOf echo).containers != [ ]
        && !(lib.any (o: o.kind == "PersistentVolumeClaim") echo)
        && (podOf echo).securityContext.runAsUser == 65534
      ) "an image entry with only a Kubernetes side, without state, runs there (no volumes)")
      (is
        (
          let
            pod = podOf echoSso;
            names = map (v: v.name) pod.volumes;
            mounts = map (m: m.mountPath) (lib.head pod.containers).volumeMounts;
          in
          lib.all (n: lib.elem n names) [
            "mine"
            "sso"
            "sso-ca"
            "ca-bundle"
          ]
          && lib.elem "/mine" mounts
          && lib.elem "/nixlab/sso" mounts
          && lib.elem "/nixlab/ca" mounts
          && lib.any (c: c.name == "ca-bundle") pod.initContainers
          && lib.any (o: o.kind == "Certificate" && o.metadata.name == "sso-ca") echoSso
        )
        "with single sign-on, lists of yours in apps.<name>.kubernetes keep the platform's: the client secret's volume and mount, the CA bundle's init container and certificate"
      )
      (is
        (
          !((podOf echoRoot).securityContext ? runAsUser)
          && release.values.deployment ? podAnnotations
          && release.values.deployment.podAnnotations == null
        )
        "null in apps.<name>.kubernetes reaches the side: a webApp argument dropped (runAsUser), a Helm value set to null (which removes the chart's default)"
      )
      (is
        (
          tagWith extraCatalog != tagWith { helped = ../catalog/_helped-changed; }
          && tagWith extraCatalog == tagWith { helped = ../catalog/helped; }
        )
        "an entry in a directory: its NixOS image's tag follows the helper files next to it, not the files around it"
      )
      (is (
        (catalogOf {
          signal-proxy = {
            enable = true;
            kubernetes.replicas = 2;
          };
        }).formErrors == [
          "apps.signal-proxy.kubernetes: signal-proxy is placed and routed by the platform (no Kubernetes side of its own to apply it to): remove the setting"
        ]
      ) "apps.<name>.kubernetes on a platform module (the proxies) is refused, not ignored")
      (is
        (
          evaluates (toolsWith { inherit extraCatalog; }).status.drvPath
          && !(evaluates (toolsWith { }).status.drvPath)
        )
        "lib.mkTools with extraCatalog takes an entry of yours' typed settings (without it, they're refused: the catalog doesn't have it)"
      )
    ];

  # Every catalog entry without a Kubernetes side of its own builds a NixOS
  # image (lib/oci.nix): its system evaluates, with no unit setting the pod
  # can't apply. Checked here, so the render never has to evaluate it.
  catalog-nixos-images =
    let
      inherit
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        })
        catalog
        oci
        ;
      images = lib.filterAttrs (name: _: catalog.kinds.${name} == "nixos-image") catalog.entries;
      # The same, read independently of catalog.kinds (the function under
      # test): an entry without a Kubernetes side of its own by default,
      # either because it never had one, or because it opted it in
      # (meta.kubernetesOptIn, docs/catalog-entries.md) and this check's
      # default settings (app, below) never ask for it. A new entry needs
      # no edit here: it follows from its own `kubernetes`, `native` and
      # meta.kubernetesOptIn.
      expectedNixosImages = lib.sort lib.lessThan (
        lib.attrNames (
          lib.filterAttrs (
            _: e: (e ? native) && (!(e ? kubernetes) || (e.meta.kubernetesOptIn or false))
          ) catalog.entries
        )
      );
      app = name: {
        host = "${name}.example.org";
        node = null;
        runtime = "kubernetes";
        proxies = [ "10.42.0.0/16" ];
      };
      systemOf =
        name:
        (oci.system {
          inherit pkgs;
          nixos = catalog.imageNixosOf name (app name);
        }).config;
      bad = lib.filterAttrs (_: p: p != [ ]) (
        lib.mapAttrs (name: _: oci.problems name (systemOf name)) images
      );
      builds = lib.all (
        name:
        (builtins.tryEval (
          builtins.unsafeDiscardStringContext
            (oci.image {
              inherit pkgs name;
              nixos = catalog.imageNixosOf name (app name);
              tag = "test";
            }).drvPath
        )).success
      ) (lib.attrNames images);
      # A made-up app using what the pod can't apply, and what it can.
      made =
        oci.problems "made"
          (oci.system {
            inherit pkgs;
            nixos = {
              systemd.services = {
                dyn.serviceConfig.DynamicUser = true;
                moved.serviceConfig.BindPaths = [ "/var/lib/a:/srv/a" ];
                same.serviceConfig = {
                  BindReadOnlyPaths = "-/etc/ssl /var/lib/b:/var/lib/b";
                  PrivateUsers = true;
                  ProtectSystem = "strict";
                };
                off = {
                  enable = false;
                  serviceConfig.RootDirectory = "/srv/root";
                };
              };
            };
          }).config;
      sys = systemOf "nextcloud";
    in
    expect "catalog-nixos-images" [
      (is (lib.sort lib.lessThan (lib.attrNames images) == expectedNixosImages)
        "nixlab's entries without a Kubernetes side of their own, read from each entry's own kubernetes/native/meta.kubernetesOptIn, not a hand-kept list"
      )
      (is (bad == { }) "none uses a unit setting the pod can't apply: ${builtins.toJSON bad}")
      (is builds "each one's image evaluates")
      (is
        (
          made == [
            "apps.made can't run as a NixOS image: dyn.service sets DynamicUser, which needs privileges the pod doesn't have (a mount namespace). Run it natively (apps.made.runtime = \"native\"), or override the setting (apps.made.native.systemd.services.dyn.serviceConfig.DynamicUser)"
            "apps.made can't run as a NixOS image: moved.service sets BindPaths, which needs privileges the pod doesn't have (a mount namespace). Run it natively (apps.made.runtime = \"native\"), or override the setting (apps.made.native.systemd.services.moved.serviceConfig.BindPaths)"
          ]
        )
        "a unit using a refused setting is reported, by unit and setting (a path bound onto itself, a disabled unit: not)"
      )
      (is
        (
          sys.boot.isContainer
          && sys.boot.nixStoreMountOpts == [ ]
          && !sys.systemd.services.phpfpm-nextcloud.serviceConfig.PrivateUsers
          && sys.environment.etc.machine-id.text != ""
          && !sys.systemd.oomd.enable
          && !sys.networking.resolvconf.enable
          && lib.hasInfix "ForwardToConsole=yes" sys.services.journald.extraConfig
          && sys.services.nextcloud.enable
        )
        "the image's system: a container, PrivateUsers off for every unit, a machine id, the pod's DNS, the journal on the console, and the app"
      )
    ];
}
