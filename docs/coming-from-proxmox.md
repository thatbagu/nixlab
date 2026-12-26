# Coming From Proxmox

This page is for you if your homelab runs each app in its own LXC container or VM on Proxmox VE - including ones set up with the community helper scripts (`community-scripts/ProxmoxVE`, formerly tteck's scripts). You'll end with each app either turned on from the catalog or running as its own app, its data moved over, and the old container or VM still there until you switch.

> **See also:** [Moving to nixlab](./moving-to-nixlab.md) for the shape of a move in general, and [Coming From Docker Compose](./coming-from-docker-compose.md) for the catalog-vs-`composeApp` mapping, secrets, databases and cut-over steps this page builds on. If one of your containers runs Docker Compose inside it (some do), go straight there for that one: it's the same compose file either way.

## Take stock

Each LXC or VM usually runs its app natively, as a plain Linux package. Even the helper scripts install Debian or Ubuntu packages this way, not Docker. So there's no image to read here, unlike Compose, Unraid or TrueNAS. List what you run before you touch anything:

- **Containers and VMs:** `pct list` (LXCs) and `qm list` (VMs) on the Proxmox host, or its web UI.
- **Each one's config and mount points:** `pct config <vmid>` or `qm config <vmid>` lists them, past the root disk - any `mp0:`, `mp1:`, and so on. `pvesm path <storage>:<volume>` turns a storage-backed mount point into its real path on the Proxmox host.
- **Where the app's data lives inside it:** the app's own install docs, or, for a helper-script container, the script's own notes - most install to the package's normal Linux path (`/var/lib/<app>`, `/opt/<app>`, `/etc/<app>`) without relocating it.
- **Your reverse proxy:** often its own LXC (Nginx Proxy Manager, Traefik, Caddy) - check its config the same way as [Coming From Docker Compose: Take stock](./coming-from-docker-compose.md#take-stock).
- **DNS records:** whatever you pointed at these containers/VMs by hand, in your router or a DNS container.

## Map each app

1. **It's in the [App Catalog](./catalog.md):** turn it on with one line, `apps.<name>.enable = true;`. There's no image to compare here - match by the app itself, against its own catalog page.
2. **A Docker Compose stack running inside an LXC:** go to [Coming From Docker Compose: Map each service](./coming-from-docker-compose.md#map-each-service) for that one - the compose file carries over as is.
3. **Something you'd rather rewrite:** describe it as an app of your own ([Apps in Depth](./app-modules.md)).

**Secrets:** whatever config file or environment holds the app's passwords and API keys, split them the way [Coming From Docker Compose: Secrets](./coming-from-docker-compose.md#secrets) does: plain settings go with the rest of its config, anything sensitive becomes a nixlab secret.

## Move the data

Where you copy from depends on what the container or VM is:

- **LXC, while it's still running:** `pct pull <vmid> <path-in-container> <host-path>` copies one file or tree out to the Proxmox host. For a bulk copy, stop the container first, then `pct mount <vmid>` mounts its whole filesystem on the host (the manual calls this emergency maintenance only - no other operations on the container while it's mounted), `rsync` out of it, then `pct unmount <vmid>`.
- **VM:** there's no host-side path into a VM's disk. With the QEMU guest agent enabled, `qm guest exec <vmid> -- <command>` runs commands inside it; otherwise SSH in. Either way, run `rsync`/`tar` from inside the VM to get the data out, or shut it down and mount its disk image on the host (`qemu-nbd`) as a last resort.

From there, it's the same `rsync` + `chown` into the catalog app's declared data directory, or `/var/lib/nixlab/<name>/<volume>/` for a `composeApp`, as [Bringing Your Data](./importing-data.md) shows.

**Databases:** dump them with the app's own tool inside the container or VM before copying - `pct exec <vmid> -- pg_dump -U <user> <db> > backup.sql` for an LXC, the same command over SSH/the guest agent for a VM - the same as [Coming From Docker Compose: Data](./coming-from-docker-compose.md#data).

### vzdump backups as a source

Working from a backup, instead of stopping the live container or VM, is often easier:

- **LXC:** restore the vzdump archive to a new, throwaway container ID (`pct restore <new-vmid> <backup-archive> --storage local`), then `pct pull`/`pct mount` it as above. An LXC's vzdump archive is a plain tarball of its root filesystem, so you can also extract straight from it without restoring anything: `tar --zstd -xf vzdump-lxc-<vmid>-<date>.tar.zst -C /tmp/restore ./<path-in-container>`.
- **VM:** restore the vzdump backup to a new, throwaway VM (`qmrestore <backup-archive> <new-vmid> --storage local`), boot it, then copy the data out over SSH/the guest agent as above.
- Delete the throwaway container or VM once you've copied what you need - it was only ever a way to read the backup.

## Proxy and DNS

Same as [Coming From Docker Compose: Proxy and DNS](./coming-from-docker-compose.md#proxy-and-dns): once an app is on nixlab, it gets its route, certificate and DNS record by itself. Delete the matching entry from your Proxmox-side reverse proxy and any hand-added DNS record once the app works on nixlab.

## Running nixlab itself as a Proxmox VM during the move

You don't need separate hardware to try this: run nixlab as a VM on the same Proxmox box, alongside your existing LXCs and VMs, until you've moved everything over. Proxmox boots UEFI, which nixlab needs - turn on **OVMF (UEFI)** as the VM's BIOS (not the default SeaBIOS) when creating it, per [Before you install](./getting-started.md#before-you-install), and give it its own virtual disk, since that's the one nixlab erases. Once it's up, [On a hypervisor](./how-it-works.md#on-a-hypervisor) covers the rest - turning on the guest agent so Proxmox can shut it down cleanly, and that this is a fine way to run nixlab long term, not just during the move.

**Sizing the VM:** starting points, not hard limits - give it more once your apps are running. Without Kubernetes, nixlab's own VM test (`tests/vm/no-kubernetes.nix`) runs a full single machine (Caddy, Pi-hole, the VPN, monitoring and a native app) on 2 vCPUs and 2 GB of RAM. With Kubernetes on one machine, the platform alone measures about 1.3 GB of RAM in nixlab's single-node VM test ([One Machine](./single-node.md)) - 4 GB is comfortable, 8 GB is plenty once apps are added; nixlab's own catalog VM tests (e.g. `tests/vm/catalog-vaultwarden.nix`) run that case on 4 vCPUs, 4 GB of RAM and an 8 GB disk. Either way, give it its own virtual disk sized for your apps' data, not just the OS.

**Backups:** PBS backs up the whole VM; nixlab's own per-app backups back up each app's data separately, to restic/S3 - see [Backups & Restore](./backups.md).

## Cut-over and rollback

1. Bring the app up on nixlab at its own address while the Proxmox container/VM keeps answering its old one - nothing points at nixlab yet.
2. Check it with your data copied in: logs in, your files and settings are there.
3. Point DNS (or your router, or a hosts file) at nixlab's address instead.
4. Keep the old container or VM stopped, not deleted, until nixlab has backed the app up at least once (`nixlab status` shows it). Rolling back is pointing DNS at the old address again and starting it.
5. Only then remove the old container/VM.

## What isn't automatic yet

Nothing here reads a container's or VM's data and proposes the catalog match for you - this page is the way, by hand (and, for any compose stack you're running inside an LXC, `nixlab import compose` will do it too, [planned on the roadmap](./roadmap.md#moving-to-nixlab-from-elsewhere), no date set yet). Once matched, its data moves with [`nixlab import data`](./importing-data.md) (a folder, an archive or a restic snapshot of a vzdump backup, as it covers).
