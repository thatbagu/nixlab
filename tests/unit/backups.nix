# Backups: Longhorn's and per-app (VolSync), and their tools (restores,
# pruning old Longhorn backups).
{
  expect,
  hasApp,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  refused,
  renders,
  s3AppBackups,
  secretsScript,
  testLib,
}:

{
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
      t = import ../../modules/nixos/cluster/app-backups-tools.nix {
        inherit pkgs kubectl;
      };
    in
    testLib.mkSandboxTest {
      name = "restore-tools";
      setup = "cd $HOME";
      runtimeInputs = [
        t.restore
        t.restoreDb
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
        (import ../../modules/nixos/cluster/longhorn-prune.nix { inherit pkgs kubectl; })
      ];
      steps = [
        {
          desc = "it lists the old backup of a deleted volume";
          succeed = "echo n | nixlab-longhorn-prune-backups > out || [ $? = 1 ]; grep -c 'pvc-gone-bbbb' out >/dev/null";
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

  # What backups turn on: Longhorn's to S3, per-app backups (VolSync), and the
  # masters' restore and prune tools.
  backups = expect "backups" [
    (is (!hasApp labs.default.nixidyEnv "backups") "backups are off by default")
    (is (hasApp labs.backups-s3.nixidyEnv "backups") "backups on: the backups app")
    (is (hasApp labs.core-only.nixidyEnv "backups") "core-only: volume backups work")
    (is (lib.hasInfix "backup-s3" (secretsScript labs.backups-s3)) "S3 backups: the S3 keys are pushed")
    (is (
      lib.hasInfix "AWS_ENDPOINTS: \\\"https://s3.example.com\\\"" (secretsScript labs.backups-s3)
      || lib.hasInfix "AWS_ENDPOINTS: \"https://s3.example.com\"" (secretsScript labs.backups-s3)
    ) "S3 backups: the endpoint is pushed")
    (is (lib.hasInfix "allow-recurring-job-while-volume-detached: true"
      (object labs.backups-s3 "longhorn" "ConfigMap" "longhorn-default-setting")
      .data."default-setting.yaml"
    ) "backups: detached volumes (databases' dumps) are backed up too")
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
        "nextcloud/nextcloud-var-lib-nextcloud"
        "nextcloud/nextcloud-var-lib-nextcloud-dumps"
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
    (is
      (
        let
          names = map (o: o.metadata.name) (
            lib.filter (
              o: o.kind == "ReplicationSource"
            ) labs.app-backups.nixidyEnv.config.applications.app-backups.objects
          );
        in
        !(lib.elem "nextcloud-var-lib-postgresql" names)
        &&
          (object labs.app-backups "nextcloud" "PersistentVolumeClaim" "nextcloud-var-lib-postgresql") != null
      )
      "per-app backups: a catalog app's noBackup volume (Nextcloud's live database) is kept, not backed up (its dumps are)"
    )
    (is (
      let
        s = secretsScript labs.app-backups;
      in
      lib.hasInfix "volsync-nextcloud-var-lib-nextcloud" s
      && lib.hasInfix "backup_restic_password" s
      && lib.hasInfix "s3:https://r2.example.com/homelab-backup/longhorn/volsync/nextcloud-nextcloud-var-lib-nextcloud" s
    ) "per-app backups: each volume's repository, password and S3 keys")
    (is (
      (lib.findFirst (
        o: o.kind == "Namespace" && o.metadata.name == "nextcloud"
      ) null labs.app-backups.nixidyEnv.config.build._transformedObjects.nixlab-secrets)
      .metadata.annotations."volsync.backube/privileged-movers" == "true"
    ) "per-app backups: VolSync may read the apps' files")
    (is
      (
        let
          names = lab: map (p: p.name or "") (master lab).environment.systemPackages;
        in
        lib.elem "nixlab-restore-all" (names labs.app-backups)
        && lib.elem "nixlab-restore-db" (names labs.app-backups)
        && !(lib.any (lib.hasInfix "nextcloud") (names labs.app-backups))
        && !(lib.elem "nixlab-restore-all" (names labs.default))
      )
      "per-app backups: masters can restore everything as of a time, and nixlab.database ones from a dump (no Nextcloud tool: the catalog's restores its own)"
    )
    (is (
      let
        pkgsOf =
          lab: map (p: p.name or "") lab.nixosConfigurations.tmaster.config.environment.systemPackages;
      in
      lib.elem "nixlab-longhorn-prune-backups" (pkgsOf labs.backups-s3)
      && !(lib.elem "nixlab-longhorn-prune-backups" (pkgsOf labs.default))
    ) "masters with Longhorn backups get nixlab-longhorn-prune-backups")
  ];

  # nixlab.backupVolumes is keyed by "<namespace>/<claim>" (C2): the same
  # volume declared by two modules merges into one ReplicationSource when
  # they agree, and is refused, naming both definitions, when they don't.
  backup-volumes-keyed =
    let
      sameVolume = {
        "merged/data" = {
          namespace = "merged";
          claim = "data";
        };
      };
      twiceAgreeing = mkTestLab {
        overrides.backups = s3AppBackups;
        extraAppModules = [
          (
            { ... }:
            {
              nixlab.backupVolumes = sameVolume;
            }
          )
          (
            { ... }:
            {
              nixlab.backupVolumes = sameVolume;
            }
          )
        ];
      };
      conflictingArgs = {
        overrides.backups = s3AppBackups;
        extraAppModules = [
          (
            { ... }:
            {
              nixlab.backupVolumes."merged/data" = {
                namespace = "merged";
                claim = "data";
                repo = "a";
              };
            }
          )
          (
            { ... }:
            {
              nixlab.backupVolumes."merged/data" = {
                namespace = "merged";
                claim = "data";
                repo = "b";
              };
            }
          )
        ];
      };
    in
    expect "backup-volumes-keyed" [
      (is
        (
          renders twiceAgreeing
          &&
            lib.length (
              lib.filter (
                o: o.kind == "ReplicationSource" && o.metadata.namespace == "merged" && o.metadata.name == "data"
              ) twiceAgreeing.nixidyEnv.config.applications.app-backups.objects
            ) == 1
        )
        "the same volume declared by two modules, agreeing, merges into one ReplicationSource (no duplicate)"
      )
      (is (refused conflictingArgs) "two modules declaring the same volume with different values (its repository) are refused, naming both definitions")
    ];
}
