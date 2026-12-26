# Updates

> **The short version** is [Staying Up to Date](./updates-basics.md). This page has the details.

nixlab keeps itself up to date in two steps: **the repository** gets updates as pull requests (by [Renovate](#renovate), or the [weekly update](#the-weekly-update) if you prefer), and **the nodes** follow `main` every night. Both are on by default; `nix run .#init` asks which of the two update the repository.

## Renovate

[Renovate](https://docs.renovatebot.com/) opens **one pull request per app**: nixlab itself (and with it NixOS, k3s and the platform's charts), and your own Helm charts, images and releases (a file from a GitHub release, by its `v<x.y.z>` tags), pinned in `pins/default.nix`. What one of your catalog entries pins (its chart, the chart's own images, its images) comes in one pull request; a pin no entry names comes on its own. Any other flake inputs come together, in one weekly `flake.lock` refresh. CI tests each one.

| Update | Merged by itself when CI passes? |
|---|---|
| a chart's patch or minor version, a nixlab patch release | yes |
| a new digest of the same image tag (security fixes) | no: it waits for you, labelled `image-digest` (see below) |
| a new image tag, a release's new version (in its major version: a new major one is yours to make), a nixlab minor release, the weekly `flake.lock` refresh, or any new major version | no: it waits for you, in a pull request of its own (an app's new image tags and releases in one, its new major versions in another; read the release notes) |

**Container image updates, new digests and new tags alike, wait for review until nixlab verifies image signatures.** An image is pinned by its hash, which stops a tag from silently changing under you, but nixlab doesn't check who built it yet (no image signature or provenance check, such as cosign — see "Checked updates" in the [roadmap](./roadmap.md)): a compromised upstream publishing a bad image (under the same tag, or as a new one) would otherwise merge once CI passes. A Helm chart's patch or minor version still merges by itself: its exact contents are pinned by hash in `pins/lock.json` and the whole chart is rendered and tested in CI; this is revisited once image signature checks land. This is the one exception to "CI alone gates an automatic merge" — nixlab's own changes, most of them written with AI assistance ([AI_DISCLOSURE.md](https://github.com/nixlab-sh/nixlab/blob/main/AI_DISCLOSURE.md)), pass the same CI checks before merging, with no stricter gate. To let your own image digests merge by themselves again (you still get a pull request either way; this only skips waiting for your review), add a rule to your `renovate.json5`'s `packageRules`: `{ "matchDatasources": ["docker"], "matchUpdateTypes": ["digest", "pinDigest"], "automerge": true }`.

How, is nixlab's preset (`renovate/default.json5`), which your `renovate.json5` extends; add your own rules to its `packageRules`, outside the generated lines. Those lines are the groups, one per app: `nix run .#fix` writes them from what each definition pins (the same groups as the weekly update's), and a check says when they're out of date. A Helm chart's or a release's new version also needs its hash in `pins/lock.json`: `.github/workflows/renovate-fix.yml` runs `nix run .#fix` on each Renovate branch and pushes what changed, before the other checks run (CI's run on Renovate's own commit is cancelled). That works with the Renovate app as well as with the self-hosted `.github/workflows/renovate.yml` (daily).

**It needs** a token that may open pull requests and whose pull requests run CI (the workflow's own token can't): create a [fine-grained personal access token](https://github.com/settings/personal-access-tokens/new) for your repo with *Contents*, *Pull requests*, *Workflows* and *Issues* read and write, and add it as the `RENOVATE_TOKEN` secret (Settings → Secrets and variables → Actions). If your repo belongs to an organization, pick the organization as the token's *Resource owner* (the organization must allow fine-grained tokens: its Settings → Personal access tokens). `renovate-fix.yml` pushes with it too, so CI runs on its commit (with the Renovate app, you still need this secret for that). Without it the workflow fails (daily) instead of passing with nothing updated; if you don't use Renovate, delete the workflow. The *Dependency Dashboard* issue lists every pending update.

To update by hand instead (or now): `nix run .#update` applies everything Renovate would merge by itself, `nix run .#update -- list` shows what's available. To switch to the weekly update, delete `renovate.json5`, `.github/workflows/renovate.yml` and `renovate-fix.yml`, and restore `.github/workflows/update.yml` from nixlab's `template/`.


## The weekly update

The built-in alternative to Renovate, needing no token: `.github/workflows/update.yml` updates **one app at a time**, the same groups Renovate makes. Each of these that has an update is its own job:

```mermaid
flowchart LR
  W["Weekly CI job<br/>(Mondays 01:00 UTC)"] --> U["One job per update<br/>(an app, an input)"]
  U -->|checks pass| M[main]
  U -->|checks fail, or a<br/>new version to review| PR[Its own<br/>pull request]
  PR -->|you merge| M
  M -->|CI renders| A[Argo CD<br/>deploys the apps]
  M -->|every night| N[Nodes switch,<br/>one at a time]
```

| Update | Merged by itself when the checks pass? |
|---|---|
| **nixlab** (and with it NixOS, the kernel, k3s and the platform's Helm charts; nixlab tests each of those on its own before releasing) | yes |
| each other **flake input** | yes |
| each app's **chart and images** (`update:<app>`): its Helm chart to the newest release in the same major version, with the chart's own images, and its images at their current tags (a new build: usually security fixes) | yes |
| each app's **newer image tags** in the same major version, and its releases (`version:<app>`) | no: a pull request, a new version is your decision |
| each app's **new major versions** (`major:<app>`: its chart's, its images', e.g. a server image's `v2` → `v3`) | no: a pull request, read the release notes |
| a database image pinned major (`images.<name>.major = false`, e.g. the platform's own `postgres`: its newer major needs a migration, not just a tag) | never proposed, by this or by Renovate |
| a pin no app owns (or several share), on its own: the same, for that pin alone | as above |

An app is a definition: a catalog entry (`catalog/<name>`, nixlab's or yours: what its entry names) or a platform service (`platform/<name>`). `nix run .#update -- list` shows the updates with their parts.

Each job applies only its update (every part of it), then your manifests render and **every node builds**. What passes is committed to `main`, one commit per update, and Argo CD rolls the apps out. Everything else gets **its own pull request**, saying why: the checks failed, or it's a new version for you to review. The pull request is rebuilt on the current `main` every week until you merge or close it.

One broken update holds up only itself: the rest still land.

The platform's charts come with nixlab, and so do their own images, pinned by digest (in nixlab's `pins/default.nix`, `from = "chart:<chart>"`): in nixlab's repository `nix run .#fix` pins them whenever a chart changes (a chart's update, Renovate's run) and in their chart's update (`update:platform/<service>`) when one of those tags points to a new build. The charts' workloads (and Prometheus and Alertmanager) never run an image by its tag alone; images a component starts by itself from its arguments (Longhorn's engine and instance manager, cert-manager's ACME solver) keep their tag, and so does Longhorn's manager, which compares its pods' images with its own tag (`byDigest = false`).

The Gateway API comes with nixlab too, as a release (`releases.gateway-api` in nixlab's `pins/default.nix`): its own update, `release:gateway-api`, to a newer version in the same major, never merged by itself (the gateway must support it). It downloads the release's `standard-install.yaml` once, to write its hash into `pins/lock.json`; the gateway's app fetches the file itself by that hash whenever it's built, never committed.

Your pins are `pins/default.nix` (what to run: edit it, or let Renovate) and `pins/lock.json` (what follows: the hashes). After changing `pins/default.nix` by hand, `nixlab fix` (`nix run .#fix`) writes `pins/lock.json` again; a check that's out of date says so. Images pinned inline in `apps/` (from before `pins/`) still work and the weekly update still updates them, with a warning; Renovate doesn't: move each into `pins/default.nix` (`images.<name> = "<ref>";`) and read it as `nixlab.images.<name>`.

You can run it yourself any time, e.g. before a manual deploy:

```bash
nixlab update list             # what has an update
nixlab update apply <id>       # one of them
nixlab update                     # all of them, except new major versions and tags
nix flake check                      # renders the manifests, evaluates every node
```

To run the CI job now: Actions → **Weekly updates** → Run workflow.

### What it needs in your repository

- **Settings → Actions → General → Workflow permissions:** "Read and write permissions", and tick "Allow GitHub Actions to create and approve pull requests".
- If you protect `main` with required checks, the workflow's direct push is blocked: either allow `github-actions` to bypass the rule, or accept that every update arrives as a pull request.
- The update logic is in nixlab (`nixlab update`), not in the workflow file, so updating nixlab also improves the updates. The workflow file only changes when nixlab's release notes say so.

## Nightly node upgrades

Every node runs NixOS' `system.autoUpgrade` against `main` of `gitRepository`: it builds its own configuration from the repo and switches to it. It runs **one node at a time**, masters first: the first at `autoUpgrade.time` (default 03:30), then each next node `autoUpgrade.spacingMinutes` (15) later, so the cluster never loses several nodes at once.

A node **reboots only when its kernel or initrd changed**, and only inside `autoUpgrade.rebootWindow` (03:00–06:00, in the nodes' local time, `timezone`). [Backups](./backups.md) run before it by default, at 02:00 in the same time zone; if you move `backups.schedule`, keep it out of the window. Longhorn keeps every volume on 3 replicas, so one node rebooting doesn't take data offline.

```nix
# vars.nix
autoUpgrade = {
  enable = true;
  time = "03:30";
  spacingMinutes = 15;
  waitMinutes = 120; # with Kubernetes: how long a node waits for the ones before it
  drainMinutes = 15; # with Kubernetes: how long its pods may take to leave before a reboot
  allowReboot = true;
  rebootWindow = {
    lower = "03:00";
    upper = "06:00";
  };
};
```

Times are `HH:MM` (`00:00` to `23:59`): `"3:30"` or `"25:00"` is refused, and so is a setting `autoUpgrade` doesn't have (`rebootwindow`: "did you mean `rebootWindow`?"). Set only one end of the window and the other keeps its default (`rebootWindow.lower = "01:00"` is 01:00–06:00). A reboot comes strictly between `lower` and `upper` (a node whose upgrade finishes at exactly `lower` waits for its next boot); the window may cross midnight (`lower = "23:00"; upper = "02:00";`), and `lower` can't equal `upper`. Each node's start time is `time` plus `spacingMinutes` for each node before it, past midnight too; keep the last one's inside the window, or that node never reboots by itself. Every setting: [Settings Reference](./options/machines.md#autoupgrade).

Each node's turn starts at `time` + its position × `spacingMinutes` (masters first, then by hostname; past midnight wraps around). One whose turn starts outside `rebootWindow` (with `allowReboot`) may never reboot by itself: nixlab warns about it, naming the nodes and their times. Make `spacingMinutes` smaller or the window wider.

Check a node: `systemctl status nixos-upgrade` and `journalctl -u nixos-upgrade`. A node that was off at its time catches up when it boots (with Kubernetes, once the nodes before it are done).

**The nodes must be able to read your repository.** A public repository just works. For a private one, give the nodes a read-only token: add `access-tokens = github.com=<token>` to `nix.extraOptions` through a SOPS secret, or turn `autoUpgrade.enable` off and deploy from your machine with `colmena apply` (in `nix develop`): it builds on your machine and copies the result to the nodes, so they never fetch the repository (`nixlab upgrade` has each node build `main` itself).

### One node at a time, for real

With Kubernetes, the start times are only when each node *starts*. Before upgrading, a node waits for the nodes before it:

1. **It waits** until every node before it has upgraded since this node last tried, is Ready, and is schedulable again (back from its reboot). A slow build (no [binary cache](#faster-upgrades-a-binary-cache)) only makes the next nodes wait; they don't start on top of it.
2. **It builds the same commit** as the node just before it (the first node builds `main` as it is). One commit goes down the order each night: a commit pushed during the rollout waits for the next night, and no node is ever ahead of the ones before it.
3. **Before a reboot it drains itself:** it cordons itself and evicts its pods (not DaemonSets'), respecting PodDisruptionBudgets, and reboots once they're gone. When it's back and Ready, it uncordons itself. Longhorn refuses to let the node holding a volume's last healthy replica go (`node-drain-policy: block-if-contains-last-replica`); if the pods haven't left after `autoUpgrade.drainMinutes` (15), the node uncordons and doesn't reboot: the new system starts at its next boot, and the next night tries again.

Each node keeps its state on its Node object, in the annotation `nixlab.dev/upgrade` (`<state> <commit> <started>`):

```bash
kubectl get nodes -o custom-columns='NODE:.metadata.name,UPGRADE:.metadata.annotations.nixlab\.dev/upgrade'
```

It writes that, cordons itself and evicts its own pods with its own kubelet credentials (Kubernetes lets a node change its own Node object and evict its own pods); it reads the other nodes with k3s' own controller credentials (a master with its admin kubeconfig). Nothing new to set up.

**What stops a rollout:**

| Situation | What the later nodes do | Shows as |
|---|---|---|
| A node before it **failed** its upgrade (or failed to boot the new system) | **Held:** they don't upgrade, until it succeeds | `NixlabUpgradeFailed` on that node, `NixlabUpgradeHeld` on the held ones, `ROLLOUT HELD` in their `journalctl -u nixos-upgrade` |
| A node before it isn't done after `autoUpgrade.waitMinutes` (120): still building, not Ready, off | Skip the night (and the ones after them too) | `NixlabUpgradeSkipped` after 3 runs in a row |
| A node's pods can't leave before its reboot | It doesn't reboot (its new system waits for its next boot); the rollout goes on | `DRAIN BLOCKED` in its journal; `NixlabUpgradeSkipped` after 3 runs in a row |

**Unblocking:** a hold clears by itself once the failing node's next upgrade succeeds: fix the commit (push a new one), then `nixlab upgrade` runs the rollout now. To upgrade anyway, `nixlab upgrade --force` (every node, ignoring holds and waits) or `nixlab upgrade <node>` (that node alone, to `main` as it is). A node that's gone for good makes the nodes after it skip every night: remove it from `vars.nix`.

### A missing catalog image switches the node

A catalog app running as a [NixOS image](./catalog.md#nixos-images) uses an image each node builds when it switches. Your apps' render reaches the cluster within minutes of a push, so when you turn such an app on or change it, its pod first waits for an image its node doesn't have yet (`ErrImageNeverPull`). You don't have to do anything: every few minutes (`nixlab-image-upgrade.timer`), each node lists its own pods, and when one waits for an image of the catalog's (`docker.io/nixlab-catalog/...`), the node upgrades to `main` at once, which builds the image, and the pod starts.

That run is **targeted**, unlike the nightly one:

- **It doesn't wait** for the nodes before it (they have no reason to upgrade), and builds `main` as it is, not the commit the node before it built. **A held rollout still stops it:** if a node before it failed its upgrade, it doesn't build.
- **It switches, never reboots:** a new kernel waits for the nightly run's reboot (in the window, drained, in order).
- **The nightly rollout isn't affected:** the node's record (`nixlab.dev/upgrade`) keeps its last nightly start, so neither this node nor the ones after it count the run as a step of tonight's rollout. Only a failure shows: it's recorded as failed, which holds the next nodes as a failed nightly run would.
- **At most once per commit of `main`** (the commit is in `/var/lib/nixlab/image-upgrade`), never while `nixos-upgrade` runs. A failed run fires `NixlabUpgradeFailed` and is tried again 5 minutes later, then 10, 20, 40, and every hour after that (`main`'s commit by then), until one works; after 3 failures in a row, `NixlabImageSwitchFailing` names the node and the image. The pod waits meanwhile (or `nix run .#upgrade`).

**The trade-off:** the node switches to *all* of `main`, not only the new image. Other changes you pushed since its last upgrade reach that node then (a switch, mid-day) rather than at night. To keep every node change for the night, turn it off; the new app's pod then waits for the nightly upgrade, or `nix run .#upgrade`:

```nix
# vars.nix
autoUpgrade.imageSwitch = false;
```

With monitoring, `nixlab_image_upgrade_triggered_total`, `nixlab_image_upgrade_last_timestamp_seconds` and `nixlab_image_upgrade_last_commit{commit="..."}` (textfile metrics) say when a node did it, and for which commit; `journalctl -u nixlab-image-upgrade` says which pod it was for. Continuous deploys don't need it (the nodes switch to every commit), nor labs without Kubernetes (no images).

The gate covers `nightly` mode with Kubernetes. **Without Kubernetes** (`kubernetes.enable = false`) there's no cluster to ask and no pods to drain: the nodes upgrade by the clock alone, as before, so give a slow node enough `spacingMinutes`. **Continuous deploys** (below) are staggered by time too.

### Continuous deploys

With `autoUpgrade.mode = "continuous"`, the nodes don't wait for the night. Each one runs [comin](https://github.com/nlewo/comin), which checks `main` every `pollSeconds` (60) and deploys each new commit within about a minute: push a change to a node's configuration, and it's live.

```nix
# vars.nix
autoUpgrade = {
  mode = "continuous";
  pollSeconds = 60;
};
```

- **A commit that fails to build or switch** leaves the node on its last good system, and `NixlabUpgradeFailed` fires (with monitoring on). Fix it in a new commit.
- **No reboots:** a new kernel waits until the node next reboots.
- **Staggered:** the first master deploys at once, and each next node `staggerSeconds` (60) after the one before, masters first. That's by time only: nothing checks that the nodes before it succeeded, so a commit that breaks the first nodes still reaches the others. For a cluster where that matters, keep `nightly`, whose rollout stops at the first failure.
- **What a node deployed:** `nix run .#status` shows each node's last deployed commit and whether it worked (from `/var/lib/nixlab/deployed`). `journalctl -u comin` shows each fetch and deploy, and `comin status` shows the current state.

Kubernetes apps don't change: the GitOps controller deploys them from the rendered branch either way.

## Trying a change locally first

`nix run .#vm` starts your master as a VM on your own machine: its real configuration from your working copy, with your age key so its secrets decrypt. SSH in with `ssh -p 2222 <username>@localhost`, and the node's HTTPS is on `https://localhost:8443`. It starts clean on every run. `Ctrl-A X` quits.

Use it to check that a change to the nodes builds, boots and starts its services before you push it. With GitOps on, the VM's Kubernetes apps still come from what's pushed (the rendered branch), so it's for the node side, not app changes. For those, `nixlab render` shows exactly what will be deployed.

### Faster upgrades: a binary cache

Every node builds its own system when it upgrades, which is slow on a small machine. Your CI already builds every node, so the nodes can download those builds instead:

1. Make a private [Cachix](https://cachix.org) cache (private: the builds contain your config).
2. In your repository's GitHub settings, set the variable `CACHIX_NODE_CACHE` to its name and the secret `CACHIX_AUTH_TOKEN` to a token that can push to it. CI then pushes each node's build.
3. In `vars.nix`:

   ```nix
   # vars.nix
   binaryCache = {
     url = "https://mylab.cachix.org";
     publicKey = "mylab.cachix.org-1:..."; # from the cache's settings page
   };
   ```

Nodes then fetch from it, trusting only what its key signed, and build only what isn't there. A private cache also needs a read token on the nodes: see Cachix's docs on `netrc`.

## nixlab's own versions

Your `flake.nix` pins nixlab to a release tag (`github:nixlab-sh/nixlab/v0.41.0`). Renovate opens a pull request for each new release: patch releases merge by themselves once CI passes, minor releases wait for you (labelled `nixlab-release`); its branch updates `flake.lock` to match. The weekly update keeps the tag; there, moving to a newer release is changing the tag, then `nix flake update nixlab`.

A repo made before v0.32 may have no tag in its nixlab URL (just `nixlab-sh/nixlab`), which follows nixlab's `main` between releases. Pin it to a release (`github:nixlab-sh/nixlab/v0.41.0`, then `nix flake update nixlab`) to get tested releases and their pull requests instead.

nixlab is before 1.0: it's still finding its shape, so a minor release may ask something of you. The numbers say what to expect:

| Release | What changes for you |
|---|---|
| **patch** (0.31.0 → 0.31.1) | Fixes. Nothing to do. |
| **minor** (0.30 → 0.31) | New options and features, off or harmless by default. Usually nothing to do. When something in `vars.nix`, or a step on the cluster, does need changing, the release notes say so first, under **Upgrading**. |

1.0 will mean those minor releases stop asking anything of you: breaking changes then wait for 2.0. (Releases before 0.31.1 were numbered 1.x; they were renumbered to 0.x, on the same commits.)

Every release's notes end with **Upgrading**, which says what to do, if anything. Each release is also tested against the previous one's deployed state (`vm-upgrade`), so an upgrade can't fail on objects Kubernetes won't change in place.

## When an update breaks something

- **An app:** revert the update commit on `main` (`git revert <sha>` and push); Argo CD rolls back. Or roll back one app in the Argo CD UI (History and rollback).
- **A node:** the previous NixOS generation is still there. Reboot and pick it in the boot menu, or run `sudo nixos-rebuild switch --rollback`. Then revert the commit so the next nightly run doesn't upgrade it again.
- **Pause updates:** turn off the workflow (Actions → Renovate, or Weekly updates → Disable workflow) and/or set `autoUpgrade.enable = false` (push it, then `nixlab upgrade` once for that to take effect; later, `nixlab upgrade` still deploys `main` when you ask).

With [monitoring](./monitoring.md) on, failing apps after an update show up as `ArgoAppDegraded`, and the standard alerts cover nodes that don't come back.
