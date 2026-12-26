# Try it

```
curl -fsSLO https://github.com/nixlab-sh/nixlab/releases/latest/download/nixlab.sh
sh nixlab.sh try
```

`nixlab.sh` from the latest release, the same one [Getting Started](./getting-started.md#the-guided-way-nixlab-start) uses: [Verifying downloads](./getting-started.md#verifying-downloads) checks it.

A whole lab, on your own machine, a couple of minutes, nothing installed for real. No hardware, no GitHub account, no disk wipe: it boots nixlab's own demo lab as a VM, with GitOps reading a local git repository your machine serves to it and per-app backups to a local S3, then walks you through a short guided tour.

## What it needs

- **Linux, with KVM** (`ls -l /dev/kvm`; turn on virtualization in the BIOS if it's missing): for a VM fast enough to try (`tools/nixlab.sh`'s `try_kvm_check`, checked again once the VM actually runs, by `tools/install/try.nix`'s `kvm_check`).
- **macOS 15 or newer, on an Apple M3 chip or newer.** `nixlab.sh` already runs inside its own [Lima](https://lima-vm.io) VM on macOS (no Nix needed); `try` additionally needs that VM's nested virtualization, which Lima's `vz` driver only supports on that OS-and-chip combination (`tools/nixlab.sh`'s `try_nested_virt_check`). It says plainly which you have, and which you're missing.
- Neither available? See [the downloadable demo image](#the-downloadable-demo-image-planned) below.

## What it downloads

The first run downloads, once, and caches in `~/.cache/nixlab`:

- **On macOS only:** a small Debian image for the Lima VM, plus Lima itself. Nix then runs inside that VM, the same way it would on Linux.
- **Nix's own static build** (Linux), if you don't already have Nix installed.
- **The demo lab's closure**, from nixlab's public binary cache (`thatbagu0nixlab.cachix.org`) and `cache.nixos.org`: a full NixOS system (the VM's OS, k3s, Argo CD), plus the Helm charts and container images for the apps the demo lab runs or adds during the tour (Uptime Kuma from the start, Vaultwarden in chapter 1). There's no published size for this — it's an ordinary NixOS-plus-Kubernetes system closure, not a lightweight download — but every piece is cached after the first run, so later runs and chapters start in seconds.

Every download is pinned and checked against its SHA-256.

## The tour

Five chapters, each with something to do and a real command that checks it worked (`tools/try/tour.py`, the same engine the CI VM test runs so the tour can't rot without a test noticing):

1. **One line adds an app.** Add `vaultwarden.enable = true;` to `vars.nix` and push: the same edit, commit and push as a real lab, with Argo CD picking it up and the app answering over HTTPS a minute later.
2. **Nothing drifts.** Delete something by hand, on the cluster (Vaultwarden's Deployment) and on the machine itself (`/etc/hostname`) — not how you'd normally change either. Argo CD's self-heal puts the cluster side back on its own; a reboot rebuilds the machine from `vars.nix`, data on `/persist` intact.
3. **The runtime switch, with data.** Set `apps.vaultwarden.runtime = "native";` and push: Vaultwarden moves from a pod to a native systemd service on the node, its data handed over rather than left behind.
4. **Restore from a backup.** Write something to Vaultwarden, back it up, lose the data, then bring it back — the same `nixlab backup`/`nixlab restore` a real lab uses, now that Vaultwarden runs natively and gets its per-app backup as a systemd unit.
5. **A typed config catches a typo.** Misspell an app name in `vars.nix` (`vualtwarden.enable = true;`) — the same check CI runs before a push can reach a machine (`nix flake check`) catches it locally first, and names the fix (`did you mean apps.vaultwarden?`).

Run `sh nixlab.sh try` again any time: it reuses the same lab, VM, git server and S3, and skips chapters it already checked off. To redo a chapter you've completed, delete its mark from `nixlab-try/state` (or remove that file to redo all of them) without rebuilding the lab.

## Stopping and cleaning up

Ctrl-C (or closing the terminal) stops the tour and the VM; `sh nixlab.sh try` picks up where you left off next time, since it reuses the same working copy.

To remove everything the try command made:

- Delete its working directory: `rm -rf nixlab-try` (or `$NIXLAB_TRY_DIR`, if you set it) — the lab copy, the local git repository, the local S3 data and the VM's disk.
- On macOS, if you also want the Lima VM gone: `limactl delete nixlab`.
- To remove Nix and Lima themselves too (not just this one lab): `rm -rf ~/.cache/nixlab`.

Nothing it does touches your real disk, your real GitHub account or your network beyond your own machine.

## The downloadable demo image (planned)

No KVM, no nested virtualization, or on Windows without WSL: a downloadable VM image (for Proxmox, virt-manager, VirtualBox or UTM, no KVM needed) that boots straight into the same guided tour is **planned, not released yet**. `tools/nixlab.sh` and `tools/install/try.nix` both already say so when neither KVM nor nested virtualization is available.
