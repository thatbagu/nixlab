# The declarative runtime switch (modules/apps/handover, modules/apps/handover/app.nix,
# modules/k8s/handover.nix, the node's side in modules/nixos/native/apps):
# both runtimes' repositories for the same data, the retire and takeover
# steps each side gets, what refuses or warns, and the scripts themselves
# against a stand-in restic and a fake bucket.
{
  baseVars,
  expect,
  is,
  lib,
  master,
  mkTestLab,
  mkTools,
  pkgs,
  promtoolRules,
  testLib,
  typedVars,
  variants,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  h =
    (import ../../lib {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    }).handover;
  extraCatalog = ../catalog;
  s3 = {
    backups = {
      target = "s3://homelab-backup@auto/apps";
      s3Endpoint = "https://s3.example";
      apps.enable = true;
    };
    nodes.tmaster.address = "192.168.1.10";
  };
  labWith =
    {
      apps ? { },
      overrides ? s3,
      extraAppModules ? [ ],
    }:
    mkTestLab {
      inherit extraCatalog extraAppModules;
      overrides = lib.recursiveUpdate overrides { inherit apps; };
    };
  objectsOf = lab: app: lab.nixidyEnv.config.applications.${app}.objects;
  find = kind: objs: lib.findFirst (o: o.kind == kind) null objs;
  podOf = objs: (find "Deployment" objs).spec.template.spec;
  # The takeover: a Job (its init container) before the app's workload.
  jobOf =
    role: objs:
    lib.findFirst (
      o: o.kind == "Job" && (o.metadata.labels."nixlab.dev/handover" or null) == role
    ) null objs;
  initOf =
    objs:
    let
      j = jobOf "take-over" objs;
    in
    if j == null then null else lib.head j.spec.template.spec.initContainers;
  script = c: lib.elemAt c.command 2;

  # whoami (tests/catalog/whoami.nix): its volume data, /var/lib/whoami
  # natively, /data on Kubernetes, a DynamicUser natively.
  onKube = labWith { apps.whoami.enable = true; };
  onNative = labWith {
    apps.whoami = {
      enable = true;
      runtime = "native";
    };
  };
  kubeObjs = objectsOf onKube "whoami";
  nativeObjs = objectsOf onNative "whoami";
  takeover = initOf kubeObjs;
  job = find "Job" nativeObjs;
  repo = "s3:https://s3.example/homelab-backup/apps/volsync/whoami-whoami-data";
  # The Kubernetes volume's own backup repository (VolSync's Secret).
  volsyncRepo =
    (lib.findFirst (
      e: e.secretName == "volsync-whoami-data"
    ) null onKube.nixidyEnv.config.nixlab.secrets.declared).literals.RESTIC_REPOSITORY;
  secretOf =
    lab:
    lib.findFirst (
      e: e.namespace == "whoami" && e.secretName == "nixlab-handover"
    ) null lab.nixidyEnv.config.nixlab.secrets.declared;
  kubeNode = master onKube;
  nativeNode = master onNative;
  unitScript = node: unit: node.systemd.services.${unit}.script;

  # Two entries without a Kubernetes side of their own (NixOS images, both
  # retiring from the same node at once): nixlab's Nextcloud and the
  # tests' own Jellyfin override (tests/catalog/jellyfin.nix, native-only
  # like Nextcloud).
  twoNixosImages = labWith {
    apps = {
      nextcloud = {
        enable = true;
        nixosImage = true;
      };
      jellyfin = {
        enable = true;
        nixosImage = true;
      };
    };
  };
  twoNixosImagesNode = master twoNixosImages;
in
{
  handover-render = expect "handover-render" [
    (is (
      h.repoOf {
        namespace = "whoami";
        name = "whoami";
        volume = "data";
      } == "whoami-whoami-data"
      && volsyncRepo == repo
    ) "the same repository for the same data: VolSync's for the volume on Kubernetes")
    (is (
      onNative.nixidyEnv.config.nixlab.nativeApps.whoami.repos == {
        "/var/lib/whoami" = "whoami-whoami-data";
      }
    ) "natively, the app knows its path's volume, for the repository's name")
    (is (
      takeover != null && takeover.image == (import ../../lib/images.nix { inherit lib; }).images.volsync
    ) "on Kubernetes: the takeover is a Job's init container, in VolSync's image (restic)")
    (is (
      let
        j = jobOf "take-over" kubeObjs;
        claim = lib.findFirst (o: o.kind == "PersistentVolumeClaim") null kubeObjs;
      in
      j.metadata.annotations."argocd.argoproj.io/sync-wave" == "-1"
      && claim.metadata.annotations."argocd.argoproj.io/sync-wave" == "-1"
      && lib.hasPrefix "whoami-restore-" j.metadata.name
      && j.spec.template.spec.restartPolicy == "OnFailure"
      && !((find "Deployment" kubeObjs).metadata.annotations or { } ? "argocd.argoproj.io/sync-wave")
    ) "in a sync wave before the app's workload (Argo CD), with the claim it restores into")
    (is (
      !((podOf kubeObjs) ? initContainers)
      && lib.count (o: o.kind == "PersistentVolumeClaim") kubeObjs == 1
    ) "nothing of it in the app's pod, and the claim made once")
    (is
      (
        takeover.volumeMounts == [
          {
            name = "whoami-data";
            mountPath = "/nixlab-handover/whoami-data";
          }
        ]
        && lib.hasInfix "/nixlab-handover/whoami-data|whoami-whoami-data" (script takeover)
        && lib.hasInfix "role=takeover" (script takeover)
        && lib.hasInfix "side=kubernetes" (script takeover)
        && lib.hasInfix "\"$base\"/whoami-whoami.handover" (script takeover)
        && lib.hasInfix "wait=1800" (script takeover)
      )
      "it mounts the app's volume and restores into it from the shared repository, waiting up to 30 minutes"
    )
    (is (
      takeover.envFrom == [ { secretRef.name = "nixlab-handover"; } ]
    ) "with the bucket's keys from the namespace's Secret")
    (is (
      lib.sort (a: b: a < b) (secretOf onKube).keys == [
        "AWS_ACCESS_KEY_ID"
        "AWS_SECRET_ACCESS_KEY"
        "RESTIC_PASSWORD"
      ]
      && (secretOf onKube).file == "_shared/backup-credentials"
    ) "which nixlab's Secrets deliver, from the shared backup credentials")
    (is (jobOf "retire" kubeObjs == null) "no retire Job while it runs on Kubernetes")
    (is (
      job != null
      && job.metadata.labels."nixlab.dev/handover" == "retire"
      && lib.hasPrefix "whoami-handover-" job.metadata.name
      && job.metadata.annotations."argocd.argoproj.io/sync-wave" == "1"
    ) "natively: a retire Job in the app's namespace, after its objects")
    (is (
      let
        c = lib.head job.spec.template.spec.containers;
      in
      lib.hasInfix "role=retire" (script c)
      && lib.hasInfix "settle=120" (script c)
      &&
        job.spec.template.spec.volumes == [
          {
            name = "whoami-data";
            persistentVolumeClaim.claimName = "whoami-data";
          }
        ]
    ) "it mounts the volume the app left, after its last pod has stopped")
    (is (
      (find "PersistentVolumeClaim" nativeObjs).metadata.name == "whoami-data"
      && onNative.nixidyEnv.config.applications.whoami.syncPolicy.syncOptions.pruneLast == null
    ) "the volume is kept in the render, and the app's pod goes before the Job runs")
    (is (
      nativeNode.systemd.services ? nixlab-handover-whoami
      && lib.elem "whoami.service" nativeNode.systemd.services.nixlab-handover-whoami.requiredBy
      && lib.elem "whoami.service" nativeNode.systemd.services.nixlab-handover-whoami.before
    ) "natively: the takeover runs before the app's unit, which needs it")
    (is
      (
        let
          t = unitScript nativeNode "nixlab-handover-whoami";
        in
        lib.hasInfix "/var/lib/private/whoami|whoami-whoami-data|systemd||0" t
        && lib.hasInfix "old=s3:https://s3.example/homelab-backup/apps/volsync/whoami-whoami
" t
      )
      "into its DynamicUser directory, which systemd gives the service; the old per-app repository counts as data elsewhere"
    )
    (is (
      kubeNode.systemd.services ? nixlab-handover-retire-whoami
      && kubeNode.systemd.timers ? nixlab-handover-retire-whoami
      && lib.hasInfix "/persist/var/lib/private/whoami|whoami-whoami-data" (
        unitScript kubeNode "nixlab-handover-retire-whoami"
      )
    ) "on Kubernetes: its former node has a retire step, on its kept data in /persist")
    (is (!(nativeNode.systemd.services ? nixlab-handover-retire-whoami)) "and none while it runs there")
  ];

  # Native backups: one repository per path, the Kubernetes volume's.
  handover-native-backups =
    let
      backup = nativeNode.systemd.services.nixlab-backup-whoami.script;
    in
    expect "handover-native-backups" [
      (is (lib.hasInfix "/var/lib/private/whoami|whoami-whoami-data" backup) "the path into the volume's repository")
      (is (lib.hasInfix "backup --host volsync --tag nixlab-backup ." backup) "its contents at the snapshot's root, as VolSync's")
      (is (!(nativeNode.services.restic.backups ? nixlab-whoami)) "no per-app repository any more")
    ];

  # Before nixlab.handovers.<name>.nixos carried the real module for a
  # NixOS image too (modules/apps/catalog.nix's fallbackImage branch),
  # this evaluation itself failed: the retire step's dynamic state dirs
  # need it, and with it null the module system threw a coercion error
  # evaluating the lab (nothing to do with either app being up: it never
  # reached a VM). One entry alone never hit the code that needs it.
  handover-nixos-image-retire = expect "handover-nixos-image-retire" [
    (is (
      twoNixosImagesNode.systemd.services ? nixlab-handover-retire-nextcloud
      && twoNixosImagesNode.systemd.services ? nixlab-handover-retire-jellyfin
    ) "both NixOS-image apps get a retire step on the node they left, with no coercion error")
  ];

  # Nextcloud's chart is opt-in (apps.nextcloud.kubernetesSide = "chart"):
  # running it natively, or as its default NixOS image, is exactly as
  # movable as before there was a chart to opt into, and never refused for
  # merely differing from the Kubernetes default; nor is it natively with
  # the chart as its Kubernetes side (its switch to the chart carries its
  # data: catalog/nextcloud.nix's handover).
  nextcloud-kubernetes-side-unaffected =
    let
      catalogOf =
        apps:
        import ../../modules/apps/catalog.nix {
          inherit lib;
          userVars = typedVars (lib.recursiveUpdate baseVars { inherit apps; });
        };
      native = catalogOf {
        nextcloud = {
          enable = true;
          runtime = "native";
        };
      };
      nixosImage = catalogOf {
        nextcloud = {
          enable = true;
          nixosImage = true;
        };
      };
      nativeChart = catalogOf {
        nextcloud = {
          enable = true;
          runtime = "native";
          kubernetesSide = "chart";
        };
      };
    in
    expect "nextcloud-kubernetes-side-unaffected" [
      (is (
        native.formErrors == [ ]
      ) "nextcloud running natively isn't refused: ${toString native.formErrors}")
      (is (
        nixosImage.formErrors == [ ]
      ) "nextcloud as its default NixOS image isn't refused: ${toString nixosImage.formErrors}")
      (is (nativeChart.formErrors == [ ] && nativeChart.handover.nextcloud.move.enable)
        "nextcloud natively, the chart its Kubernetes side, isn't refused and carries its data: ${toString nativeChart.formErrors}"
      )
    ];

  # A chart's own database (nixlab.database) while its app runs natively,
  # its data carried: kept at rest (its claim only, no pod, no dumps of its
  # own), and the retire Job's hooks mount that claim (retireClaims), so
  # the switch back can take its content.
  chart-database-at-rest =
    let
      lab = labWith {
        apps.nextcloud = {
          enable = true;
          runtime = "native";
          kubernetesSide = "chart";
        };
      };
      dbObjs = objectsOf lab "nextcloud-db";
      retire = (jobOf "retire" (objectsOf lab "nextcloud")).spec.template.spec;
      hook = lib.findFirst (c: c.name == "nixlab-hook-retire-before") null (retire.initContainers or [ ]);
    in
    expect "chart-database-at-rest" [
      (is (
        map (o: o.kind) dbObjs == [ "PersistentVolumeClaim" ]
        && (lib.head dbObjs).metadata.name == "nextcloud-db-data"
      ) "natively, the chart's database is its claim only: no StatefulSet, no Service")
      (is (
        !(lab.nixidyEnv.config.applications ? nextcloud-db-dump)
      ) "and no dumps of its own (the switch's dump goes in the app's own backups)")
      (is (
        lib.elem "nextcloud-db-data" (map (v: v.name) retire.volumes)
        && hook != null
        && lib.elem {
          name = "DATABASE_DATA";
          value = "/nixlab-handover/nextcloud-db-data/pgdata";
        } (hook.env or [ ])
      ) "the retire Job's retire.before hook mounts it, its data directory as $DATABASE_DATA")
    ];

  # The node's scripts pass shellcheck (writeShellApplication runs it): the
  # backup, and the handover units' (the shared script, with a node's
  # settings; the sandbox test runs it).
  handover-shellcheck = pkgs.symlinkJoin {
    name = "handover-shellcheck";
    paths =
      map
        (
          unit:
          pkgs.writeShellApplication {
            name = unit;
            text =
              (if unit == "nixlab-handover-retire-whoami" then kubeNode else nativeNode)
              .systemd.services.${unit}.script;
          }
        )
        [
          "nixlab-backup-whoami"
          "nixlab-handover-whoami"
          "nixlab-handover-retire-whoami"
        ];
  };

  # What decides whether an app is handed over.
  handover-conditions =
    let
      handovers = lab: lab.nixidyEnv.config.nixlab.handovers;
      noBackups = labWith {
        overrides = { };
        apps.whoami.enable = true;
      };
      fresh = labWith {
        apps.whoami = {
          enable = true;
          fresh = true;
        };
      };
      dropOld = labWith {
        apps.whoami = {
          enable = true;
          runtime = "native";
          keepOldData = false;
        };
      };
      catalogOf =
        apps: extra:
        import ../../modules/apps/catalog.nix {
          extraCatalog = extra;
          inherit lib;
          userVars =
            (import ../../modules/vars {
              inherit lib;
              # nixlabDeps.mkNixlab gives nixlab.core too (tests/nixlab-
              # deps.nix), which options.nix's aspect enums read.
              nixlab = nixlabDeps.mkNixlab extra;
            } { vars = lib.recursiveUpdate baseVars { inherit apps; }; }).vars;
        };
      # An entry that can't carry its data.
      unmovable = {
        whoami = import ../catalog/whoami.nix { inherit lib; } // {
          handover.move = {
            enable = false;
            reason = "a test";
          };
        };
      };
      own =
        args:
        labWith {
          extraAppModules = [
            (
              { nixlab, ... }:
              nixlab.app (
                {
                  name = "mine";
                  port = 80;
                  image = "docker.io/traefik/whoami:v1.11.0";
                  volumes.data = {
                    size = "1Gi";
                    native = "/data";
                  };
                }
                // args
              )
            )
          ];
        };
      # Kubernetes off: the catalog's whoami natively (its default there).
      noKube = labWith {
        overrides = lib.recursiveUpdate s3 { kubernetes.enable = false; };
        apps.whoami.enable = true;
      };
      ownKube = own { node = "tmaster"; };
      ownNative = own {
        runtime = "native";
        node = "tmaster";
      };
      ownNas = mkTestLab {
        overrides = lib.recursiveUpdate variants.native-nas.overrides s3;
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.app {
              name = "mine";
              port = 80;
              image = "docker.io/traefik/whoami:v1.11.0";
              volumes.data = {
                size = "1Gi";
                native = "/data";
              };
              stateOn = "nas";
            }
          )
        ];
      };
    in
    expect "handover-conditions" [
      (is (
        handovers noBackups == { } && initOf (objectsOf noBackups "whoami") == null
      ) "no transport (per-app backups to S3): nothing handed over")
      (is (lib.any
        (lib.hasPrefix "apps.whoami can run on Kubernetes or natively, but switching its runtime won't carry its data")
        (catalogOf { whoami.enable = true; } extraCatalog).warnings
      ) "and a warning says so")
      (is (
        handovers fresh == { }
        && !(lib.any (lib.hasPrefix "apps.whoami can run")
          (catalogOf {
            whoami = {
              enable = true;
              fresh = true;
            };
          } extraCatalog).warnings
        )
      ) "apps.<name>.fresh: nothing handed over, and no warning")
      (is (lib.any (lib.hasInfix "apps.whoami.fresh = true")
        (catalogOf {
          whoami = {
            enable = true;
            runtime = "native";
          };
        } unmovable).formErrors
      ) "move.enable = false: running it on the side it doesn't by default is refused")
      (is (
        (catalogOf {
          whoami = {
            enable = true;
            runtime = "native";
            fresh = true;
          };
        } unmovable).formErrors == [ ]
        && (catalogOf { whoami.enable = true; } unmovable).formErrors == [ ]
      ) "unless fresh = true; on its default side it's fine")
      (is (
        !(handovers dropOld).whoami.keepOldData
        && lib.hasInfix "keep=0" (
          script (lib.head (find "Job" (objectsOf dropOld "whoami")).spec.template.spec.containers)
        )
        && lib.hasInfix "delete_wait=7200" (
          script (lib.head (find "Job" (objectsOf dropOld "whoami")).spec.template.spec.containers)
        )
      ) "keepOldData = false: the retire step deletes the data once taken over")
      (is (handovers onKube).whoami.keepOldData "keepOldData is on by default")
      (is (
        (handovers ownKube).mine.runtime == "kubernetes"
        && initOf (objectsOf ownKube "mine") != null
        && (master ownKube).systemd.services ? nixlab-handover-retire-mine
      ) "your nixlab.app with a node: the same on Kubernetes")
      (is (
        (master ownNative).systemd.services ? nixlab-handover-mine
        && find "Job" (objectsOf ownNative "mine") != null
      ) "and natively")
      (is ((handovers (own { })) == { }) "without a node, its native side is unknown: not handed over")
      (is ((handovers noKube) ? whoami && (master noKube).systemd.services ? nixlab-handover-whoami)
        "without Kubernetes, a catalog app that could run there still has its takeover natively: it says where its data lives, so growing into a cluster carries it (tests/vm/grow.nix)"
      )
      (is (lib.hasInfix "/tank/apps/mine/data|mine-mine-data" (unitScript ownNas.nixosConfigurations.tmaster.config "nixlab-handover-retire-mine")) "data on the NAS, the app on Kubernetes: the NAS node hands it over, from its pool")
    ];

  # An app's own steps in a switch (hooks), a conversion per direction or
  # switch, and which switches carry the data (move per pair): what's
  # refused, and where each hook lands.
  handover-hooks =
    let
      errs =
        handover:
        h.handoverErrors {
          who = "x";
          inherit handover;
        };
      has = needle: lib.any (lib.hasInfix needle);
      inherit (h) forms pairOf;
      # The test app (yours, a nixlab.app) and its hooks.
      appName = "mine";
      hooks = {
        retire.before = "echo rb";
        retire.after = "echo ra";
        takeover.before = "echo tb";
        takeover.after = {
          native = "echo ta-native";
          kubernetes = "echo ta-kube";
        };
        image = "docker.io/library/alpine:3.22";
        envFrom = [ { secretRef.name = "${appName}-db"; } ];
      };
      mine =
        args:
        labWith {
          extraAppModules = [
            (
              { nixlab, ... }:
              nixlab.app (
                {
                  name = appName;
                  port = 80;
                  image = "docker.io/traefik/whoami:v1.11.0";
                  node = "tmaster";
                  volumes.data = {
                    size = "1Gi";
                    native = "/data";
                  };
                  handover = { inherit hooks; };
                }
                // args
              )
            )
          ];
        };
      onKube' = mine { };
      onNative' = mine { runtime = "native"; };
      kubeObjs' = objectsOf onKube' appName;
      nativeObjs' = objectsOf onNative' appName;
      names = map (c: c.name);
      restore = (jobOf "take-over" kubeObjs').spec.template.spec;
      retire = (jobOf "retire" nativeObjs').spec.template.spec;
      after = jobOf "after" kubeObjs';
      kubeNode' = master onKube';
      nativeNode' = master onNative';
      handovers' = lab: lab.nixidyEnv.config.nixlab.handovers;
      appUnit = (handovers' onNative').${appName}.name;
      base = {
        role = "retire";
        app = "app";
        side = "native";
        base = "s3:x/volsync";
        marker = "ns-app.handover";
        paths = [
          {
            dir = "/d";
            repo = "ns-app-data";
            volume = "data";
          }
        ];
      };
      scriptWith = args: h.script (base // args);
      before =
        needle: after': text:
        lib.hasInfix needle text && lib.hasInfix after' (lib.last (lib.splitString needle text));
      # Nextcloud's overrides: every switch carries.
      nextcloud = import ../../catalog/handover/nextcloud.nix;
      # A one-sided volume (native only: kubernetes = null), a local
      # database's files, its content carried by the app's hooks.
      dbVolume = {
        size = "1Gi";
        native = "/db";
        kubernetes = null;
      };
      oneSidedVolumes = h.volumesOf {
        volumes = {
          data = {
            size = "1Gi";
            native = "/data";
          };
          db = dbVolume;
        };
      };
      oneSidedErrs =
        args:
        h.oneSidedErrors (
          {
            who = "x";
            volumes = oneSidedVolumes;
          }
          // args
        );
      sided =
        args:
        mine (
          {
            volumes = {
              data = {
                size = "1Gi";
                native = "/data";
              };
              db = dbVolume;
            };
          }
          // args
        );
      sidedKube = sided { };
      sidedObjs = objectsOf sidedKube appName;
      catalogOf =
        apps: extra:
        import ../../modules/apps/catalog.nix {
          extraCatalog = extra;
          inherit lib;
          userVars =
            (import ../../modules/vars {
              inherit lib;
              # nixlabDeps.mkNixlab gives nixlab.core too (tests/nixlab-
              # deps.nix), which options.nix's aspect enums read.
              nixlab = nixlabDeps.mkNixlab extra;
            } { vars = lib.recursiveUpdate baseVars { inherit apps; }; }).vars;
        };
      # whoami (its image): one switch refused, and one it can't make.
      whoamiWith = handover: {
        whoami = import ../catalog/whoami.nix { inherit lib; } // {
          inherit handover;
        };
      };
      toImage = pairOf "kubernetes" forms.image;
      fromImage = pairOf "native" forms.image;
      toChart = pairOf "kubernetes" forms.chart;
      oneWay = "one way";
      onNativeWith =
        handover:
        (catalogOf {
          whoami = {
            enable = true;
            runtime = "native";
          };
        } (whoamiWith handover)).formErrors;
      builds = lab: (builtins.tryEval (builtins.deepSeq (objectsOf lab appName) true)).success;
      # retire.running, on an app leaving Kubernetes for native (the
      # Kubernetes side's Application, still cleaning up, gets the
      # "running" Job; the node gets the companion unit).
      withRunning = mine {
        runtime = "native";
        handover.hooks = lib.recursiveUpdate hooks {
          retire.running = "echo rr $SIDE $DIRECTION $FROM->$TO vols=$VOLUMES";
        };
      };
      withRunningNode = master withRunning;
      runningJob = jobOf "running" (objectsOf withRunning appName);
    in
    expect "handover-hooks" [
      # Validation: names it doesn't know, with those it does.
      (is (has
        "hooks.retire.bfore isn't a hook (the hooks are retire.running, retire.before, retire.after, takeover.before, takeover.after): it's one of running, before, after"
        (errs {
          hooks.retire.bfore = "x";
        })
      ) "an unknown hook is refused, naming the ones there are")
      (is (has "hooks.retry isn't a hook's step" (errs {
        hooks.retry.before = "x";
      })) "an unknown step too")
      (is (has "hooks.takeover.after is shell (a string)" (errs {
        hooks.takeover.after = 3;
      })) "a hook that isn't shell")
      (is (has "hooks.takeover.after.nativ isn't a side" (errs {
        hooks.takeover.after.nativ = "x";
      })) "a side it doesn't have")
      (is (has "handover.hook isn't one of its settings" (errs {
        hook = { };
      })) "a setting it doesn't have")
      (is (has "convert.toKubernets isn't a conversion's setting" (errs {
        convert = {
          volumes = [ "data" ];
          toKubernets = { };
        };
      })) "a direction it doesn't have")
      (is (has "convert needs its volumes" (errs {
        convert.dump = "x";
      })) "a conversion without its volumes")
      (is (
        errs { inherit hooks; } == [ ]
        &&
          errs {
            convert = {
              volumes = [ "data" ];
              dump = "a";
              load = "b";
              ${h.directions.native}.load = "c";
              ${toChart}.dump = "d";
            };
            move.${pairOf "native" forms.chart}.enable = false;
          } == [ ]
      ) "a full set of hooks, a conversion per direction and per switch, a switch's move: fine")
      (is (
        has "move.${toChart} isn't a switch it can make" (
          h.handoverErrors {
            who = "x";
            handover.move.${toChart}.enable = false;
            pairs = h.pairsOf [ forms.image ];
          }
        )
        && has (lib.concatStringsSep ", " (h.pairsOf [ forms.image ])) (
          h.handoverErrors {
            who = "x";
            handover.move."${forms.native}->kubernetes".enable = false;
            pairs = h.pairsOf [ forms.image ];
          }
        )
      ) "a switch the app can't make is refused, with those it can")
      (is (
        !builds (mine {
          handover.hooks.retire.bfore = "x";
        })
      ) "your nixlab.app with an unknown hook doesn't build")
      (is (lib.any (lib.hasInfix "move.${toChart} isn't a switch it can make") (onNativeWith {
        move.${toChart}.enable = false;
      })) "nor a catalog entry naming a switch it can't make")

      # Switches (pairs).
      (is (lib.all (
        k:
        pairOf "kubernetes" k == lib.head (h.pairsOf [ k ])
        && pairOf "native" k == lib.last (h.pairsOf [ k ])
      ) h.kubeForms) "a switch is native to the Kubernetes form, or back")
      (is (lib.all (p: (h.moveFor nextcloud p).enable) (
        h.pairsOf h.kubeForms
      )) "Nextcloud: every switch carries its data (native <-> its chart too)")

      # One-sided volumes (kubernetes = null: native only).
      (is (
        oneSidedVolumes.db.kubernetes == null
        && !(h.onKube oneSidedVolumes.db)
        && h.onKube oneSidedVolumes.data
      ) "kubernetes = null: a volume native only; one without it has both sides")
      (is (
        has
          "volumes.db: native only (kubernetes = null), so a switch doesn't carry its content: its hooks do"
          (oneSidedErrs { })
        && has "volumes.db: native only" (oneSidedErrs {
          hooks.retire.after = "x";
        })
      ) "a one-sided volume without the hooks that carry it (retire.before, takeover.before) is refused")
      (is (
        oneSidedErrs {
          hooks.retire.before = "x";
          hooks.takeover.before = "y";
        } == [ ]
      ) "with them: fine")
      (is (has "volumes.db is native only (kubernetes = null): a conversion can't name it" (oneSidedErrs {
        hooks.takeover.before = "y";
        convert.volumes = [ "db" ];
      })) "a conversion can't name it: the other side has nowhere to load it")
      (is (has "volumes.db has a path on neither side" (
        h.oneSidedErrors {
          who = "x";
          volumes = h.volumesOf {
            volumes.db = {
              size = "1Gi";
              kubernetes = null;
            };
          };
        }
      )) "a volume with no side at all is refused")
      (is
        (
          let
            s = scriptWith {
              paths = base.paths ++ [
                {
                  dir = "/db";
                  repo = "ns-app-db";
                  volume = "db";
                  local = true;
                }
              ];
            };
          in
          lib.hasInfix "/db||" s
          && lib.hasInfix "/d|ns-app-data|" s
          && lib.hasInfix "if [ -n \"$repo\" ] && ! is_empty" s
          && !lib.hasInfix "[ -n \"$repo\" ] && ! is_empty" (scriptWith { })
        )
        "the script: a one-sided volume has no repository (never snapshotted, nothing to restore), the others as before"
      )
      (is
        (
          lib.all (o: !(o.kind == "PersistentVolumeClaim" && o.metadata.name == "${appName}-db")) sidedObjs
          && !(lib.elem "${appName}-db" (
            map (v: v.name) (jobOf "take-over" sidedObjs).spec.template.spec.volumes
          ))
          && lib.elem "${appName}-data" (
            map (v: v.name) (jobOf "take-over" sidedObjs).spec.template.spec.volumes
          )
          && lib.hasInfix "db||" (unitScript (master sidedKube) "nixlab-handover-retire-${appName}")
          && lib.hasInfix "data|${appName}-${appName}-data|" (
            unitScript (master sidedKube) "nixlab-handover-retire-${appName}"
          )
        )
        "your nixlab.app with a native-only volume: no claim for it on Kubernetes, its takeover doesn't mount it; natively it's the app's, never snapshotted"
      )
      (is (
        !builds (sided {
          handover = { };
        })
      ) "and without hooks to carry it, it doesn't build")
      (is (
        let
          o.move = {
            enable = false;
            reason = "all";
            ${toImage}.enable = true;
          };
        in
        !(h.moveFor o fromImage).enable
        && (h.moveFor o fromImage).reason == o.move.reason
        && (h.moveFor o toImage).enable
        && (h.moveFor { } toImage).enable
      ) "move.enable = false is every switch, a switch's own wins, none: carried")
      (is (
        lib.any (lib.hasInfix "can't be carried by its switch ${fromImage} (${oneWay})") (onNativeWith {
          move.${fromImage} = {
            enable = false;
            reason = oneWay;
          };
        })
        && onNativeWith { move.${toImage}.enable = false; } == [ ]
      ) "a refused switch fails the build with its reason; another switch isn't refused")
      (is (
        !builds (mine {
          handover.move.${toImage}.enable = false;
        })
        &&
          (handovers' (mine {
            handover.move.${toImage}.enable = false;
            fresh = true;
          })) == { }
      ) "your nixlab.app: a refused switch doesn't build, unless fresh = true")

      # Conversions per direction and switch.
      (is (
        let
          c = {
            volumes = [ "data" ];
            dump = "shared";
            load = "shared";
            exclude = [ "a" ];
            ${h.directions.kubernetes}.dump = "to-kube";
            ${toChart}.dump = "to-chart";
          };
        in
        (h.convertFor c toChart).dump == c.${toChart}.dump
        && (h.convertFor c toImage).dump == c.${h.directions.kubernetes}.dump
        && (h.convertFor c fromImage).dump == c.dump
        && (h.convertFor c toChart).exclude == c.exclude
        &&
          (h.convertFor {
            volumes = [ "d" ];
            ${pairOf "native" forms.chart}.load = "x";
          } toChart).load == ""
      ) "convert: a switch's own, else its direction's, else the shared one, else none")
      (is (
        h.hooksOn "native" hooks == {
          retire_before = hooks.retire.before;
          retire_after = hooks.retire.after;
          takeover_before = hooks.takeover.before;
          takeover_after = hooks.takeover.after.native;
        }
        && (h.hooksOn "kubernetes" { takeover.after.native = "x"; }) == { }
        && h.hooksOn "native" null == { }
      ) "each side's hooks: a string for both, { native; kubernetes; } for each")

      # No hooks: the same script as before, byte for byte.
      (is (
        scriptWith { } == scriptWith {
          hooks = { };
          runHooks = false;
          kubeForm = forms.chart;
        }
        && !lib.hasInfix "hook" (scriptWith { })
        && !lib.hasInfix "hook" (scriptWith {
          role = "takeover";
        })
        && !lib.hasInfix "hook" (
          script (lib.head (jobOf "retire" nativeObjs).spec.template.spec.containers)
        )
        && !lib.hasInfix "hook" (unitScript nativeNode "nixlab-handover-whoami")
      ) "an app without hooks: no line of them anywhere")

      # Where each hook lands in the script.
      (is
        (
          before "hook_retire_before \"\"" "sid=$(snapshot" (scriptWith {
            hooks.retire_before = "x";
          })
          && before "write_marker \"$handto\"" "pending retire_after" (scriptWith {
            hooks.retire_after = "x";
          })
          && before "mark takeover_before" "write_marker \"$place\" \"$m_from\"" (scriptWith {
            role = "takeover";
            hooks.takeover_before = "x";
          })
          && lib.hasSuffix "\"$role\"\npending takeover_before\n" (scriptWith {
            role = "takeover";
            hooks.takeover_before = "x";
          })
          && !lib.hasInfix "pending takeover_before\n" (scriptWith {
            role = "takeover";
            hooks.takeover_before = "x";
            runHooks = false;
          })
        )
        "natively: retire.before before the snapshots, retire.after after the marker, takeover.before after the restore and its marker, before the app"
      )

      # On Kubernetes: each hook a container of its own, in order.
      (is (
        names restore.initContainers == [
          "nixlab-handover"
          "nixlab-hook-takeover-before"
        ]
        && names restore.containers == [ "done" ]
        && (lib.last restore.initContainers).image == hooks.image
        && lib.elem (lib.head hooks.envFrom) (lib.last restore.initContainers).envFrom
        && lib.hasInfix "mark takeover_after" (script (lib.head restore.initContainers))
        && !lib.hasInfix "\npending takeover_before" (script (lib.head restore.initContainers))
      ) "the takeover Job: the takeover marks them, then takeover.before's container, before the app")
      (is (
        names retire.initContainers == [
          "nixlab-hook-retire-before"
          "nixlab-handover"
        ]
        && names retire.containers == [ "nixlab-hook-retire-after" ]
        && lib.hasInfix "settle=120" (script (lib.head retire.initContainers))
        && lib.hasInfix "settle=0" (script (lib.last retire.initContainers))
        && lib.hasInfix "delete_wait=0" (script (lib.last retire.initContainers))
      ) "the retire Job: retire.before (after the app's pod stops), the retire step, retire.after")
      (is (
        after != null
        && lib.hasInfix "-after-handover-" after.metadata.name
        && after.metadata.annotations."argocd.argoproj.io/sync-wave" == "1"
        && names after.spec.template.spec.containers == [ "nixlab-hook-takeover-after" ]
        && lib.hasInfix hooks.takeover.after.kubernetes (
          script (lib.head after.spec.template.spec.containers)
        )
        && jobOf "after" nativeObjs' == null
        && jobOf "after" kubeObjs == null
      ) "takeover.after on Kubernetes: a Job after the app's workload, its own hook")
      (is (
        let
          inherit (nativeNode'.systemd) services;
          afterUnit = services."nixlab-handover-after-${appUnit}";
          appService = lib.head services."nixlab-handover-${appUnit}".before;
        in
        lib.hasInfix "hook_retire_before \"\"" (unitScript kubeNode' "nixlab-handover-retire-${appName}")
        && lib.hasInfix "pending retire_after" (unitScript kubeNode' "nixlab-handover-retire-${appName}")
        && lib.hasInfix "pending takeover_before" (unitScript nativeNode' "nixlab-handover-${appName}")
        && lib.hasInfix hooks.takeover.after.native afterUnit.script
        && afterUnit.after == [ appService ]
        && lib.elem appService afterUnit.wantedBy
        && !(nativeNode.systemd.services ? nixlab-handover-after-whoami)
      ) "natively: in the handover's units, takeover.after a unit after the app's")

      # retire.running: its own hook, while the side it's leaving is still
      # up (none of the others above are: the app is already stopped by
      # the time they run). takeover has no equivalent.
      (is (has
        "hooks.takeover.running isn't a hook (the hooks are retire.running, retire.before, retire.after, takeover.before, takeover.after): it's one of before, after"
        (errs {
          hooks.takeover.running = "x";
        })
      ) "takeover.running isn't a hook takeover has")
      (is (errs { hooks.retire.running = "x"; } == [ ]) "retire.running on its own: fine")
      (is
        (
          let
            inherit (withRunningNode.systemd) services;
            unit = services."nixlab-handover-running-${appName}";
            # Its own unit (handoverUnitsOf's; the takeover's `before` has it
            # too, the same way the takeover.after test above reads it).
            appService = lib.head services."nixlab-handover-${appName}".before;
          in
          unit.wantedBy == [ appService ]
          && unit.partOf == [ appService ]
          && unit.after == [ appService ]
          && unit.serviceConfig.Type == "oneshot"
          && unit.serviceConfig.RemainAfterExit
          && unit.serviceConfig.ExecStop != ""
          && !(nativeNode'.systemd.services ? "nixlab-handover-running-${appName}")
        )
        "natively: a companion unit next to the app's own, ordered to stop before it (After=, PartOf=, WantedBy=); none without the hook"
      )
      (is
        (
          let
            c = lib.head runningJob.spec.template.spec.containers;
          in
          runningJob != null
          && runningJob.metadata.annotations."argocd.argoproj.io/sync-wave" == "-1"
          && c.name == "nixlab-hook-retire-running"
          && c.volumeMounts or [ ] == [ ]
          && !(runningJob.spec ? ttlSecondsAfterFinished)
          && lib.hasInfix "hook_retire_running \"\"" (script c)
          && !lib.hasInfix "VOLUME_DATA" (script c)
          && jobOf "running" nativeObjs' == null
        )
        "on Kubernetes: a Job of its own, in the sync wave ahead of the rest (before the app's workload is pruned), mounting none of the app's volumes; none without the hook"
      )
    ];

  # nixlab status shows handovers in progress: a node's takeover or retire
  # step that isn't simply done, a takeover waiting in a pod, a retire Job
  # not done.
  handover-status =
    let
      inherit ((mkTools { vars = baseVars; })) status;
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          *nixlab.dev/handover=take-over*)
            echo "whoami whoami-1 2026-12-01T10:00:00Z <none>"
            echo "notes notes-1 <none> CrashLoopBackOff"
            echo "done done-1 <none> <none>"
            ;;
          *nixlab.dev/handover=retire*)
            echo "kuma kuma-handover-0123abcd <none> 2"
            echo "old old-handover-0123abcd 1 <none>"
            ;;
        esac
      '';
      ssh = pkgs.writeShellScriptBin "fake-ssh" ''
        cmd="$(${testLib.sshCommand} "''${@: -1}")"
        case "$cmd" in
          *nixos-upgrade*)
            printf 'success Thu 2026-11-26 03:30:00 UTC\n0\n?\n'
            printf 'handover whoami takeover waiting \nhandover kuma retire ok nothing here\n'
            ;;
          'bash -s') PATH=${kubectl}/bin:$PATH ${pkgs.bash}/bin/bash -s; exit $? ;;
        esac
        exit 0
      '';
    in
    testLib.mkSandboxTest {
      name = "handover-status";
      runtimeInputs = [
        status
        pkgs.gnugrep
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_SSH=${ssh}/bin/fake-ssh";
      steps = [
        {
          desc = "a node's takeover waiting, not one that's done";
          succeed = "nixlab-status > out.txt 2>&1 || true; cat out.txt; grep -cE '^ +handover: whoami takeover waiting' out.txt >/dev/null && ! grep -q 'handover: kuma' out.txt";
        }
        {
          desc = "and no handover line taken for the deployed commit";
          succeed = "! grep -q deployed out.txt";
        }
        {
          desc = "on Kubernetes: a takeover waiting, one failing, a retire Job failing (not the done ones)";
          succeed = "grep -qx 'takeover whoami/whoami-1: waiting for its data since 2026-12-01T10:00:00Z' out.txt && grep -qx 'takeover notes/notes-1: CrashLoopBackOff' out.txt && grep -qx 'retire job kuma/kuma-handover-0123abcd: failed 2 times' out.txt && ! grep -q 'done/done-1\\|old/old-handover' out.txt";
        }
      ];
    };

  # The alerts (NixlabHandoverStuck, NixlabHandoverConflict), with promtool.
  # Moving a native app between nodes (modules/apps/handover/app.nix
  # entryOf, modules/nixos/native/apps common.nix/handover.nix) reuses
  # script.nix's marker: `place`/`handTo` tell two native places apart,
  # additive over `side`/`other` (the runtime, unchanged: no conversion
  # for a move, the same form on both ends). The sandbox test below
  # (handover-scripts) runs the move end to end.
  handover-move =
    let
      base = {
        role = "retire";
        app = "app";
        side = "native";
        base = "s3:x/volsync";
        marker = "ns-app.handover";
        paths = [
          {
            dir = "/d";
            repo = "ns-app-data";
            volume = "data";
          }
        ];
      };
      plain = h.script base;
      takeoverPlain = h.script (base // { role = "takeover"; });
      move = h.script (
        base
        // {
          place = "nodeA";
          handTo = "nodeB";
        }
      );
      moveTakeover = h.script (
        base
        // {
          role = "takeover";
          place = "nodeB";
        }
      );
    in
    expect "handover-move" [
      (is (
        h.script (
          base
          // {
            place = "native";
            handTo = "kubernetes";
          }
        ) == plain
      ) "place/handTo default to side/other: a plain switch's retire script is unchanged")
      (is (
        h.script (
          base
          // {
            role = "takeover";
            place = "native";
          }
        ) == takeoverPlain
      ) "place alone, same default: a plain switch's takeover script is unchanged too")
      (is (
        # lib.escapeShellArg leaves a plain word like this unquoted
        # (no characters needing it): the line reads place=nodeA, not
        # place='nodeA'.
        lib.hasInfix "place=nodeA" move
        && lib.hasInfix "handto=nodeB" move
        && lib.hasInfix "write_marker \"$handto\" \"$place\" \"$id\"" move
      ) "a move's retire hands its data over to the taker's own place (handTo), from this one (place)")
      (is
        (
          lib.hasInfix "place=nodeB" moveTakeover
          && lib.hasInfix "[ \"$m_side\" = \"$place\" ]" moveTakeover
          && lib.hasInfix "[ \"$m_side\" != \"$place\" ]" moveTakeover
        )
        "a move's takeover checks the marker against its own place, not a generic \"native\" every native node would share"
      )
    ];

  handover-rules = promtoolRules "handover-rules" {
    suites = [
      {
        rules = import ../../modules/core/monitoring/rules.nix;
        tests = import ../promtool/handover-rules-test.nix;
      }
    ];
  };

  # The scripts, against a stand-in restic over a directory (the bucket).
  handover-scripts =
    let
      restic = pkgs.writeShellScriptBin "restic" ''
        echo "restic $*" >> "$HOME/calls"
        repo="" args=()
        while [ $# -gt 0 ]; do
          case "$1" in
            -r) repo=$FAKE_S3/''${2##*/}; shift 2 ;;
            *) args+=("$1"); shift ;;
          esac
        done
        set -- "''${args[@]}"
        # Repositories named in $FAKE_S3/.down can't be reached (S3 down);
        # in .denied, S3 refuses the keys; in .broken, restic fails with an
        # error nobody knows (each as restic 0.18 says it: "Is there a
        # repository" with any failure to open the config); in .readonly,
        # they can be read but not written.
        listed() { grep -qx "''${repo##*/}" "$FAKE_S3/$1" 2>/dev/null; }
        if listed .down; then
          echo "Fatal: unable to open config file: Get \"https://s3.example/\": connection refused" >&2
          exit 1
        fi
        if listed .denied; then
          printf 'Fatal: unable to open config file: Stat: Access Denied.\nIs there a repository at the following location?\n%s\n' "$repo" >&2
          exit 1
        fi
        if listed .broken; then
          printf 'Fatal: unable to open config file: something unexpected\nIs there a repository at the following location?\n%s\n' "$repo" >&2
          exit 1
        fi
        case "$1" in
          init | backup)
            if listed .readonly; then
              echo "Fatal: client.PutObject: Access Denied." >&2
              exit 1
            fi
            ;;
        esac
        next() { n=$(( $(cat "$FAKE_S3/.n" 2>/dev/null || echo 0) + 1 )); echo $n > "$FAKE_S3/.n"; echo "snap$n"; }
        case "$1" in
          cat)
            if [ ! -e "$repo/config" ]; then
              printf 'Fatal: repository does not exist: unable to open config file: Stat: The specified key does not exist.\nIs there a repository at the following location?\n%s\n' "$repo" >&2
              exit 10
            fi
            ;;
          init) mkdir -p "$repo/snaps"; touch "$repo/config" ;;
          snapshots) if [ -n "$(ls "$repo/snaps" 2>/dev/null)" ]; then echo '[{"id":"x"}]'; else echo '[]'; fi ;;
          backup)
            [ -e "$repo/config" ] || exit 1
            id=$(next)
            mkdir -p "$repo/snaps/$id"
            case " $* " in
              *" --stdin "*) cat > "$repo/snaps/$id/marker" ;;
              *" .nixlab-convert "*)
                mkdir -p "$repo/snaps/$id/.nixlab-convert"
                cp -a .nixlab-convert/. "$repo/snaps/$id/.nixlab-convert/"
                echo '{"message_type":"summary","snapshot_id":"'"$id"'"}'
                ;;
              *)
                cp -a ./. "$repo/snaps/$id/"
                # --exclude <dir>/<name>: left out (by its name, at the top).
                prev=""
                for a in "$@"; do
                  if [ "$prev" = --exclude ]; then rm -rf "$repo/snaps/$id/''${a##*/}"; fi
                  prev=$a
                done
                echo '{"message_type":"summary","snapshot_id":"'"$id"'"}'
                ;;
            esac
            echo "$id" > "$repo/latest" ;;
          dump) [ -e "$repo/latest" ] || exit 1; cat "$repo/snaps/$(cat "$repo/latest")/marker" ;;
          restore) cp -a "$repo/snaps/$2/." "$4/" ;;
        esac
      '';
      base = "s3:s3.example/bucket/volsync";
      mk =
        name: args:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            restic
            pkgs.coreutils
          ];
          text = h.script (
            {
              app = "app";
              inherit base;
              marker = "ns-app.handover";
              oldRepo = "ns-app";
              poll = 1;
              wait = 3;
              metricsDir = "metrics";
            }
            // args
          );
        };
      kubeRetire = lib.getExe (
        mk "kube-retire" {
          role = "retire";
          side = "kubernetes";
          paths = [
            {
              dir = "kube/data";
              repo = "ns-app-data";
            }
          ];
        }
      );
      kubeTakeover = lib.getExe (
        mk "kube-takeover" {
          role = "takeover";
          side = "kubernetes";
          paths = [
            {
              dir = "kube/data";
              repo = "ns-app-data";
            }
          ];
        }
      );
      # As on the node: it holds by exiting 4, and leaves a status line and
      # a retry file.
      nativeTakeoverWith =
        args:
        lib.getExe (
          mk "native-takeover" (
            {
              role = "takeover";
              side = "native";
              holdExit = true;
              statusDir = "status";
              paths = [
                {
                  dir = "native/app";
                  repo = "ns-app-data";
                }
              ];
            }
            // args
          )
        );
      nativeTakeover = nativeTakeoverWith { };
      # Waiting longer before it holds: for S3 coming back meanwhile.
      patientTakeover = nativeTakeoverWith { wait = 15; };
      nativeRetire = lib.getExe (
        mk "native-retire" {
          role = "retire";
          side = "native";
          paths = [
            {
              dir = "native/app";
              repo = "ns-app-data";
            }
          ];
        }
      );
      # Moving a native app between two native nodes: both ends are
      # "native" (side, other: no conversion, the same form on both), but
      # each node its own place (nodeA, nodeB), so the marker tells them
      # apart; a retire's handTo is explicit (the taker's place), not the
      # default flip to "kubernetes".
      moveRetire =
        from: to:
        lib.getExe (
          mk "move-retire-${from}" {
            role = "retire";
            side = "native";
            place = from;
            handTo = to;
            paths = [
              {
                dir = "${from}/app";
                repo = "ns-app-data";
              }
            ];
          }
        );
      moveTakeover =
        place:
        lib.getExe (
          mk "move-takeover-${place}" {
            role = "takeover";
            side = "native";
            inherit place;
            holdExit = true;
            statusDir = "status";
            paths = [
              {
                dir = "${place}/app";
                repo = "ns-app-data";
              }
            ];
          }
        );
      dropRetire = lib.getExe (
        mk "drop-retire" {
          role = "retire";
          side = "kubernetes";
          keepOldData = false;
          paths = [
            {
              dir = "kube/data";
              repo = "ns-app-data";
            }
          ];
        }
      );
      # A conversion (here a stand-in: notes.txt carried as notes.bak), and
      # a subPath on Kubernetes (the volume's app/).
      convRetire = lib.getExe (
        mk "conv-retire" {
          role = "retire";
          side = "native";
          dump = "cp notes.txt .nixlab-convert/notes.bak";
          paths = [
            {
              dir = "native/app";
              repo = "ns-app-data";
              exclude = [ "notes.txt" ];
              convert = true;
            }
          ];
        }
      );
      convTakeover = lib.getExe (
        mk "conv-takeover" {
          role = "takeover";
          side = "kubernetes";
          load = "cp .nixlab-convert/notes.bak notes.txt";
          paths = [
            {
              dir = "kube/data/app";
              repo = "ns-app-data";
              exclude = [ "notes.txt" ];
              convert = true;
            }
          ];
        }
      );
      # Hooks (hooks.<step>.<when>): each writes a line with its environment
      # to $HOME/hooks.log, and fails while $HOME/fail-<hook> exists.
      hookSh = name: ''
        echo "${name} $SIDE $DIRECTION $FROM->$TO id=$HANDOVER_ID vols=$VOLUMES data=$VOLUME_DATA" >> "$HOME/hooks.log"
        if [ -e "$HOME/fail-${name}" ]; then exit 1; fi
      '';
      # retire.running on Kubernetes has no volumes (no VOLUME_DATA at
      # all): unlike the others, its hook can't touch $VOLUME_DATA.
      hookShNoVol = name: ''
        echo "${name} $SIDE $DIRECTION $FROM->$TO id=$HANDOVER_ID vols=$VOLUMES" >> "$HOME/hooks.log"
        if [ -e "$HOME/fail-${name}" ]; then exit 1; fi
      '';
      allHooks = {
        retire_before = hookSh "retire.before";
        retire_running = hookSh "retire.running";
        retire_after = hookSh "retire.after";
        takeover_before = hookSh "takeover.before";
        takeover_after = hookSh "takeover.after";
      };
      # The test app's Kubernetes form, its switches and their directions;
      # its volume's directory on each side.
      form = h.forms.chart;
      toKube = h.pairOf "kubernetes" form;
      toNative = h.pairOf "native" form;
      inherit (h) directions;
      nativeData = "native/app";
      kubeData = "kube/data";
      hookPaths = dir: [
        {
          inherit dir;
          repo = "ns-app-data";
          volume = "data";
        }
      ];
      # Natively: run in the script (takeover.after: a unit of its own,
      # role = "hook"). On Kubernetes: marked pending, each run by its own
      # container (role = "hook"). The app's Kubernetes form: its chart.
      hooked =
        name: args:
        lib.getExe (
          mk name (
            {
              hooks = allHooks;
              kubeForm = form;
              statusDir = "status";
            }
            // args
          )
        );
      nativeHookRetire = hooked "native-hook-retire" {
        role = "retire";
        side = "native";
        paths = hookPaths nativeData;
      };
      nativeHookTakeover = hooked "native-hook-takeover" {
        role = "takeover";
        side = "native";
        holdExit = true;
        paths = hookPaths nativeData;
      };
      nativeHook =
        point:
        hooked "native-hook-${point}" {
          role = "hook";
          hookPoint = point;
          side = "native";
          paths = hookPaths nativeData;
        };
      kubeHookRetire = hooked "kube-hook-retire" {
        role = "retire";
        side = "kubernetes";
        runHooks = false;
        paths = hookPaths kubeData;
      };
      kubeHookTakeover = hooked "kube-hook-takeover" {
        role = "takeover";
        side = "kubernetes";
        runHooks = false;
        paths = hookPaths kubeData;
      };
      kubeHook =
        point:
        hooked "kube-hook-${point}" {
          role = "hook";
          hookPoint = point;
          side = "kubernetes";
          paths = hookPaths kubeData;
        };
      # retire.running on Kubernetes: no volumes (the app's pod still has
      # them), unlike the other hooks' containers above, so its own hook
      # body (hookShNoVol) never touches $VOLUME_DATA.
      kubeHookRunning = hooked "kube-hook-retire-running" {
        role = "hook";
        hookPoint = "retire_running";
        side = "kubernetes";
        paths = [ ];
        hooks.retire_running = hookShNoVol "retire.running";
      };
      hooksRan = "cut -d' ' -f1 hooks.log | paste -sd' '";
      metric = "metrics/handover-app";
      marker = "$FAKE_S3/ns-app.handover/snaps/$(cat $FAKE_S3/ns-app.handover/latest)/marker";
      fresh = "rm -rf $FAKE_S3 kube native metrics status calls; mkdir -p $FAKE_S3 kube/data native/app";
      # The app's backups (no marker), in the repository of its path.
      backups =
        repo: dir:
        "restic -r ${base}/${repo} init; echo x > ${dir}/f; (cd ${dir} && restic -r ${base}/${repo} backup --json . >/dev/null); rm ${dir}/f";
      # The marker, written as the other side would.
      markerSays =
        m:
        "restic -r ${base}/ns-app.handover init; printf '${m}' | restic -r ${base}/ns-app.handover backup --stdin --stdin-filename marker >/dev/null";
      waitingFor =
        side: reason:
        "grep -qx 'nixlab_handover_waiting{app=\"app\",side=\"${side}\",role=\"takeover\",reason=\"${reason}\"} 1' ${metric}-takeover.prom";
    in
    testLib.mkSandboxTest {
      name = "handover-scripts";
      runtimeInputs = [
        pkgs.gnugrep
        restic
      ];
      setup = ''
        cd $HOME
        export FAKE_S3=$HOME/s3
      '';
      steps = [
        {
          desc = "a new app: nothing anywhere, it starts at once";
          succeed = "${fresh}; ${nativeTakeover} && grep -qx 'nixlab_handover_waiting{app=\"app\",side=\"native\",role=\"takeover\"} 0' ${metric}-takeover.prom && ! grep -q restore calls";
        }
        {
          desc = "and the marker says its data lives there, for the other side";
          succeed = "grep -qx side=native ${marker} && grep -qx taken=1 ${marker}";
        }
        {
          desc = "nothing to hand over: the retire step does nothing";
          succeed = "${fresh}; ${kubeRetire} && [ ! -e $FAKE_S3/ns-app.handover ]";
        }
        {
          desc = "data on Kubernetes, the app now native: a final snapshot, the marker for native, the path stamped";
          succeed = ''
            echo hello > kube/data/file
            ${kubeRetire}
            grep -qx side=native ${marker}
            grep -qx from=kubernetes ${marker}
            grep -qx taken=0 ${marker}
            grep -q '^snap=ns-app-data:snap' ${marker}
            [ "$(cat kube/data/.nixlab-retired)" = "$(sed -n 's/^id=//p' ${marker})" ]
          '';
        }
        {
          desc = "and only once";
          succeed = "n=$(grep -c 'backup' calls); ${kubeRetire}; [ \"$(grep -c 'backup' calls)\" = $n ]";
        }
        {
          desc = "empty natively, a marker for native: restored, and the marker taken";
          succeed = "${nativeTakeover} && [ \"$(cat native/app/file)\" = hello ] && grep -qx taken=1 ${marker} && grep -qx side=native ${marker}";
        }
        {
          desc = "a taken marker: nothing again";
          succeed = "n=$(grep -c restore calls); ${nativeTakeover}; [ \"$(grep -c restore calls)\" = $n ]";
        }
        {
          desc = "data of its own and a marker waiting for it: a conflict, it refuses to start";
          succeed = ''
            rm -rf native/app; mkdir -p native/app kube/data; rm -f kube/data/.nixlab-retired
            echo again > kube/data/file; ${kubeRetire}
            echo mine > native/app/file
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 3 ]
            grep -q CONFLICT err
            [ "$(cat native/app/file)" = mine ]
            grep -q '^app takeover conflict ' status/app.takeover
            grep -qx 'nixlab_handover_conflict{app="app",side="native",role="takeover"} 1' ${metric}-takeover.prom
            grep -qx taken=0 ${marker}
          '';
        }
        {
          desc = "data of its own, older than a handover the other side took: a conflict too";
          succeed = ''
            ${fresh}; echo new > kube/data/file; ${kubeRetire}; ${nativeTakeover}
            rm kube/data/.nixlab-retired
            rc=0; ${kubeTakeover} 2>err || rc=$?
            [ $rc = 3 ]
            grep -q 'older than that' err
            [ "$(cat kube/data/file)" = new ]
          '';
        }
        {
          desc = "the data's side knowing nothing of a switch (an upgrade): it starts, and says where the data lives";
          succeed = "${fresh}; echo old > kube/data/file; ${kubeTakeover} && grep -qx side=kubernetes ${marker}";
        }
        {
          desc = "then a switch: the empty side waits for the data, which is handed over";
          succeed = "( sleep 1; ${kubeRetire} ) & ${nativeTakeover}; wait; [ \"$(cat native/app/file)\" = old ]";
        }
        {
          desc = "no marker, but backups elsewhere: it waits, then holds, and never starts empty (on Kubernetes it waits on)";
          succeed = ''
            ${fresh}; ${backups "ns-app-data" "kube/data"}
            rc=0; timeout 8 ${kubeTakeover} 2>err || rc=$?
            [ $rc = 124 ]
            grep -q 'HELD after 3 seconds: it has backups but no marker' err
            [ -z "$(ls -A kube/data)" ]
            ${waitingFor "kubernetes" "backups-without-marker"}
            [ ! -e $FAKE_S3/ns-app.handover ]
          '';
        }
        {
          desc = "natively it holds by exiting 4 (systemd tries again), with a status line and a retry file for the unit";
          succeed = ''
            ${fresh}; ${backups "ns-app-data" "native/app"}
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 4 ]
            [ -z "$(ls -A native/app)" ]
            ${waitingFor "native" "backups-without-marker"}
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 0' ${metric}-takeover.prom
            [ "$(cat status/app.takeover)" = "app takeover held backups-without-marker" ]
            [ -e status/app.takeover.retry ]
          '';
        }
        {
          # Killed (its own run; systemd's control-group kill hits the
          # same process) while it's still polling, not holding or
          # failing on its own: on_exit's EXIT trap alone wouldn't see a
          # non-zero $? for a bare SIGTERM (bash can read it back as 0),
          # so without the signal traps too, no retry file would be left
          # and nothing would ever start it again.
          desc = "killed by a signal while it waits (a shutdown; systemd's own kill): it still leaves a retry file, not stuck waiting on nothing forever";
          succeed = ''
            ${fresh}; ${backups "ns-app-data" "native/app"}
            ${nativeTakeover} 2>err &
            pid=$!
            sleep 1
            kill -TERM "$pid"
            rc=0; wait "$pid" || rc=$?
            [ "$rc" != 0 ]
            [ -e status/app.takeover.retry ]
            [ -z "$(ls -A native/app)" ]
          '';
        }
        {
          desc = "the old native layout's backups count too";
          succeed = "${fresh}; ${backups "ns-app" "native/app"}; rc=0; ${nativeTakeover} 2>err || rc=$?; [ $rc = 4 ] && ${waitingFor "native" "backups-without-marker"}";
        }
        {
          desc = "the marker can't be read (S3 down), nothing here: it holds, saying so, and writes no marker";
          succeed = ''
            ${fresh}; echo ns-app.handover > $FAKE_S3/.down
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 4 ]
            grep -q "the handover marker can't be read" err
            ${waitingFor "native" "marker-unreadable"}
            [ -z "$(ls -A native/app)" ]
            [ ! -e $FAKE_S3/ns-app.handover ]
          '';
        }
        {
          desc = "the marker can't be read while a handover waits for this side: restored once S3 is back";
          succeed = ''
            ${fresh}; echo data > kube/data/file; ${kubeRetire}
            echo ns-app.handover > $FAKE_S3/.down
            ( sleep 3; rm $FAKE_S3/.down ) &
            ${patientTakeover} 2>err; wait
            grep -q "the handover marker can't be read" err
            [ "$(cat native/app/file)" = data ]
            grep -qx taken=1 ${marker}
            grep -qx 'nixlab_handover_waiting{app="app",side="native",role="takeover"} 0' ${metric}-takeover.prom
          '';
        }
        {
          desc = "no marker and the backups can't be read: it holds (it can't tell they're empty)";
          succeed = ''
            ${fresh}; ${backups "ns-app-data" "native/app"}; echo ns-app-data > $FAKE_S3/.down
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 4 ]
            grep -q "its backups can't be read" err
            ${waitingFor "native" "backups-unreadable"}
            [ -z "$(ls -A native/app)" ]
          '';
        }
        {
          desc = "S3 refuses the keys for the marker (Access Denied; restic asks \"Is there a repository?\" with it): it holds, never a new app";
          succeed = ''
            ${fresh}
            echo ns-app.handover > $FAKE_S3/.denied
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 4 ]
            grep -q 'Access Denied' err
            ${waitingFor "native" "marker-unreadable"}
            [ "$(cat status/app.takeover)" = "app takeover held marker-unreadable" ]
            [ -z "$(ls -A native/app)" ]
          '';
        }
        {
          desc = "no marker, and S3 refuses the keys for the backups: it holds, never a new app";
          succeed = ''
            ${fresh}
            ${backups "ns-app-data" "kube/data"}
            echo ns-app-data > $FAKE_S3/.denied
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 4 ]
            ${waitingFor "native" "backups-unreadable"}
            [ -z "$(ls -A native/app)" ]
            [ ! -e $FAKE_S3/ns-app.handover ]
          '';
        }
        {
          desc = "an error restic doesn't explain, reading the marker or the backups: it holds, never a new app";
          succeed = ''
            ${fresh}
            echo ns-app.handover > $FAKE_S3/.broken
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 4 ]
            grep -q 'something unexpected' err
            ${waitingFor "native" "marker-unreadable"}
            [ -z "$(ls -A native/app)" ]
            rm $FAKE_S3/.broken
            ${backups "ns-app-data" "kube/data"}
            echo ns-app-data > $FAKE_S3/.broken
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 4 ]
            ${waitingFor "native" "backups-unreadable"}
            [ -z "$(ls -A native/app)" ]
            [ ! -e $FAKE_S3/ns-app.handover ]
          '';
        }
        {
          desc = "repositories restic says positively don't exist (exit 10): a new app, which starts";
          succeed = ''
            ${fresh}
            ${nativeTakeover}
            [ "$(cat status/app.takeover)" = "app takeover ok new" ]
            grep -qx side=native ${marker}
          '';
        }
        {
          desc = "a new app whose marker can't be written: it starts, but the run failed (a retry file); the next run writes it";
          succeed = ''
            ${fresh}
            echo ns-app.handover > $FAKE_S3/.readonly
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 0 ]
            grep -q "can't create the repository .*/ns-app.handover: Fatal: client.PutObject: Access Denied." err
            grep -q "can't write the handover marker" err
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 1' ${metric}-takeover.prom
            [ "$(cat status/app.takeover)" = "app takeover failed marker-write" ]
            [ -e status/app.takeover.retry ]
            [ ! -e $FAKE_S3/ns-app.handover/latest ]
            rm $FAKE_S3/.readonly status/app.takeover.retry
            echo started > native/app/file
            ${nativeTakeover}
            grep -qx side=native ${marker}
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 0' ${metric}-takeover.prom
            grep -q '^app takeover ok' status/app.takeover
          '';
        }
        {
          desc = "data of its own and a marker that can't be written: it starts, but the run failed; the next run writes it";
          succeed = ''
            ${fresh}
            echo old > native/app/file
            restic -r ${base}/ns-app.handover init
            echo ns-app.handover > $FAKE_S3/.readonly
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 0 ]
            grep -q "can't write the handover marker" err
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 1' ${metric}-takeover.prom
            [ "$(cat status/app.takeover)" = "app takeover failed marker-write" ]
            [ -e status/app.takeover.retry ]
            rm $FAKE_S3/.readonly
            ${nativeTakeover}
            grep -qx side=native ${marker}
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 0' ${metric}-takeover.prom
          '';
        }
        {
          desc = "a repository that can't be created: the retire step says so, and fails";
          succeed = ''
            ${fresh}
            echo d > kube/data/file
            echo ns-app-data > $FAKE_S3/.readonly
            rc=0; ${kubeRetire} 2>err || rc=$?
            [ $rc = 1 ]
            grep -q "can't create the repository .*/ns-app-data: Fatal: client.PutObject: Access Denied." err
            grep -qx 'nixlab_handover_failed{app="app",side="kubernetes",role="retire"} 1' ${metric}-retire.prom
            [ ! -e kube/data/.nixlab-retired ]
          '';
        }
        {
          desc = "a restore whose marker can't be written: the run fails, and the next one restores again (not a conflict)";
          succeed = ''
            ${fresh}
            echo data > kube/data/file
            ${kubeRetire}
            echo ns-app.handover > $FAKE_S3/.readonly
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 1 ]
            [ -e status/app.takeover.retry ]
            grep -qx taken=0 ${marker}
            rm $FAKE_S3/.readonly
            ${nativeTakeover}
            [ "$(cat native/app/file)" = data ]
            grep -qx taken=1 ${marker}
            [ ! -e native/app/.nixlab-restoring ]
          '';
        }
        {
          desc = "a restore that stopped right after its marker: the next run finishes it";
          succeed = ''
            touch native/app/.nixlab-restoring
            ${nativeTakeover}
            [ ! -e native/app/.nixlab-restoring ]
            [ "$(cat native/app/file)" = data ]
          '';
        }
        {
          desc = "a reclaim whose marker can't be written: the run fails, and the next one reclaims again (not a conflict)";
          succeed = ''
            ${fresh}
            echo mine > kube/data/file
            ${kubeRetire}
            echo ns-app.handover > $FAKE_S3/.readonly
            rc=0; ${kubeTakeover} 2>err || rc=$?
            [ $rc = 1 ]
            rm $FAKE_S3/.readonly
            ${kubeTakeover}
            [ ! -e kube/data/.nixlab-retired ]
            [ "$(cat kube/data/file)" = mine ]
            grep -qx side=kubernetes ${marker}
          '';
        }
        {
          desc = "the marker says the data is on the other side, whose retire never comes: it holds";
          succeed = ''
            ${fresh}; ${markerSays "side=kubernetes\nfrom=kubernetes\nid=x\ntaken=1\n"}
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 4 ]
            grep -q "hasn't handed it over yet" err
            ${waitingFor "native" "retire-pending"}
            [ -z "$(ls -A native/app)" ]
          '';
        }
        {
          desc = "on Kubernetes, held, it goes on looking (less often), and restores when the handover comes";
          succeed = ''
            ${fresh}; echo late > native/app/file
            ${markerSays "side=native\nfrom=native\nid=x\ntaken=1\n"}
            ( sleep 5; ${nativeRetire} ) &
            timeout 30 ${kubeTakeover} 2>err; wait
            grep -q 'HELD after 3 seconds' err
            [ "$(cat kube/data/file)" = late ]
            grep -qx taken=1 ${marker}
          '';
        }
        {
          desc = "a restore that fails: the run fails (the app doesn't start), and the next one restores";
          succeed = ''
            ${fresh}; echo data > kube/data/file; ${kubeRetire}
            echo ns-app-data > $FAKE_S3/.down
            rc=0; ${nativeTakeover} 2>err || rc=$?
            [ $rc = 1 ]
            grep -q 'FAILED (exit 1)' err
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 1' ${metric}-takeover.prom
            [ "$(cat status/app.takeover)" = "app takeover failed exit 1" ]
            [ -e status/app.takeover.retry ]
            [ ! -e native/app/file ]
            grep -qx taken=0 ${marker}
            rm $FAKE_S3/.down
            ${nativeTakeover}
            [ "$(cat native/app/file)" = data ]
            grep -qx taken=1 ${marker}
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 0' ${metric}-takeover.prom
          '';
        }
        {
          desc = "a retire that fails (S3 down): no marker, no stamp, it says so; the next run hands over";
          succeed = ''
            ${fresh}; echo d > kube/data/file; echo ns-app-data > $FAKE_S3/.down
            rc=0; ${kubeRetire} 2>err || rc=$?
            [ $rc = 1 ]
            grep -qx 'nixlab_handover_failed{app="app",side="kubernetes",role="retire"} 1' ${metric}-retire.prom
            [ ! -e kube/data/.nixlab-retired ]
            [ ! -e $FAKE_S3/ns-app.handover/latest ]
            rm $FAKE_S3/.down
            ${kubeRetire}
            grep -qx side=native ${marker}
            [ -e kube/data/.nixlab-retired ]
            grep -qx 'nixlab_handover_failed{app="app",side="kubernetes",role="retire"} 0' ${metric}-retire.prom
          '';
        }
        {
          desc = "a handover arriving while it waits is restored";
          succeed = ''
            ${fresh}; echo late > native/app/file
            ( sleep 1; ${nativeRetire} ) &
            restic -r ${base}/ns-app.handover init
            printf 'side=native\nfrom=native\nid=x\ntaken=1\n' | restic -r ${base}/ns-app.handover backup --stdin --stdin-filename marker
            ${kubeTakeover}; wait
            [ "$(cat kube/data/file)" = late ] && grep -qx side=kubernetes ${marker} && grep -qx taken=1 ${marker}
          '';
        }
        {
          desc = "back again: the old data on the side it returns to is set aside, not overwritten";
          succeed = ''
            ${fresh}; echo first > kube/data/file; ${kubeRetire}; ${nativeTakeover}
            echo second > native/app/file; ${nativeRetire}; ${kubeTakeover}
            [ "$(cat kube/data/file)" = second ] && ls -d kube/data/.nixlab-retired-* && [ "$(cat kube/data/.nixlab-retired-*/file)" = first ]
          '';
        }
        {
          desc = "a handover never taken: the side that made it keeps its data when it's selected again";
          succeed = "${fresh}; echo mine > kube/data/file; ${kubeRetire}; ${kubeTakeover} && [ ! -e kube/data/.nixlab-retired ] && [ \"$(cat kube/data/file)\" = mine ] && grep -qx side=kubernetes ${marker}";
        }
        {
          desc = "a conversion: dumped before the snapshot, which carries the dump in place of what it replaces; loaded after the restore, into the subPath";
          succeed = ''
            ${fresh}; echo note > native/app/notes.txt; echo other > native/app/keep
            ${convRetire}
            snap=$(ls $FAKE_S3/ns-app-data/snaps | tail -1)
            [ ! -e $FAKE_S3/ns-app-data/snaps/$snap/notes.txt ] && [ -e $FAKE_S3/ns-app-data/snaps/$snap/.nixlab-convert/notes.bak ]
            [ ! -e native/app/.nixlab-convert ] && [ -e native/app/.nixlab-retired ]
            ${convTakeover}
            [ "$(cat kube/data/app/notes.txt)" = note ] && [ "$(cat kube/data/app/keep)" = other ] && [ ! -e kube/data/app/.nixlab-convert ]
          '';
        }
        {
          desc = "keepOldData = false: deleted once taken over, not before";
          succeed = ''
            ${fresh}; echo bye > kube/data/file; ${dropRetire}
            [ -e kube/data/file ]
            ${nativeTakeover}; ${dropRetire}
            [ -z "$(ls -A kube/data)" ] && [ "$(cat native/app/file)" = bye ]
          '';
        }
        {
          desc = "hooks, natively: retire.before before the snapshot, retire.after after the marker, with their environment";
          succeed = ''
            ${fresh}; rm -f hooks.log fail-*; echo hi > ${nativeData}/file
            ${nativeHookRetire}
            [ "$(${hooksRan})" = "retire.before retire.after" ]
            grep -qx 'retire.before native ${directions.kubernetes} ${toKube} id= vols=data data=${nativeData}' hooks.log
            grep -qx "retire.after native ${directions.kubernetes} ${toKube} id=$(sed -n 's/^id=//p' ${marker}) vols=data data=${nativeData}" hooks.log
            [ ! -e ${nativeData}/.nixlab-hook-retire_after ]
            [ -e ${nativeData}/.nixlab-retired ]
            [ -z "$(ls -A "$FAKE_S3"/ns-app-data/snaps/* | grep nixlab-hook)" ]
          '';
        }
        {
          desc = "nothing more to hand over: no hook again";
          succeed = "${nativeHookRetire}; [ \"$(${hooksRan})\" = 'retire.before retire.after' ]";
        }
        {
          desc = "on Kubernetes the takeover only marks its hooks pending; each one's container runs it once";
          succeed = ''
            ${kubeHookTakeover}
            [ "$(cat ${kubeData}/file)" = hi ]
            grep -qx taken=1 ${marker}
            [ "$(${hooksRan})" = "retire.before retire.after" ]
            [ -s ${kubeData}/.nixlab-hook-takeover_before ]
            [ -s ${kubeData}/.nixlab-hook-takeover_after ]
            ${kubeHook "takeover_before"}
            id=$(sed -n 's/^id=//p' ${marker})
            grep -qx "takeover.before kubernetes ${directions.kubernetes} ${toKube} id=$id vols=data data=${kubeData}" hooks.log
            [ ! -e ${kubeData}/.nixlab-hook-takeover_before ]
            ${kubeHook "takeover_before"}; ${kubeHook "takeover_after"}; ${kubeHook "takeover_after"}
            [ "$(${hooksRan})" = "retire.before retire.after takeover.before takeover.after" ]
          '';
        }
        {
          desc = "and back: the retire Job marks retire.after pending, its container runs it; retire.before's runs only with data to hand over";
          succeed = ''
            echo back > ${kubeData}/file
            ${kubeHook "retire_before"}
            ${kubeHookRetire}
            [ -s ${kubeData}/.nixlab-hook-retire_after ]
            [ -e ${kubeData}/.nixlab-retired ]
            ${kubeHook "retire_after"}; ${kubeHook "retire_before"}
            [ ! -e ${kubeData}/.nixlab-hook-retire_after ]
            [ "$(${hooksRan})" = "retire.before retire.after takeover.before takeover.after retire.before retire.after" ]
            grep -qx 'retire.before kubernetes ${directions.native} ${toNative} id= vols=data data=${kubeData}' hooks.log
          '';
        }
        {
          desc = "a failing takeover.before fails the takeover (alerting), and runs again on the next run, which starts the app";
          succeed = ''
            touch fail-takeover.before
            rc=0; ${nativeHookTakeover} || rc=$?
            [ $rc = 1 ]
            [ "$(cat ${nativeData}/file)" = back ]
            [ -s ${nativeData}/.nixlab-hook-takeover_before ]
            [ -e status/app.takeover.retry ]
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 1' ${metric}-takeover.prom
            rm fail-takeover.before
            ${nativeHookTakeover}
            [ ! -e ${nativeData}/.nixlab-hook-takeover_before ]
            [ "$(grep -c '^takeover.before native ${directions.native} ${toNative} ' hooks.log)" = 2 ]
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover"} 0' ${metric}-takeover.prom
          '';
        }
        {
          desc = "takeover.after natively: its own unit's run, after the app starts; failing, it's tried again";
          succeed = ''
            touch fail-takeover.after
            rc=0; ${nativeHook "takeover_after"} || rc=$?
            [ $rc = 1 ]
            [ -s ${nativeData}/.nixlab-hook-takeover_after ]
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="takeover-after"} 1' ${metric}-takeover-after.prom
            rm fail-takeover.after
            ${nativeHook "takeover_after"}; ${nativeHook "takeover_after"}
            [ ! -e ${nativeData}/.nixlab-hook-takeover_after ]
            [ "$(grep -c '^takeover.after native ${directions.native} ${toNative} ' hooks.log)" = 2 ]
          '';
        }
        {
          desc = "a failing retire.before: nothing handed over (no marker for the other side), and tried again";
          succeed = ''
            ${fresh}; rm -f hooks.log; echo hi > ${nativeData}/file; touch fail-retire.before
            rc=0; ${nativeHookRetire} || rc=$?
            [ $rc = 1 ]
            [ ! -e $FAKE_S3/ns-app.handover ]
            [ ! -e ${nativeData}/.nixlab-retired ]
            rm fail-retire.before; ${nativeHookRetire}
            [ "$(${hooksRan})" = "retire.before retire.before retire.after" ]
            grep -qx side=kubernetes ${marker}
          '';
        }
        {
          # Natively, retire.running has no pending marker of its own (its
          # "once" is the companion unit's: modules/nixos/native/apps/
          # handover.nix), so the script runs it unconditionally, every
          # time it's asked - whether that's a genuine handover or a plain
          # restart/reboot's stop (docs: Hooks and conversions). It gets
          # VOLUME_DATA, as the app's own filesystem is right there.
          desc = "retire.running, natively: runs every time it's invoked, with the app's own volume";
          succeed = ''
            ${fresh}; rm -f hooks.log fail-*; echo hi > ${nativeData}/file
            ${nativeHook "retire_running"}
            ${nativeHook "retire_running"}
            [ "$(${hooksRan})" = "retire.running retire.running" ]
            grep -qx 'retire.running native ${directions.kubernetes} ${toKube} id= vols=data data=${nativeData}' hooks.log
            [ -e ${nativeData}/file ]
          '';
        }
        {
          desc = "retire.running, natively: a failing run still shows (alerting), without touching the app's data";
          succeed = ''
            touch fail-retire.running
            rc=0; ${nativeHook "retire_running"} || rc=$?
            [ $rc = 1 ]
            grep -qx 'nixlab_handover_failed{app="app",side="native",role="retire-running"} 1' ${metric}-retire-running.prom
            rm fail-retire.running
            [ "$(cat ${nativeData}/file)" = hi ]
          '';
        }
        {
          # On Kubernetes its container mounts no volumes (the app's pod
          # still has them): no VOLUME_DATA, VOLUMES empty, and nothing it
          # could touch on the app's data even if it tried.
          desc = "retire.running, on Kubernetes: runs with none of the app's volumes";
          succeed = ''
            ${fresh}; rm -f hooks.log fail-*
            ${kubeHookRunning}
            [ "$(${hooksRan})" = "retire.running" ]
            grep -qx 'retire.running kubernetes ${directions.native} ${toNative} id= vols=' hooks.log
          '';
        }
        # Moving a native app between two native nodes (modules/apps/
        # handover/app.nix entryOf without Kubernetes, modules/nixos/
        # native/apps common.nix/handover.nix): both ends are "native",
        # told apart by their own place, not a generic "native" every
        # native node would share.
        {
          desc = "moving an app to another native node: the old one hands its data over once it has it, the new one takes it over";
          succeed = ''
            ${fresh}; rm -rf nodeA nodeB; mkdir -p nodeA/app nodeB/app
            echo hello > nodeA/app/file
            ${moveRetire "nodeA" "nodeB"}
            [ -e nodeA/app/.nixlab-retired ]
            grep -qx side=nodeB ${marker}
            grep -qx from=nodeA ${marker}
            grep -qx taken=0 ${marker}
            ${moveTakeover "nodeB"}
            [ "$(cat nodeB/app/file)" = hello ]
            grep -qx side=nodeB ${marker}
            grep -qx taken=1 ${marker}
          '';
        }
        {
          desc = "both nodes with the app at once: the marker refuses to let the new one start over data of its own";
          succeed = ''
            ${fresh}; rm -rf nodeA nodeB; mkdir -p nodeA/app nodeB/app
            echo onA > nodeA/app/file
            ${moveRetire "nodeA" "nodeB"}
            echo onB > nodeB/app/file
            rc=0; ${moveTakeover "nodeB"} 2>err || rc=$?
            [ $rc = 3 ]
            grep -q CONFLICT err
            [ "$(cat nodeB/app/file)" = onB ]
          '';
        }
        {
          desc = "moving back: the same marker, the other way";
          succeed = ''
            rm -rf nodeB/app; mkdir -p nodeB/app
            ${moveTakeover "nodeB"}
            [ "$(cat nodeB/app/file)" = onA ]
            ${moveRetire "nodeB" "nodeA"}
            ${moveTakeover "nodeA"}
            [ "$(cat nodeA/app/file)" = onA ]
            grep -qx side=nodeA ${marker}
            grep -qx taken=1 ${marker}
          '';
        }
        {
          desc = "the old node is offline (never retired): the new one never takes over silently - it waits, then holds, not starting empty";
          succeed = ''
            ${fresh}; rm -rf nodeA nodeB; mkdir -p nodeA/app nodeB/app
            ${moveTakeover "nodeA"}
            rc=0; ${moveTakeover "nodeB"} 2>err || rc=$?
            [ $rc = 4 ]
            grep -q "hasn't handed it over yet" err
            ${waitingFor "native" "retire-pending"}
            [ -z "$(ls -A nodeB/app)" ]
          '';
        }
      ];
    };
}
