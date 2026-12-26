# Add a node

**This erases the target machine's disk.** Confirm with the user which
machine and which disk before running anything here - see the safety list
below. Full reference: [Adding Nodes](https://nixlab.sh/docs/adding-nodes.md).

## The quick way

```bash
nixlab add-node box root@192.168.1.30                        # a worker
nixlab add-node box root@192.168.1.30 --master --disk /dev/nvme0n1
```

`--dry-run` shows the `vars.nix` entry it would add without changing
anything - good to run first, and to show the user before the real thing.
It then installs the machine like the manual steps below, and, once done,
commits and pushes the node's entry and its hardware config
(`--no-commit` leaves that to you).

## What it sets in `vars.nix` (if doing it by hand)

```nix
# vars.nix
nodes = {
  worker1 = {
    hostname = "worker1"; # must match hosts/<hostname>/ directory
    master = false;       # true on an odd total (1 or 3 masters)
    address = "192.168.1.21"; # fixed IP, recommended (no mDNS needed)
    disk = "/dev/sda";    # verify with `lsblk -d -o NAME,SIZE,MODEL` on the target - entire disk is wiped
    tags = [
      "homelab"
      "worker"
      "worker1"
    ];
  };
};
```

## Getting the machine reachable first

- No USB stick, same network: `nixlab netboot` (needs sudo) on a Linux
  machine there, then boot the new one over PXE - it comes up as
  `nixlab-installer`.
- Otherwise: the NixOS installer ISO, an Ubuntu/other live USB with
  `openssh-server`, or an existing Linux install (which is wiped) - any
  Linux with SSH as root (or sudo).

Then install it:

```bash
nixlab install worker1 root@192.168.1.21
```

It asks you to type the node's name (confirming the disk erase), switches
it into an installer, partitions the disk, installs nixlab, copies the age
key so it can decrypt its secrets, reboots, then commits and pushes.

## Verify

`nixlab status` once it's back up; it joins the cluster (if any) on boot.

## Never without asking first

These change or destroy real machines or data. Explain what will happen and
wait for explicit confirmation before running any of them:

- **Commands that wipe a disk or a machine:** `nixlab install`,
  `nixlab add-node`, `nixlab replace-node`, `nixlab remove-node`,
  `nixlab reinstall`.
- **Commands that delete or replace data/volumes:** `nixlab restore`,
  `nixlab import data` (especially with `--apply`).
- **Setting `fresh = true`** on an app (`apps.<name>.fresh`): its data is
  *not* carried over on its next runtime switch.
- **`nixlab rekey`**: replaces the age key that decrypts `secrets.yaml`.
- **Printing or committing secret values**: never run `nixlab secrets get`
  and paste the output anywhere, and never put a decrypted secret in a
  commit, a comment, or your own output.
- **Any `--force` flag** (e.g. `nixlab secrets set --force`,
  `nixlab import data --force`, `nixlab upgrade --force`): it skips a
  safety check on purpose.

Safe to run freely: `nixlab render`, `nix flake check`, `nixlab status`,
`nixlab doctor` (without `--fix`), `nixlab logs`.
