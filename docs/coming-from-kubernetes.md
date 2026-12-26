# Coming From Kubernetes

This page is for you if your homelab already runs k3s or another Kubernetes distribution, with apps installed through Helm charts, and Flux or Argo CD keeping the cluster in sync with git. nixlab runs its own Kubernetes cluster the same way (k3s, Helm charts, Argo CD or Flux), so most of what you've already set up maps across directly. You'll end with each chart either turned on from the catalog or running as a chart app of your own, its volume data moved over, and the old cluster still running until you switch.

> **See also:** [Moving to nixlab](./moving-to-nixlab.md) for the shape of a move in general, and [Coming From Docker Compose](./coming-from-docker-compose.md) for secrets, databases and cut-over steps this page builds on.

## Take stock

- **Workloads:** `kubectl get deployments,statefulsets,daemonsets -A` lists everything running; `helm list -A` lists every Helm release and its chart.
- **Each release's chart and values:** `helm get values <release> -n <namespace>` (add `--all` for the full set, defaults included) and `helm get manifest <release> -n <namespace>` for what it actually deployed.
- **PersistentVolumeClaims:** `kubectl get pvc -A` - name, namespace, size, and which StorageClass (Longhorn, local-path, NFS, ...) backs it.
- **Secrets:** `kubectl get secrets -A` (never print their values in a terminal you'll share - `kubectl get secret <name> -n <namespace> -o jsonpath='{.data}'` lists keys without decoding them).
- **GitOps:** if Flux, `flux get sources git`, `flux get kustomizations` and `flux get helmreleases -A`; if Argo CD, `argocd app list` or `kubectl get applications -n argocd`. Either way, note which git repo and path each app's definition comes from - that's what you'll reproduce in your nixlab repo.
- **Ingress and DNS:** `kubectl get ingress,gateway,httproute -A` and whatever DNS provider (ExternalDNS, manual records) points at them.

## Map each app

1. **It's in the [App Catalog](./catalog.md):** turn it on with one line, `apps.<name>.enable = true;`. Compare your release's chart against the catalog app's own page - nixlab's Nextcloud, for instance, runs the same upstream chart many homelabs already use.
2. **It isn't, but it's a Helm chart:** pin the chart in your repo's `pins/default.nix` and run it with [`nixlab.chartApp`](./app-modules.md#nixlabchartapp) - the same chart, same values, with nixlab's route, certificate and per-app backups added:

   ```nix
   # apps/gitea.nix
   { nixlab, charts, ... }:

   nixlab.chartApp {
     name = "gitea";
     chart = charts.gitea.gitea;
     values = {
       gitea.admin.existingSecret = "gitea-admin";
       # your existing `helm get values` output, adjusted for secrets (below)
     };
     host = "git.${nixlab.vars.domain}";
     service = "gitea-http"; # the chart's Service, and its port
     port = 3000;
     backupClaims = [ "data-gitea-0" ]; # the chart's own PVC name(s): `kubectl get pvc -n gitea`
   }
   ```

   See [Adding a Helm chart](./adding-charts.md#a-helm-chart) and [`nixlab.chartApp`](./app-modules.md#nixlabchartapp) for the full pin and option list.
3. **It's a plain Deployment/StatefulSet with no chart** (your own manifests, or `kustomize` without Helm): the image carries over to `nixlab new-app` or `nixlab.webApp`/`nixlab.app`, the same as any container - see [Adding Apps](./adding-charts.md).
4. **Something you'd rather rewrite:** write the nixidy module yourself ([Apps in Depth: Writing the module yourself](./app-modules.md#writing-the-module-yourself)) when neither helper fits - raw manifests through `yamls`, parsed the same way nixlab's own modules are.

**Secrets:** read each Secret's keys (never the values, in a shared terminal) and recreate them with `nixlab secrets set <name>` or `nixlab secrets sync`, referenced from the app with `secretEnv`/`secrets` - the same split as [Coming From Docker Compose: Secrets](./coming-from-docker-compose.md#secrets). Kubernetes-native secrets (`existingSecret` chart values, `valueFrom.secretKeyRef`) point at `nixlab.appSecrets` the same way: see [Managing Secrets: your apps' secrets](./secrets.md#your-apps-secrets).

## Move the data

PersistentVolumeClaim data doesn't move with a chart's values - copy it separately, into the matching PVC nixlab's render creates once the app first deploys (`backupClaims`/`storage` names it: `kubectl get pvc -n <namespace>` after the first deploy shows its real name).

- **`kubectl cp`, through a shell in the running pod**, for a claim small enough to tar up live: `kubectl exec -n <namespace> <old-pod> -- tar cf - -C <mount-path> . | kubectl exec -i -n <new-namespace> <new-pod> -- tar xf - -C <mount-path>` moves data pod to pod, cluster to cluster, without touching disk in between (needs both clusters reachable from where you run it, or one `kubectl cp` to a local tarball and another `kubectl cp` back up, with a `kubeconfig` for each).
- **A temporary pod mounting the claim**, when the app isn't running (scaled to 0) or the source cluster isn't reachable at the same time as nixlab's: the same technique [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data) uses for a Kubernetes-side named volume - mount the claim in a throwaway pod (a plain `busybox`/`alpine` with the PVC mounted), `tar` it out (or in), then delete the pod.
- **Longhorn or Velero backups, if the source cluster has them:** Longhorn's own backup store (`longhorctl` or its UI) and Velero both restore a PVC's data to a fresh volume without the source pod running at all - restore to a scratch PVC on the old cluster first, then copy out of that with either method above. Either is often easier than live-copying a large claim.
- **Databases** need their own export, not a volume copy, the same as [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data): `pg_dump`/`mysqldump` from the running pod (`kubectl exec`), matching nixlab's database version, then `nixlab restore --db <namespace>/<name>` (your own `nixlab.database`) or `nixlab restore --db nextcloud` (the catalog's Nextcloud) once the dump is on nixlab's side.

## Secrets → `nixlab secrets set`

Covered under [Map each app](#map-each-app) above: every Kubernetes Secret your old cluster's apps read becomes a nixlab secret, set once with `nixlab secrets set <name>` (asked for, hidden) or generated with `--generate`, then wired to the app with `secretEnv`/`secrets` or `nixlab.appSecrets`. nixlab never reads a Secret out of your old cluster for you - copy each value by hand, the one time.

## Existing GitOps vs nixlab's own

Don't run two GitOps controllers against the same cluster - nixlab's Argo CD (or Flux, `gitops.engine`) manages everything it renders from your `vars.nix` and `apps/`, and a second controller fighting over the same objects leads nowhere good.

nixlab doesn't join an existing cluster: it provisions its own nodes (NixOS, k3s, its own Argo CD/Flux bootstrap) from scratch, the same as any other starting point. So the cut-over is the usual one, not a controller migration:

1. **Try nixlab on separate hardware or VMs first** - your existing cluster, with its Flux/Argo CD, keeps running untouched the whole time.
2. **For each app**, turn it on in nixlab (catalog or `chartApp`, [above](#map-each-app)), move its data and secrets ([above](#move-the-data)), and check it at its own address.
3. **Once every app you're keeping works on nixlab**, point DNS at nixlab and decommission the old cluster - or, if you're reusing the same physical machines, reinstall them as nixlab nodes one at a time ([Adding Nodes](./adding-nodes.md)) once nothing on them is load-bearing any more. Reinstalling erases the disk, including the old cluster's own etcd and GitOps controller - there's nothing to "merge" between Flux/Argo CD and nixlab's own, since by then the old one is gone.

If you kept Flux or Argo CD definitions in git for your own apps (HelmReleases, Kustomizations, Argo Applications), they're exactly the chart name, repo and values nixlab's `pins/default.nix` and `nixlab.chartApp` need - read them off with `flux get helmreleases -A -o yaml` or `kubectl get applications -n argocd -o yaml`, you don't need the controller itself for that.

## Cut-over and rollback

1. Bring the app up on nixlab at its own address while the old cluster keeps answering its old one - nothing points at nixlab yet.
2. Check it with your data copied in: logs in, your files and settings are there.
3. Point DNS (or your router, or a hosts file) at nixlab's address instead.
4. Keep the old cluster running, untouched, until nixlab has backed the app up at least once (`nixlab status` shows it). Rolling back is pointing DNS at the old cluster's address again.
5. Only then decommission the old cluster, or reinstall its nodes as nixlab's own.

## What isn't automatic yet

Nothing here reads a chart's values and proposes the nixlab equivalent for you - matching a chart to a catalog app is still by hand (this page is the way). Once matched, its PVC's data moves with [`nixlab import data`](./importing-data.md) (a Docker named volume or a folder it's copied out to, plus a restic snapshot or an archive, as it covers).
