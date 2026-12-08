# nixlab-changed-storage-classes, on the masters at boot and every 15
# minutes. A bound volume claim's storage class can't change: when the
# render gives one a new class (longhorn.enable turned on or off, or a
# profile whose default flips it), Kubernetes refuses the update
# ("spec: Forbidden: spec is immutable after creation"), and the GitOps
# controller retries forever, its app OutOfSync. Unlike a selector
# (changed-selectors.nix) this can't be fixed by deleting the object: the
# claim holds the app's data. So it explains, once per run, each claim of
# the render whose class in the cluster differs from the render's, and how
# to move it (with per-app backups: `nixlab restore --storage-class <class>
# <namespace>/<claim>` from your machine, which backs it up with its apps stopped, recreates it on the new
# class and restores it into it; without them, turn them on first), in the
# journal and, with monitoring, as the textfile metric
# nixlab_volume_storage_class_changed (VolumeStorageClassChanged).
{
  pkgs,
  render,
  # Where the textfile metrics go ("": none, monitoring off).
  metricsDir ? "",
  kubectl ? pkgs.kubectl,
}:

pkgs.writeShellApplication {
  name = "nixlab-changed-storage-classes";
  runtimeInputs = [
    kubectl
    pkgs.coreutils
    pkgs.yq-go
  ];
  text = ''
    export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
    metrics=${pkgs.lib.escapeShellArg metricsDir}
    # The API down: nothing known, the last answer kept.
    kubectl get --raw /readyz >/dev/null 2>&1 || { echo "the Kubernetes API isn't answering; checked again later"; exit 0; }
    lines=()
    for f in ${render}/*/PersistentVolumeClaim-*.yaml; do
      [ -e "$f" ] || continue
      ns=$(yq '.metadata.namespace // ""' "$f")
      name=$(yq '.metadata.name' "$f")
      want=$(yq '.spec.storageClassName // ""' "$f")
      [ -n "$ns" ] && [ -n "$want" ] || continue
      # Not there yet (or not answering): nothing to say.
      have=$(kubectl -n "$ns" get persistentvolumeclaim "$name" -o 'jsonpath={.spec.storageClassName}' --ignore-not-found 2>/dev/null) || continue
      [ -n "$have" ] && [ "$have" != "$want" ] || continue
      if kubectl -n "$ns" get replicationsource "$name" >/dev/null 2>&1; then
        backed=true
        how="from your machine: nixlab restore --storage-class $want $ns/$name (it backs the volume up with its apps stopped, recreates it on $want and restores it)"
      else
        backed=false
        how="it has no per-app backups to move it with: turn them on for it (backups.apps), wait for its first backup, then: nixlab restore --storage-class $want $ns/$name; or, if its data doesn't matter, delete it (kubectl -n $ns delete persistentvolumeclaim $name) to be created anew, empty"
      fi
      echo "PersistentVolumeClaim $ns/$name is on $have, the render says $want: Kubernetes can't change a volume's storage class, so its app can't sync until it's moved. To move it, $how. (docs/backups.md, \"Changing a volume's storage class\")"
      lines+=("nixlab_volume_storage_class_changed{pvc_namespace=\"$ns\",pvc=\"$name\",have=\"$have\",want=\"$want\",backed_up=\"$backed\"} 1")
    done
    [ ''${#lines[@]} -gt 0 ] || echo "every volume is on the render's storage class"
    if [ -n "$metrics" ]; then
      mkdir -p "$metrics"
      {
        echo "# HELP nixlab_volume_storage_class_changed A volume claim on another storage class than the render's (it can't sync until moved)."
        echo "# TYPE nixlab_volume_storage_class_changed gauge"
        [ ''${#lines[@]} -eq 0 ] || printf '%s\n' "''${lines[@]}"
      } > "$metrics/storage-classes.prom.tmp"
      mv "$metrics/storage-classes.prom.tmp" "$metrics/storage-classes.prom"
    fi
  '';
}
