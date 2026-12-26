# Upgrade Notes

Steps a past nixlab upgrade needed beyond the usual push and wait. [Staying Up to Date](./updates-basics.md) is the calm overview; this page is history, newest first.

Each release's own notes carry its upgrading steps too: changie's "Upgrading" kind, batched into [CHANGELOG.md](https://github.com/nixlab-sh/nixlab/blob/main/CHANGELOG.md). A step lands here instead when it outlives that release's notes — cluster-side cleanup an older lab still needs after upgrading past it.

## Upgrading from v0.33.0

v0.34.0's release notes left out four steps on the cluster, for a lab that ran nixlab's built-in Nextcloud and moves to the catalog's. After pushing the upgrade, do these in order:

1. **Switch the nodes.** Run `nix run .#upgrade`, or wait for the nightly upgrade. The catalog's Nextcloud runs an image your nodes build when they switch, so until a node switches, its pod waits in `ImagePullBackOff` with `docker.io/nixlab-catalog/nextcloud:<tag>: repository does not exist`. From the release after v0.34.0, a node switches by itself within a few minutes once one of its pods is waiting on such an image: see [A missing catalog image switches the node](./updates.md#a-missing-catalog-image-switches-the-node).
2. **Delete the old Nextcloud's Deployment, once.** Run `kubectl -n nextcloud delete deployment nextcloud`. The catalog's Deployment has the same name but a different selector, and Kubernetes can't change a selector in place: Argo CD shows `spec.selector: Invalid value: ... field is immutable` and retries forever, while the old pods keep running. Once you delete it, Argo CD creates the new one. From the release after v0.34.0, the masters do this step themselves.
3. **Delete two stale public DNS records.** v0.33.0's DDNS published `nextcloud.<domain>` and `auth.<domain>` at your VPN server's address (`10.0.100.x`, in `vpn.subnet`). v0.34.0 leaves them in place, even though they shouldn't be public. In Cloudflare (your zone, DNS, Records), delete those two A records if they point to your VPN address. From the release after v0.34.0, nixlab marks the records it writes and removes the ones it no longer keeps, but it never deletes a record it didn't mark, so these two stay until you delete them.
4. **Delete the old files' volume**, once you've restored your files into the new Nextcloud. Run `kubectl -n nextcloud delete pvc nextcloud-nextcloud`, and the old database's two volumes: see [From the built-in Nextcloud](./nextcloud.md#from-the-built-in-nextcloud). Until then, the app `nextcloud` shows OutOfSync in Argo CD, because nixlab never prunes a volume.
