# Backup tools: restores, and pruning old Longhorn backups.
{
  pkgs,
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
        pkgs.gnugrep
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
}
