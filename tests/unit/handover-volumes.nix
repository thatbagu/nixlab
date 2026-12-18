# One data handover for apps from an image, a NixOS image or a Helm chart
# (modules/apps/handover): an app's data as its volumes, the claims nixlab
# makes for each (a chart's through its values), the takeover as a Job
# before the app's workload with each GitOps engine and without one, the
# overrides' one place (handover/<name>.nix), and the names existing labs
# keep (claims and repositories).
{
  expect,
  is,
  lib,
  master,
  mkTestLab,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  h =
    (import ../../lib {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    }).handover;
  cat =
    (import ../../lib {
      inherit lib;
      extraCatalog = ../catalog;
      inherit (nixlabDeps) handover interfaces;
    }).catalog;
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
      apps,
      overrides ? { },
      extraAppModules ? [ ],
    }:
    mkTestLab {
      inherit extraCatalog extraAppModules;
      overrides = lib.foldl' lib.recursiveUpdate { } [
        s3
        overrides
        { inherit apps; }
      ];
    };
  objectsOf = lab: app: lab.nixidyEnv.config.applications.${app}.objects;
  of = kind: lib.filter (o: o.kind == kind);
  one = kind: objs: lib.findFirst (o: o.kind == kind) null objs;
  takeoverJob =
    objs:
    lib.findFirst (
      o: o.kind == "Job" && (o.metadata.labels."nixlab.dev/handover" or null) == "take-over"
    ) null objs;
  script = c: lib.elemAt c.command 2;

  # notes (tests/catalog/notes.nix): a chart, its NixOS form, and
  # tests/catalog/handover/notes.nix.
  notes = {
    enable = true;
  };
  argo = labWith { apps.notes = notes; };
  flux = labWith {
    apps.notes = notes;
    overrides.gitops = {
      enable = true;
      engine = "flux";
    };
  };
  none = labWith {
    apps.notes = notes;
    overrides.gitops.enable = false;
  };
  noneNative = labWith {
    apps.notes = notes // {
      runtime = "native";
    };
    overrides.gitops.enable = false;
  };
  native = labWith {
    apps.notes = notes // {
      runtime = "native";
    };
  };
  argoObjs = objectsOf argo "notes";
  deploy = one "Deployment" argoObjs;
  job = takeoverJob argoObjs;
  fluxApps = flux.nixidyEnv.config.applications;
  fluxObjects = map (f: builtins.fromJSON f.text) (
    lib.attrValues (
      lib.filterAttrs (path: _: lib.hasPrefix "flux-apps/" path) flux.nixidyEnv.config.nixidy.extraFiles
    )
  );
  fluxKustomization =
    name: lib.findFirst (o: o.kind == "Kustomization" && o.metadata.name == name) null fluxObjects;
