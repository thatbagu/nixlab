# AGENTS.md

Guidance for a coding agent working in this repo: a homelab built with
[nixlab](https://nixlab.sh). This repo holds only *your* configuration;
nixlab itself is a flake input you upgrade by bumping a version.

## Layout

- `vars.nix` — every setting (nodes, domain, platform layers, apps). Start
  here; most changes are one line in this file.
- `apps/` — your own apps (`nixlab.webApp`/`nixlab.app`), one file each.
- `catalog/` — your own catalog entries (turned on with `apps.<name>.enable = true` in `vars.nix`).
- `hosts/<hostname>/` — one `hardware-configuration.nix` per node, generated
  on the machine (`nixos-generate-config`); nothing else goes here.
- `secrets.yaml` — the nodes' secrets, encrypted with
  [sops](https://github.com/getsops/sops); never readable in git.
- `secrets/k8s/*.yaml` — the cluster's Kubernetes Secrets, also sops-encrypted.
- `.sops.yaml` — who can decrypt the above (age public keys); never add a
  private key here.

## Workflow

1. Edit `vars.nix` / `apps/` / `catalog/`.
2. Check it: `nixlab render` (builds the Kubernetes manifests into
   `./result`) and/or `nix flake check` — the same check CI runs on every
   push before a change can reach the cluster (it also builds every node).
3. Commit, then push.
4. After CI passes, check the result: `nixlab status` (the whole lab) or
   `nixlab status --offline` (your apps, from the repo, no SSH); logs with
   `nixlab logs <app|node>`.

Docs: <https://nixlab.sh/docs/>. Machine-readable docs index:
<https://nixlab.sh/llms.txt> (full text: <https://nixlab.sh/llms-full.txt>).

## Never without asking the user first

These change or destroy real machines or data. Explain what will happen and
wait for explicit confirmation before running any of them:

- **Commands that wipe a disk or a machine:** `nixlab install`,
  `nixlab add-node`, `nixlab replace-node`, `nixlab remove-node`,
  `nixlab reinstall`.
- **Commands that delete or replace data/volumes:** `nixlab restore`,
  `nixlab import` (especially with `--apply`).
- **Setting `fresh = true`** on an app (`apps.<name>.fresh`): its data is
  *not* carried over on its next runtime switch.
- **`nixlab rekey`**: replaces the age key that decrypts `secrets.yaml`.
- **Printing or committing secret values**: never run `nixlab secrets get`
  and paste the output anywhere, and never put a decrypted secret in a
  commit, a comment, or your own output.
- **Any `--force` flag** (e.g. `nixlab secrets set --force`,
  `nixlab import --force`, `nixlab upgrade --force`): it skips a safety
  check on purpose.

Safe to run freely: `nixlab render`, `nix flake check`, `nixlab status`,
`nixlab doctor` (without `--fix`), `nixlab logs`.
