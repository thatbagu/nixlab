# Staying Up to Date

Updates mostly take care of themselves. This page is what you need to know to run a [lab](./glossary.md#lab). See [Updates](./updates.md) for the details: how updates are tested, binary caches, continuous deploys.

## How updates reach your lab

1. **Your repo gets updates as pull requests.** Renovate opens one per [app](./glossary.md#app): nixlab (and with it NixOS), and each of your apps' [chart](./glossary.md#chart) and [images](./glossary.md#image) together. CI tests each one.
2. **Safe updates merge themselves** when CI passes: a chart's patch and minor versions, a nixlab patch release.
3. **Others wait for you.** A new image digest (a new build of the same image tag — nixlab doesn't check image signatures yet), a new major version, a new image tag, or a new nixlab minor release each gets a pull request of its own. Read it, then merge.
4. **Your machines follow `main`.** Every night at 03:30 they rebuild themselves, one at a time. They reboot only when the kernel changed, and only between 03:00 and 06:00.
5. **A new catalog app doesn't wait for the night, if it needs a [node's](./glossary.md#node) switch.** Some catalog apps run as a [NixOS image](./glossary.md#nixos-image), built by each node when it switches. Turning one on makes its node switch to `main` by itself within a few minutes, with no reboot, and that brings the rest of `main` to that node too. See [details, and how to turn it off](./updates.md#a-missing-catalog-image-switches-the-node).

Renovate needs a token, once. See [Updates: Renovate](./updates.md#renovate). Don't want to set it up? `nixlab update` applies the safe updates by hand, or switch to the built-in weekly update job.

## Faster: changes within a minute

By default machines pick up changes overnight. To have them deploy each push within about a minute:

```nix
# vars.nix
autoUpgrade.mode = "continuous";
```

Machines then never reboot by themselves (a new kernel waits for the next reboot). Apps in Kubernetes always update within minutes, either way.

## Upgrading nixlab itself

Your `flake.nix` pins a nixlab release, e.g. `github:nixlab-sh/nixlab/v0.40.0`. Renovate opens a pull request for each new release. Patch releases (0.31.1 → 0.31.2) are fixes, and merge by themselves once CI passes. A new minor release (0.31 → 0.32) waits for you. Read its release notes — the **Upgrading** section says if you need to do anything — then merge. By hand, change the tag in `flake.nix` and run `nix flake update nixlab`.

Some past upgrades needed extra steps on the cluster, beyond what their release notes said at the time. See [Upgrade Notes](./upgrade-notes.md) if you're coming from an older release.

## When an update breaks something

- **An app.** Revert the update's commit on `main` (`git revert <sha>`, then push). The app rolls back.
- **A machine.** Its previous system is still there. Pick it in the boot menu, or run `sudo nixos-rebuild switch --rollback` on it. Then revert the commit, so the next night doesn't upgrade it again.
- **Argo CD says `field is immutable`** on a Deployment (or a StatefulSet, a DaemonSet), and retries forever while the old pods keep running. That means the update changed its selector, which Kubernetes can't change in place. Delete it once — `kubectl -n <namespace> delete deployment <name>`, its volumes stay — and Argo CD creates it anew. The masters do this themselves at their next switch (`nixlab-changed-selectors`). nixlab's own apps keep their selectors from release to release, so this shouldn't happen with them.
- **Pause updates.** Set `autoUpgrade.enable = false;` and disable the Renovate workflow in GitHub's Actions tab.

With [monitoring](./monitoring.md) on, a failed machine upgrade (`NixlabUpgradeFailed`) or an app broken by an update (`ArgoAppDegraded`) sends you an alert.
