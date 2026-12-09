# Commands for per-app backups (modules/k8s/platform/core/app-backups.nix),
# on masters:
#   nixlab-backup-now <namespace>/<claim>        back one volume up now
#   nixlab-restore <namespace>/<claim> [--as-of <time>] [--yes]
#                                                restore it (the latest backup,
#                                                or the last one before <time>)
#   nixlab-restore <namespace>/<claim> --storage-class <class> [--yes]
#                                                move it to another storage
#                                                class: back it up, recreate
#                                                it there, restore it
#   nixlab-restore-all --as-of <time> [--yes]    every backed-up volume as it
#                                                was then, and the databases
#                                                from that time's dumps
#   nixlab-restore-db <namespace>/<name> [<dump>] [--yes]
#                                                a nixlab.database from its
#                                                newest (or a given) dump
# A restore stops the apps using the volume (and pauses Argo CD or Flux for
# them, so they don't start them again), replaces the volume's contents with
# the backup's, then starts them.
{
  pkgs,
  kubectl ? pkgs.kubectl, # (tests: a stand-in)
}:

let
  common = ''
    export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
    target=''${1:?usage: $(basename "$0") <namespace>/<claim>}
    ns=''${target%%/*} claim=''${target#*/}
    [[ "$ns" != "$target" && -n "$claim" ]] || { echo "usage: $(basename "$0") <namespace>/<claim>" >&2; exit 2; }
    kubectl -n "$ns" get replicationsource "$claim" >/dev/null 2>&1 \
      || { echo "$ns/$claim isn't backed up (no ReplicationSource; see backups.apps in vars.nix)" >&2; exit 1; }
    now=$(date -u +%Y%m%dt%H%M%S)
    # wait_for <kind> <name> <manual trigger>: until VolSync reports it done.
    wait_for() {
      local i
      for ((i = 0; i < 720; i++)); do
        [[ "$(kubectl -n "$ns" get "$1" "$2" -o jsonpath='{.status.lastManualSync}' 2>/dev/null)" == "$3" ]] && return 0
        sleep 5
      done
      echo "timed out after an hour; see: kubectl -n $ns describe $1 $2" >&2
      return 1
    }
  '';

  # The GitOps owners of an object (on stdin, as JSON), as "<argo> <flux>":
  # its Argo CD Application ("argocd:<app>") and its Flux Kustomization
  # ("flux:<namespace>/<name>"), "-" for none. Either would start a stopped
  # app again (self-heal, or the re-apply every 10 minutes).
  ownersJq = ''
    [(.metadata.annotations["argocd.argoproj.io/tracking-id"] // .metadata.labels["app.kubernetes.io/instance"] // "" | split(":")[0] | if . == "" then "-" else "argocd:\(.)" end),
     (.metadata.labels as $l | if $l["kustomize.toolkit.fluxcd.io/name"] then "flux:\($l["kustomize.toolkit.fluxcd.io/namespace"] // "flux-system")/\($l["kustomize.toolkit.fluxcd.io/name"])" else "-" end)]
    | join(" ")'';
  # pause <owner>...: pauses each (unless it already was: then it stays so
  # after); resume_gitops: resumes what pause paused. Without GitOps, k3s
  # applies its manifests when they change or k3s restarts, so there's
  # nothing to pause.
  gitops = ''
    paused=()
    pause() {
      local o
      for o in "$@"; do
        [[ " ''${paused[*]} " == *" $o "* ]] && continue
        case "$o" in
          argocd:*)
            o=''${o#argocd:}
            kubectl -n argocd get application "$o" >/dev/null 2>&1 || continue
            [[ "$(kubectl -n argocd get application "$o" -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/skip-reconcile}')" == true ]] && continue
            kubectl -n argocd annotate application "$o" argocd.argoproj.io/skip-reconcile=true --overwrite >/dev/null
            paused+=("argocd:$o") ;;
          flux:*)
            o=''${o#flux:}
            kubectl -n "''${o%%/*}" get kustomization "''${o#*/}" >/dev/null 2>&1 || continue
            [[ "$(kubectl -n "''${o%%/*}" get kustomization "''${o#*/}" -o jsonpath='{.spec.suspend}')" == true ]] && continue
            # Its own field manager: Flux takes kubectl's fields over.
            kubectl -n "''${o%%/*}" patch kustomization "''${o#*/}" --field-manager=nixlab-restore --type merge -p '{"spec":{"suspend":true}}' >/dev/null
            paused+=("flux:$o") ;;
        esac
      done
    }
    resume_gitops() {
      local o
      for o in "''${paused[@]}"; do
        case "$o" in
          argocd:*) kubectl -n argocd annotate application "''${o#argocd:}" argocd.argoproj.io/skip-reconcile- >/dev/null 2>&1 || true ;;
          flux:*) o=''${o#flux:}; kubectl -n "''${o%%/*}" patch kustomization "''${o#*/}" --field-manager=nixlab-restore --type merge -p '{"spec":{"suspend":false}}' >/dev/null 2>&1 || true ;;
        esac
      done
    }
  '';
