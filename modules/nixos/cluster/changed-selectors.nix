# nixlab-changed-selectors, on the masters at boot and whenever the render
# changes. A workload's selector can't change once it exists: when the
# render gives a Deployment, StatefulSet or DaemonSet a new one (a release
# that replaces an app, e.g. v0.34.0's Nextcloud from the catalog in place
# of the built-in chart, at the same name), Kubernetes refuses the update
# ("spec.selector: field is immutable"), the GitOps controller retries
# forever and the old pods keep running. This deletes such an object, once,
# so the controller (or k3s' auto-deploy) creates it anew from the render.
# Only an object of the render (same kind, namespace and name) whose
# selector differs from the render's; its volumes stay (claims are their own
# objects). nixlab's own apps keep their selectors (nixlab.webApp:
# app.kubernetes.io/name only), so this is for the rare release that
# changes one.
{
  pkgs,
  render,
  kubectl ? pkgs.kubectl,
}:

pkgs.writeShellApplication {
  name = "nixlab-changed-selectors";
  runtimeInputs = [
    kubectl
    pkgs.jq
    pkgs.yq-go
  ];
  text = ''
    export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
    for f in ${render}/*/Deployment-*.yaml ${render}/*/StatefulSet-*.yaml ${render}/*/DaemonSet-*.yaml; do
      [ -e "$f" ] || continue
      kind=$(yq '.kind' "$f")
      ns=$(yq '.metadata.namespace // ""' "$f")
      name=$(yq '.metadata.name' "$f")
      [ -n "$ns" ] || continue
      want=$(yq -o json '.spec.selector' "$f" | jq -cS .)
      # Not there (or the API not answering): nothing to do.
      have=$(kubectl -n "$ns" get "$kind" "$name" -o json --ignore-not-found 2>/dev/null | jq -cS '.spec.selector // empty') || continue
      [ -n "$have" ] && [ "$have" != "$want" ] || continue
      echo "$kind $ns/$name: its selector changed ($have, now $want), which Kubernetes can't update in place: deleting it, to be created anew"
      kubectl -n "$ns" delete "$kind" "$name" --ignore-not-found --wait=false
    done
  '';
}
