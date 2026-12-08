# How nixlab marks what it made, so the master can tidy up after a removed
# app (modules/nixos/cluster/leftovers.nix) without touching anything else.
{
  # Every namespace nixlab creates (the render's Namespace objects, Argo CD's
  # for an app, Flux's, k3s' without GitOps). Only namespaces with it are
  # ever deleted.
  namespaceLabels."app.kubernetes.io/managed-by" = "nixlab";
  # Every volume (PersistentVolumeClaim) the render has: the app it's in.
  appLabel = "nixlab.dev/app";
  # On a namespace or volume: never tidied up (the owner's say).
  keepAnnotation = "nixlab.dev/keep";
  # When the master first saw it unused (UNIX time).
  sinceAnnotation = "nixlab.dev/unused-since";
  # Kubernetes' own namespaces: never marked, never deleted.
  systemNamespaces = [
    "default"
    "kube-system"
    "kube-public"
    "kube-node-lease"
  ];
}