in
rec {
  backupNow = pkgs.writeShellApplication {
    name = "nixlab-backup-now";
    runtimeInputs = with pkgs; [
      kubectl
      coreutils
    ];
    text = common + ''
      rs() { kubectl -n "$ns" get replicationsource "$claim" -o jsonpath="$1" 2>/dev/null; }
      # A backup already running (e.g. the first one, right after the volume
      # appears) would be counted as this one when it finishes, though it
      # started before the data you mean to back up was written: let it end.
      for ((i = 0; i < 720; i++)); do
        [[ "$(rs '{.status.conditions[?(@.type=="Synchronizing")].status}')" == True ]] || break
        ((i == 0)) && echo "waiting for the backup already running to finish ..."
        sleep 5
      done
      echo "backing up $ns/$claim ..."
      started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
      kubectl -n "$ns" patch replicationsource "$claim" --type merge -p "{\"spec\":{\"trigger\":{\"manual\":\"$now\"}}}" >/dev/null
      wait_for replicationsource "$claim" "$now"
      # Only a backup that started after the trigger has the data as of now.
      last=$(rs '{.status.lastSyncStartTime}'); [[ -n "$last" ]] || last=$(rs '{.status.lastSyncTime}')
      result=$(rs '{.status.latestMoverStatus.result}')
      if [[ "$result" != Successful || "$last" < "$started" ]]; then
        echo "VolSync reported a backup that didn't run after the trigger (result: ''${result:-none}, started: ''${last:-never}); run this again, or see: kubectl -n $ns describe replicationsource $claim" >&2
        exit 1
      fi
      # Back to its schedule.
      kubectl -n "$ns" patch replicationsource "$claim" --type json -p '[{"op":"remove","path":"/spec/trigger/manual"}]' >/dev/null || true
      echo "done: $(kubectl -n "$ns" get replicationsource "$claim" -o jsonpath='{.status.lastSyncTime}')"
    '';
  };

  restore = pkgs.writeShellApplication {
    name = "nixlab-restore";
    runtimeInputs = with pkgs; [
      kubectl
      jq
      coreutils
    ];
    text = common + ''
      shift
      asOf="" yes=0 class=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --as-of) asOf=$2; shift ;;
          --storage-class) class=''${2:?--storage-class needs a storage class, e.g. longhorn}; shift ;;
          --yes) yes=1 ;;
          *) echo "unknown option: $1" >&2; exit 2 ;;
        esac
        shift
      done
      [[ -z "$class" || -z "$asOf" ]] || { echo "--storage-class moves the volume as it is now: not with --as-of" >&2; exit 2; }
      # --storage-class: a bound claim's class can't change (its app can't
      # sync once the render changed it), so it's backed up with its apps
      # stopped, recreated on the class (as it is, but for the class and
      # what binding added) and restored from that backup.
      if [[ -n "$class" ]]; then
        have=$(kubectl -n "$ns" get persistentvolumeclaim "$claim" -o jsonpath='{.spec.storageClassName}')
        if [[ "$have" == "$class" ]]; then
          echo "$ns/$claim is on $class already: nothing to move."
          exit 0
        fi
      fi

      # The Deployments and StatefulSets using the volume, with their sizes
      # and GitOps owners: those whose pods name it (as a volume, or a
      # StatefulSet's volumeClaimTemplates: <template>-<set>-<ordinal>), and
      # the owners of pods that mount it now (a ReplicaSet's: its Deployment).
      mapfile -t workloads < <(kubectl -n "$ns" get deployments,statefulsets,replicasets,pods -o json | jq -r --arg c "$claim" '
        def key: "\(.kind)/\(.metadata.name)";
        def owner: (.metadata.ownerReferences // [])[] | select(.controller) | "\(.kind)/\(.name)";
        def mounts: [.volumes[]?.persistentVolumeClaim.claimName] | index($c) != null;
        (reduce .items[] as $i ({}; .[$i | key] = $i)) as $by
        | [.items[] | select(.kind == "Pod" and (.spec | mounts))
            | owner | $by[.] // empty
            | if .kind == "ReplicaSet" then (owner | $by[.] // empty) else . end]
          + [.items[] | select(.kind == "Deployment" or .kind == "StatefulSet")
            | select((.spec.template.spec | mounts)
                or (.kind == "StatefulSet" and (.metadata.name as $n | any(.spec.volumeClaimTemplates[]?;
                  "\(.metadata.name)-\($n)-" as $p | ($c | startswith($p)) and ($c | ltrimstr($p) | test("^[0-9]+$"))))))]
        | map(select(.kind == "Deployment" or .kind == "StatefulSet")) | unique_by(key)[]
        | "\(.kind | ascii_downcase)/\(.metadata.name) \(.spec.replicas // 1) \(${ownersJq})"')

      if [[ -n "$class" ]]; then
        echo "Moving $ns/$claim from $have to $class: Kubernetes can't change a volume's storage class, so it's backed up now, deleted, created anew on $class and restored from that backup."
        from="the backup taken now"
      elif [[ -n "$asOf" ]]; then from="the last backup before $asOf"; else from="its latest backup"; fi
      echo "Restoring $ns/$claim from $from."
      echo "Its current contents are replaced (files newer than the backup are deleted). Stopped meanwhile: ${"$"}{workloads[*]:-nothing (no app uses it)}"
      if [[ $yes != 1 ]]; then
        read -r -p "Type the volume name ($claim) to continue: " answer
        [[ "$answer" == "$claim" ]] || { echo "Cancelled."; exit 1; }
      fi

      ${gitops}
      resume() {
        local w
        for w in "''${workloads[@]}"; do
          read -r name replicas _ <<<"$w"
          kubectl -n "$ns" scale "$name" --replicas="$replicas" >/dev/null || true
        done
        resume_gitops
      }
      trap resume EXIT

      for w in "''${workloads[@]}"; do
        read -r name _ argo flux <<<"$w"
        # Argo CD or Flux would start it again: pause them for this app.
        pause "$argo" "$flux"
        kubectl -n "$ns" scale "$name" --replicas=0 >/dev/null
      done
      # Until no pod uses the volume any more.
      for ((i = 0; i < 120; i++)); do
        using=$(kubectl -n "$ns" get pods -o json | jq --arg c "$claim" '[.items[] | select([.spec.volumes[]?.persistentVolumeClaim.claimName] | index($c))] | length')
        [[ "$using" == 0 ]] && break
        sleep 5
      done
      [[ "$using" == 0 ]] || { echo "pods still use $ns/$claim after 10 minutes; not restoring" >&2; exit 1; }

      if [[ -n "$class" ]]; then
        # Nothing writes to it now: this backup has all of it (it stops
        # here if it fails, the volume untouched).
        ${backupNow}/bin/nixlab-backup-now "$ns/$claim"
        pvc=$(kubectl -n "$ns" get persistentvolumeclaim "$claim" -o json | jq --arg c "$class" '
          del(.status, .spec.volumeName, .metadata.uid, .metadata.resourceVersion,
            .metadata.creationTimestamp, .metadata.finalizers, .metadata.managedFields,
            .metadata.annotations["pv.kubernetes.io/bind-completed"],
            .metadata.annotations["pv.kubernetes.io/bound-by-controller"],
            .metadata.annotations["volume.beta.kubernetes.io/storage-provisioner"],
            .metadata.annotations["volume.kubernetes.io/storage-provisioner"],
            .metadata.annotations["volume.kubernetes.io/selected-node"],
            .metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"])
          | .spec.storageClassName = $c')
        echo "recreating $ns/$claim on $class ..."
        kubectl -n "$ns" delete persistentvolumeclaim "$claim" --wait=true --timeout=10m >/dev/null
        kubectl create -f - >/dev/null <<<"$pvc"
      fi

      dest="restore-$claim"
      kubectl -n "$ns" delete replicationdestination "$dest" --ignore-not-found >/dev/null
      kubectl apply -f - >/dev/null <<EOF
      apiVersion: volsync.backube/v1alpha1
      kind: ReplicationDestination
      metadata: { name: $dest, namespace: $ns }
      spec:
        trigger: { manual: "$now" }
        restic:
          repository: volsync-$claim
          destinationPVC: $claim
          copyMethod: Direct
          # Replace, don't merge: files written since the backup go.
          enableFileDeletion: true
          $( [[ -n "$asOf" ]] && echo "restoreAsOf: \"$asOf\"" )
      EOF
      echo "restoring ..."
      wait_for replicationdestination "$dest" "$now"
      kubectl -n "$ns" delete replicationdestination "$dest" >/dev/null
      # The restore can leave its restic lock in the repository, and every
      # later backup then fails at "forget" ("repository is already
      # locked"): its next run unlocks first.
      kubectl -n "$ns" patch replicationsource "$claim" --type merge -p "{\"spec\":{\"restic\":{\"unlock\":\"$now\"}}}" >/dev/null
      echo "restored $ns/$claim; starting its apps again"
    '';
  };
  # Every volume with per-app backups, as it was at one moment: after a new
  # cluster (its first backups are of empty volumes, so "latest" won't do).
  restoreAll = pkgs.writeShellApplication {
    name = "nixlab-restore-all";
    runtimeInputs = with pkgs; [
      kubectl
      coreutils
    ];
    text = ''
      export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
      asOf="" yes=0
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --as-of) asOf=''${2:?--as-of needs a time, e.g. 2026-11-19T06:38:41Z}; shift ;;
          --yes) yes=1 ;;
          *) echo "usage: nixlab-restore-all --as-of <time> [--yes]" >&2; exit 2 ;;
        esac
        shift
      done
      [[ -n "$asOf" ]] || { echo "usage: nixlab-restore-all --as-of <time> [--yes]" >&2; exit 2; }
      mapfile -t volumes < <(kubectl get replicationsources -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}')
      [[ ''${#volumes[@]} -gt 0 ]] || { echo "No volumes with per-app backups (ReplicationSources) yet: turn them on in vars.nix (backups.apps.enable, with an S3 target)." >&2; exit 1; }
      echo "Restoring, each as it was before $asOf: ''${volumes[*]}, then the databases (nixlab.database) from their dumps"
      if [[ $yes != 1 ]]; then
        read -r -p "Their current contents are replaced. Type yes to continue: " answer
        [[ "$answer" == yes ]] || { echo "Cancelled."; exit 1; }
      fi
      for v in "''${volumes[@]}"; do
        nixlab-restore "$v" --as-of "$asOf" --yes
      done
      # Databases are backed up as dumps (a live database volume isn't safe
      # to copy): nixlab.database's, each from its restored dumps volume.
      mapfile -t dbs < <(kubectl get cronjobs -A -l nixlab/database -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.labels.nixlab/database}{"\n"}{end}')
      for db in "''${dbs[@]}"; do
        nixlab-restore-db "$db" --yes
      done
      echo "Restored everything as it was before $asOf."
    '';
  };

  # A nixlab.database from a dump (lib/apps/database.nix): the apps using it
  # (those reading its Secret) stop meanwhile. The dump restores as the
  # database's own user, who then owns everything again.
  restoreDb = pkgs.writeShellApplication {
    name = "nixlab-restore-db";
    runtimeInputs = with pkgs; [
      kubectl
      jq
      coreutils
    ];
    text = ''
      export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
      usage() { echo "usage: nixlab-restore-db <namespace>/<name> [<dump file>] [--yes]" >&2; exit 2; }
      target="" dump="" yes=0
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) usage ;;
          *) if [[ -z "$target" ]]; then target=$1; else dump=$1; fi ;;
        esac
        shift
      done
      ns=''${target%%/*} db=''${target#*/}
      [[ -n "$target" && "$ns" != "$target" && -n "$db" ]] || usage
      kubectl -n "$ns" get cronjob "$db-dump" >/dev/null 2>&1 \
        || { echo "$ns/$db has no dumps (nixlab.database, with backups on, makes them)" >&2; exit 1; }
      sts=$(kubectl -n "$ns" get statefulset "$db" -o json)
      envOf() { jq -r --arg n "$1" '.spec.template.spec.containers[0].env[] | select(.name == $n) | .value' <<<"$sts"; }
      user=$(envOf POSTGRES_USER) database=$(envOf POSTGRES_DB)
      image=$(jq -r '.spec.template.spec.containers[0].image' <<<"$sts")

      # The apps using it: the workloads (but itself) reading its Secret.
      mapfile -t workloads < <(kubectl -n "$ns" get deployments,statefulsets -o json | jq -r --arg s "$db" '
        .items[] | select(.metadata.name != $s or .kind != "StatefulSet")
        | select([.spec.template.spec | (.containers + (.initContainers // []))[]
            | (.env[]?.valueFrom.secretKeyRef.name, .envFrom[]?.secretRef.name)] | index($s) != null)
        | "\(.kind | ascii_downcase)/\(.metadata.name) \(.spec.replicas // 1) \(${ownersJq})"')

      echo "Restoring $ns/$db (database $database) from ''${dump:-its newest dump}. Its current contents are replaced. Stopped meanwhile: ''${workloads[*]:-nothing (no app reads its Secret)}"
      if [[ $yes != 1 ]]; then
        read -r -p "Type the database's name ($db) to continue: " answer
        [[ "$answer" == "$db" ]] || { echo "Cancelled."; exit 1; }
      fi

      ${gitops}
      pod=nixlab-restore-$db
      resume() {
        local w
        kubectl -n "$ns" delete pod "$pod" --ignore-not-found >/dev/null 2>&1 || true
        for w in "''${workloads[@]}"; do
          read -r name replicas _ <<<"$w"
          kubectl -n "$ns" scale "$name" --replicas="$replicas" >/dev/null || true
        done
        resume_gitops
      }
      trap resume EXIT
      for w in "''${workloads[@]}"; do
        read -r name _ argo flux <<<"$w"
        pause "$argo" "$flux"
        kubectl -n "$ns" scale "$name" --replicas=0 >/dev/null
      done
      # The database itself must be up (after a new cluster: still starting).
      kubectl -n "$ns" rollout status "statefulset/$db" --timeout=600s >/dev/null

      kubectl -n "$ns" delete pod "$pod" --ignore-not-found >/dev/null
      kubectl apply -f - >/dev/null <<EOF
      apiVersion: v1
      kind: Pod
      metadata: { name: $pod, namespace: $ns }
      spec:
        restartPolicy: Never
        securityContext: { runAsNonRoot: true, runAsUser: 70, runAsGroup: 70, seccompProfile: { type: RuntimeDefault } }
        containers:
        - name: restore
          image: $image
          securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }
          env:
          - { name: PGHOST, value: $db }
          - { name: PGUSER, value: "$user" }
          - { name: PGDATABASE, value: "$database" }
          - { name: PGPASSWORD, valueFrom: { secretKeyRef: { name: $db, key: password } } }
          - { name: DUMP, value: "$dump" }
          command:
          - sh
          - -ec
          - |
            f=\''${DUMP:-\$(ls -t /dumps/*.dump | head -1)}
            case "\$f" in /*) ;; *) f=/dumps/\$f ;; esac
            echo "dump: \$f"
            pg_restore --clean --if-exists --no-owner --dbname="\$PGDATABASE" "\$f"
            echo restored
          volumeMounts:
          - { name: dumps, mountPath: /dumps, readOnly: true }
        volumes:
        - { name: dumps, persistentVolumeClaim: { claimName: $db-dumps } }
      EOF
      for ((i = 0; i < 360; i++)); do
        phase=$(kubectl -n "$ns" get pod "$pod" -o jsonpath='{.status.phase}' 2>/dev/null)
        [[ $phase == Succeeded || $phase == Failed ]] && break
        sleep 5
      done
      kubectl -n "$ns" logs "$pod" || true
      [[ $phase == Succeeded ]] || { echo "the database restore failed (pod: $phase)" >&2; exit 1; }
      echo "Restored $ns/$db; starting its apps again."
    '';
  };
}