in
{
  handover-volumes = expect "handover-volumes" [
    (is (
      h.volumesOf {
        volumes.data = {
          size = "1Gi";
          native = "/var/lib/x";
        };
        overrides.data.subPath.kubernetes = "app";
      } == {
        data = {
          name = "data";
          size = "1Gi";
          native = "/var/lib/x";
          kubernetes = "/var/lib/x";
          backup = true;
          subPath = {
            native = "";
            kubernetes = "app";
          };
          owner = {
            native = null;
            kubernetes = null;
          };
          exclude = [ ];
        };
      }
    ) "a volume: its paths (Kubernetes' defaulting to the native one), its overrides merged in")
    (is
      (
        h.claimOf "vaultwarden" "data" == "vaultwarden-data"
        &&
          h.repoOf {
            namespace = "vaultwarden";
            name = "vaultwarden";
            volume = "data";
          } == "vaultwarden-vaultwarden-data"
        && h.claimOf "forgejo" "var-lib-forgejo" == "forgejo-var-lib-forgejo"
        && h.claimOf "nextcloud" "var-lib-nextcloud-dumps" == "nextcloud-var-lib-nextcloud-dumps"
      )
      "existing labs keep their claims and repositories: Vaultwarden's data, the NixOS images' volumes named as their claims were"
    )
    (is (
      let
        d = cat.dataAndSwitching;
      in
      d.vaultwarden.volumes.data.native == "/var/lib/vaultwarden"
      && d.vaultwarden.volumes.data.kubernetes == "/data"
      && d.vaultwarden.movable
      && d.notes.claims.data.value == "persistence.existingClaim"
      && d.notes.volumes.data.subPath.kubernetes == "app"
      && d.notes.convert.volumes == [ "data" ]
      && !(d ? signal-proxy)
    ) "each app's data and switching, as data (the docs' source), without a lab")
    (is (lib.all (n: cat.volumeErrors n == [ ]) (lib.attrNames cat.entries))
      "every entry (nixlab's and the tests') declares its volumes as needed: both paths when it has both sides, a chart's claims"
    )
    (is (
      let
        withOld = import ../../lib/catalog/catalog.nix {
          inherit lib;
          inherit
            (import ../../lib {
              inherit lib;
              inherit (nixlabDeps) handover interfaces;
            })
            oci
            priorities
            handover
            images
            ;
          extraCatalog.old = {
            meta.category = "x";
            native = {
              port = 1;
              state."/var/lib/old" = "1Gi";
              nixos = _: { };
            };
            stateMap."/var/lib/old" = "/data";
          };
        };
      in
      lib.any (lib.hasInfix "are now `volumes`") (withOld.volumeErrors "old")
    ) "an entry still in the old format (native.state, stateMap) is refused, saying what it is now")
  ];

  # A chart app's data: nixlab's claim, given through the chart's value,
  # the takeover before its workload.
  handover-chart = expect "handover-chart" [
    (is (
      let
        claim = lib.findFirst (
          o: o.kind == "PersistentVolumeClaim" && o.metadata.name == "notes-data"
        ) null argoObjs;
      in
      claim != null
      && claim.metadata.labels."nixlab.dev/volume" == "data"
      && lib.length (of "PersistentVolumeClaim" argoObjs) == 1
    ) "nixlab makes the chart's claim, notes-data (once, labelled with its volume)")
    (is
      (
        (lib.head deploy.spec.template.spec.volumes).persistentVolumeClaim.claimName == "notes-data"
        && (lib.head (lib.head deploy.spec.template.spec.containers).volumeMounts).subPath == "app"
      )
      "the chart mounts it, given through persistence.existingClaim (claims.data in handover/notes.nix)"
    )
    (is (
      argo.nixidyEnv.config.nixlab.chartClaimErrors == [ ]
    ) "and the render's check finds nothing wrong")
    (is
      (
        let
          objs = [
            {
              kind = "Deployment";
              metadata.name = "x";
              spec.template.spec.volumes = [ { persistentVolumeClaim.claimName = "x-own"; } ];
            }
            {
              kind = "PersistentVolumeClaim";
              metadata.name = "x-own";
            }
          ];
          errors = h.chartClaimErrors {
            name = "x";
            objects = objs;
            claims = [ "x-data" ];
          };
        in
        lib.length errors == 3
      )
      "a chart ignoring the claim nixlab gives it: its workloads don't mount it, mount one of their own, and the chart makes it"
    )
    (is
      (
        h.chartClaimErrors {
          name = "db";
          objects = [
            {
              kind = "StatefulSet";
              metadata.name = "db";
              spec.volumeClaimTemplates = [ { metadata.name = "data"; } ];
            }
          ];
          claims = [ "data-db-0" ];
        } == [ ]
      )
      "a StatefulSet's generated name (claims.<volume>.name): nixlab makes that claim, the StatefulSet takes it"
    )
    (is
      (
        job != null
        && job.metadata.annotations."argocd.argoproj.io/sync-wave" == "-1"
        && !(deploy.metadata.annotations or { } ? "argocd.argoproj.io/sync-wave")
        && lib.hasInfix "/nixlab-handover/notes-data/app|notes-notes-data||notes.txt|1" (
          script (lib.head job.spec.template.spec.initContainers)
        )
      )
      "Argo CD: the takeover Job in the app, a wave before its workload, restoring into the claim's app/ (its subPath), leaving out what the conversion replaces"
    )
    (is (
      let
        load = lib.head job.spec.template.spec.containers;
      in
      load.name == "nixlab-convert"
      && load.image == "docker.io/library/alpine:3.22"
      && lib.hasInfix "gunzip" (script load)
      && lib.hasInfix "/nixlab-handover/notes-data/app" (script load)
    ) "the conversion's load, after the restore, in its own image")
    (is (
      let
        waves = map (o: o.metadata.annotations."argocd.argoproj.io/sync-wave" or null) (
          lib.filter (o: o.kind == "CustomResourceDefinition") (
            lib.concatLists (lib.attrValues argo.nixidyEnv.config.build._transformedObjects)
          )
        );
      in
      lib.elem "-2" waves && !(lib.elem "-1" waves)
    ) "the CRDs stay first (-2), before the takeover (-1)")
    (is (
      fluxApps ? notes-handover
      && takeoverJob (objectsOf flux "notes-handover") != null
      && lib.any (o: o.kind == "PersistentVolumeClaim") (objectsOf flux "notes-handover")
      && takeoverJob (objectsOf flux "notes") == null
      && !(lib.any (o: o.kind == "PersistentVolumeClaim") (objectsOf flux "notes"))
      && lib.all (o: o.kind != "PersistentVolumeClaim" || o.metadata.labels."nixlab.dev/app" == "notes") (
        flux.nixidyEnv.config.build._transformedObjects.notes-handover or (objectsOf flux "notes-handover")
      )
    ) "Flux: the takeover and the claim are an app of their own, notes-handover")
    (is (
      lib.elem { name = "notes-handover"; } (fluxKustomization "notes").spec.dependsOn
      && lib.all (
        o:
        o.kind != "Kustomization"
        || o.metadata.name == "notes"
        || !(lib.elem { name = "notes-handover"; } (o.spec.dependsOn or [ ]))
      ) fluxObjects
      && (fluxKustomization "notes-handover").spec.wait
    ) "the app's Kustomization depends on it (ready once its Job is complete), and nothing else does")
    (is
      (
        let
          node = master none;
        in
        !(node.services.k3s.manifests ? nixlab-notes)
        && !(node.services.k3s.manifests ? nixlab-notes-handover)
        && lib.any (o: o.kind == "PersistentVolumeClaim") (objectsOf none "notes")
        && node.systemd.services ? nixlab-handover-gate-notes
        && lib.hasInfix "nixlab-notes-handover.yaml" node.systemd.services.nixlab-handover-gate-notes.script
        && lib.hasInfix "ln -sfn" node.systemd.services.nixlab-handover-gate-notes.script
      )
      "without GitOps: the gate applies the takeover's manifest itself (made again after a switch back), and the app's only once its Job is complete, with its claims (k3s would delete them otherwise)"
    )
    (is
      (
        let
          node = master noneNative;
        in
        node.services.k3s.manifests ? nixlab-notes
        && node.systemd.services ? nixlab-handover-ungate-notes
        && !(node.systemd.services ? nixlab-handover-gate-notes)
      )
      "back natively: the app's manifest is the retire step's, and the old takeover goes (a switch back runs a new one)"
    )
    (is
      (
        let
          objs = objectsOf native "notes";
          retire = lib.findFirst (
            o: o.kind == "Job" && (o.metadata.labels."nixlab.dev/handover" or null) == "retire"
          ) null objs;
          dump = lib.head retire.spec.template.spec.initContainers;
        in
        dump.name == "nixlab-convert"
        && lib.hasInfix "sleep 120" (script dump)
        && lib.hasInfix "gzip -c notes.txt" (script dump)
        && lib.hasInfix "settle=0" (script (lib.head retire.spec.template.spec.containers))
      )
      "natively, the Kubernetes side's retire step: the conversion's dump first (once the app's pod has stopped), then the snapshot"
    )
    (is (
      let
        node = master native;
        t = node.systemd.services.nixlab-handover-notes;
      in
      lib.hasInfix "gunzip -c" t.script
      && lib.hasInfix "/var/lib/private/notes|notes-notes-data|systemd|notes.txt|1" t.script
      && lib.any (p: lib.hasInfix "gzip" (toString p)) t.path
    ) "natively, the takeover loads the conversion's dump itself, with its tools")
  ];
}
