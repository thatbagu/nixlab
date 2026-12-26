# Contributing to nixlab

## Getting started

You only need Nix with flakes enabled:

```bash
# Check your setup
nix --version          # 2.18+
nix flake show         # should print the nixlab outputs without errors
```

Clone the repo and you're ready:

```bash
git clone https://github.com/nixlab-sh/nixlab
cd nixlab
```

There are no extra dev dependencies. The flake itself pulls everything in.

## What to work on

Issues labeled [good first issue](https://github.com/nixlab-sh/nixlab/labels/good%20first%20issue) are small and self-contained. The easiest place to start is a [catalog request](https://github.com/nixlab-sh/nixlab/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22+label%3Acatalog) - one app, one file, with what "done" means already written out; see [Writing a Catalog Entry](https://nixlab.sh/docs/catalog-entries.html). Other good first contributions:

- **New apps** - drop a module into `apps/` (`nix run .#new-app` scaffolds one; see `docs/adding-charts.md`). Platform services go under `modules/k8s/platform/` and are imported in `modules/k8s/nixidy.nix`. Check the render with `nix run .#render`.
- **Start with `nix run .#new`** - `nix run .#new -- catalog-app <name>` or `nix run .#new -- platform-service <name>` writes the skeleton with everything it needs (its pin's stub, its switch, its changie fragment, its test hookup); the build refuses it, naming each `# TODO(new):` line left, until you've filled them in. Then `nix run .#fix`.
- **vars.nix options** - if a service needs a new user-configurable field, declare it in `modules/vars/options.nix` and regenerate the Settings Reference (see [Developing nixlab: Adding a setting](https://nixlab.sh/docs/developing.html#adding-a-setting)).
- **Catalog apps** - one data file in `catalog/` turns on a popular app with one line of `vars.nix` (see [Adding an app to the catalog](https://nixlab.sh/docs/developing.html#adding-an-app-to-the-catalog)).
- **Documentation** - the docs live in `docs/`, in two levels: the Guide (running a lab) and Advanced (how it works, developing nixlab). Fix inaccuracies, expand thin sections, or add examples; see [Developing nixlab: The docs](https://nixlab.sh/docs/developing.html#the-docs).
- **Impermanence entries** - if a service needs state across reboots, add its paths to `modules/nixos/base/impermanence/default.nix`.

Before starting something large, open an issue to discuss the approach.

## Submitting changes

1. Fork the repo and create a branch from `main`.
2. Make your changes. Keep commits focused - one logical change per commit.
3. Open a pull request against `main`. Describe what changed and why.

CI runs every check on your pull request (forks too: nixlab's binary cache is readable without a token), though usually only the VM tests your files can affect, and it skips any check that already passed with your exact inputs (it's sitting in the binary cache); label it `full-ci` to run everything regardless. A new setting or feature comes with a test: usually a test configuration in `tests/labs.nix` (it gets evaluation and render checks for free) and a few assertions in `tests/unit/`; see [Testing & CI](https://nixlab.sh/docs/testing.html). If you also tried it on real machines, say so in the pull request.

**Add a changelog fragment** if your pull request changes code (CI's `changelog-fragment` check fails otherwise, with this same instruction): a file in `.changes/unreleased/`, one bullet point for CHANGELOG.md's next release. `nix run .#new` writes one for you for a new catalog app or platform service; otherwise run `changie new` (pick a kind - New, Breaking, Docs, Under the hood or Fixes; add Upgrading too when a lab must change something) or write the file by hand:

```yaml
# .changes/unreleased/<anything>.yaml
kind: New
body: |-
  **What changed, in bold, a short phrase** - the rest of the sentence, for
  the person running a lab: what they'll notice, and what to do, if anything.
```

A fragment's body becomes one bullet, so a list inside it must be indented: four spaces in the YAML file (`    - item`), not two (`tests/unit/changelog.nix`'s `changelog-fragment-nesting` check enforces it). Write it the way CHANGELOG.md's own entries read (see its history, or the [docs style guide](#writing-docs) below): short sentences, "you" and the active voice, reason before detail. Nothing else touches CHANGELOG.md directly - the release workflow batches every fragment into the next version's section (`changie batch` and `changie merge`; see [Releasing](#releasing)) and `tests/unit/changelog.nix`'s `changelog-merge` check keeps it byte-identical to that. A pull request that genuinely needs no fragment (a typo, something an earlier fragment already covers) can skip this with the `no-changelog` label instead.

A maintainer merges your pull request through GitHub's merge queue (added to the queue instead of merged by hand): it re-runs CI on your changes merged onto `main`'s latest tip before `main` ever gets them.

Changed a pin, a catalog entry, `vars.nix`'s options, the alert rules or anything else a generated file (`docs/cli.md`, `docs/catalog.md`, `docs/platform-services.md`, `docs/interfaces.md`, `docs/alerts.md`, `docs/options/`, `tests/snapshots/derived/`, `pins/lock.json`) follows from? Don't hand-edit it or its hashes. On a branch in this repo (not a fork's), `.github/workflows/fix.yml` runs `nix run .#fix` and pushes the result back to your pull request before the other checks run, so the diff you see is what CI checked. Run `nix run .#fix` yourself first if you can: it's faster than waiting for CI, and a fork's pull request has to (the workflow never runs there).

## Code layout

[Developing nixlab](https://nixlab.sh/docs/developing.html) walks through the code in more detail.

nixlab is a library flake; homelabs use it as an input (`nix flake init -t github:nixlab-sh/nixlab`).

| Path | |
|---|---|
| `flake.nix` | `lib.mkFlake`, `lib.mkNixlab`, `templates.default`, checks |
| `lib/` | the shared library: pure functions every part uses (`nodes`, `priorities`, `oci`, `catalog`, ...), the app helpers (`apps/`, one file per helper) and the builders (`build/`: `mk-nixlab.nix` / `mk-flake.nix`, which assemble a lab) |
| `modules/nixos/` | what runs on the nodes: `base/` on every node (the entry point `node.nix`, packages, SOPS, impermanence, disks, encryption, upgrades), `cluster/` k3s and the master's side of the cluster (bootstrap, handover to GitOps, node commands), `native/` what runs without Kubernetes (gateway, VPN, monitoring, apps), `extras/` the optional rest (NAS, power, Tailscale, the tunnel) |
| `modules/core/` | the core services behind one interface (`dns/`, `status/`, `monitoring/`, `vpn/`, `gateway/`): what each must do, computed once, and its two implementations (`kubernetes.nix`, `native.nix`) that the deploying modules in `k8s/` and `nixos/native/` read |
| `modules/k8s/` | the render only, as nixidy modules: the platform (`platform/{core,dns,vpn}`), the swappable GitOps engines and network stacks (`backends/{gitops,network}`), the Secrets' declarations (`secrets/`), the built-in apps (`apps/`), the catalog's wiring |
| `modules/vars/` | the typed `vars.nix` settings (`options.nix`) and the settings derived from them and the checks across settings (`derived/`, carried in the typed settings as `_nixlab.derived`: nixidy modules get it as `vars`, NixOS modules as `derived`); pure helpers are in `lib/` (`net.nix`, `names.nix`) |
| `pins/` | every version nixlab pins, in two files like `flake.nix` and `flake.lock`: `default.nix`, what to run (images by tag and digest, read as `nixlab.images.<name>`; Helm charts by version, named `"<repo>/<chart>"`, read as `charts.<repo>.<chart>`; the charts' own images; the VM tests' fixtures; the Gateway API release), and `lock.json`, what follows from it (chart and release hashes, the VM tests' preloaded images by digest), written by `nix run .#fix` |
| `catalog/` | the app catalog: one data file per app |
| `tools/` | the `nix run` helpers |
| `template/` | the starter homelab repo (`vars.nix` with every option documented, workflows) |
| `tests/` | everything `nix flake check` runs (`vm/`: the VM tests, `promtool/`: the alert rules' unit tests) |
| `docs/` | the documentation site |

To try a change against a real homelab repo, point its input at your checkout: `nix flake check --override-input nixlab path:/path/to/nixlab`.

## Tests

Everything is tested with `nix flake check`: every configuration variant, full node builds, the alert rules' unit tests, the `nix run` tools in a sandbox, and NixOS VM tests that boot the real master configuration. CI runs the same checks in parallel jobs.

See [Testing & CI](https://nixlab.sh/docs/testing.html) for what each check proves, how to run them locally (VM tests need KVM) and how to write one (tests are Nix data: lists of steps, see `tests/lib.nix`).

## Code style

**Nix:**

- **Formatting is [nixfmt](https://github.com/NixOS/nixfmt)'s**, the official style nixpkgs uses (RFC 166). Run `nix fmt` before committing (editors with nixfmt on save do the same); CI fails on unformatted Nix, so the style can't drift.
- The repo was reformatted once, in a commit listed in `.git-blame-ignore-revs`. To have `git blame` skip it locally: `git config blame.ignoreRevsFile .git-blame-ignore-revs` (GitHub's blame view does this by itself).
- Use `let ... in` blocks for local names; avoid deeply nested attribute sets.
- Prefer named arguments over positional ones in module functions.
- Comments in `vars.nix` are user-facing - write them for someone who doesn't know Nix.
- Module options get a `description` string.

**No hand-written shell or Python files.** Logic lives in Nix. Where something must run (a `nix run` tool, a systemd unit, a test), Nix generates the script: tools are `writeShellApplication`s in `tools/` (shellchecked at build time), tests are steps in `tests/`. Keep the command strings short, and quote variable expansions.

**General:**

- Commit `secrets.yaml` - it is encrypted with [SOPS](https://github.com/getsops/sops) and safe to store in git. Use `secrets.yaml.example` as the template for initial setup.
- Keep `vars.nix` comments accurate - they are the primary user documentation for configuration.

## Writing docs

The docs live in `docs/`, in two levels (the Guide: running a lab; Advanced: how it works, developing nixlab), plus `README.md` and this file. They follow one style guide, below. The [docs readability audit](https://nixlab.sh/docs/developing.html#the-docs) is why it exists: short sentences read, long ones full of asides don't.

The guide applies to every page, and (rule 15) to the strings that generated pages are built from: `options.nix` descriptions, a catalog entry's `meta` and `docs/<name>.nix`, platform and interface `docs` fields, and alert rules' `summary`, `description` and `when`.

1. **One idea per sentence.**
   Before (`docs/README.md`): "Your repo holds only your configuration (`vars.nix`, your apps, encrypted secrets); nixlab is a dependency you upgrade by changing its version."
   After: "Your repo holds only your configuration: `vars.nix`, your apps, encrypted secrets. nixlab is a dependency you upgrade by changing its version."

2. **Keep sentences to about 25-30 words. Over 35 usually hides a list: make the list explicit.**
   Before (`README.md`'s old "Tested like infrastructure"): "35 VM tests boot real machines in QEMU on every code change, offline, and check what a homelab actually goes through: a master powered off in a three-master cluster, installs onto blank disks with the real `nixlab install`, an encrypted install unlocked by a software TPM, a UPS power cut, ... and apps running without Kubernetes." (74 words, nine things in one sentence)
   After: "35 VM tests boot real machines in QEMU on every code change, offline. They check what a homelab actually goes through:" followed by one list item per thing.

3. **At most one level of aside. Never a colon inside parentheses inside a colon.**
   Before (`docs/architecture.md`): "An implementation is one provider on one runtime (`pihole-kubernetes`, `pihole-native`, ...): the runtime's file (`kubernetes.nix`, `native.nix`: where the routes, the gateway's address and the server's address come from) under the provider's (`pihole.nix`, `blocky.nix`: whether routed names come from ExternalDNS, its own names)."
   After: split it. One sentence for what an implementation is, a short table for the two files each provider has and what each decides.

4. **Reason before detail.**
   Before (`docs/catalog-entries.md`, "Hooks and conversions", after a long paragraph on retries): "...as `retire.before` does while the data isn't handed over yet. So **a hook must be idempotent**: running it twice does no harm."
   After: "**A hook must be idempotent: running it twice does no harm.** That's because a failing hook is retried like a failing restore, ..."

5. **Ordered actions are a numbered list.**
   Before (`README.md`'s old Quick Start): "`nixlab start` creates your lab's repo, writes nixlab's installer to a USB stick, finds your machine on the network once it boots from it, pairs with it using the code on its screen, installs it, and ends with your apps' addresses and what to set on your router."
   After: one short sentence saying what the command does, then a numbered (or, for a choice, a plain) list of the steps.

6. **Lookups go in tables with short cells. Longer content goes in prose below the table.**
   Before (`docs/architecture.md`): "The NixOS firewall is **on** and allows only what the cluster needs from the LAN: SSH (22), the Kubernetes API (6443), the kubelet (10250), the network stack's ports (flannel: VXLAN 8472/UDP and MetalLB memberlist 7946 TCP/UDP; Cilium: ...) and the NodePort range."
   After: a `| Port | What |` table, one row per port, with the firewall's general behavior (restricting to `lan.subnet`, etc.) as prose below it.

7. **Define jargon at first use in Guide pages and link to the glossary.**
   Before (`CHANGELOG.md`): "...it's a Job in the sync wave ahead of everything else in the app, so it runs ... before the app's workload is pruned."
   After: "...a Job in a sync wave (the order Argo CD brings up an app's pieces, waiting for each wave to be healthy before the next starts) ahead of everything else in the app, ..." - defined inline, with a glossary link once `glossary.md` exists.

8. **Use "you" and the active voice. Name the actor (nixlab, Kubernetes, Argo CD, you).**
   Before (`docs/architecture.md`): "...each core service sits behind one interface ...: what the service must do is computed once there, from the evaluated settings and the render, ..."
   After: "...nixlab computes what the service must do once, from the evaluated settings and the render, ..."

9. **Every page opens with 1-2 sentences: who it's for, and what they'll get.**
   Before (`docs/catalog-entries.md`'s actual opening): "A `[catalog](./catalog.md)` app is one file of data: what the app is, how it runs natively ..."
   After: "This page is for adding an app to the catalog. You'll end with one file that turns the app on, the same way for everyone. A catalog app is ..."

10. **A parenthesis holds a single short aside, never a clause.**
    Before (`docs/nextcloud.md`): "...(`trusted_proxies`: the pod network on Kubernetes; natively this node, the pod network and your nodes' addresses)"
    After: pull it out of the parenthesis into its own sentence, or a two-row table (Kubernetes / natively).

11. **One callout style per purpose: "See also" vs \*\*Warning:\*\*.**
    Before: nixlab uses the same `> **bold**` blockquote for a "see also" (`docs/architecture.md`: `"> **The short version** is [How It Works](./how-it-works.md)."`) and for a maturity note (`docs/getting-started.md`: "> **New in v0.33.0.** `nixlab start` is tested in CI ..., but not yet on many real machines.").
    After: keep the `>` blockquote for "see also" only; a maturity or caveat note is a plain paragraph starting **Warning:** or **Note:**, not a blockquote.

12. **Index items get a short clause, not a noun stack.**
    Before (`docs/README.md`, under "Apps"): "- On Kubernetes, or natively on a machine (Podman or a NixOS module)."
    After: "- Runs on Kubernetes, or natively on a machine, through Podman or a NixOS module."

13. **Consistent terms**, fixed here until `glossary.md` exists:
    - **app**: what you turn on in `vars.nix` (`apps.jellyfin.enable = true`). **entry**: the catalog file that defines it (`catalog/jellyfin.nix`).
    - **runtime**: `native` or `kubernetes`, an app's `runtime` setting. **side**: the same thing, but only inside the handover docs (retiring a side, taking over a side).
    - **platform service** ⊃ **core service**: every core service (the ones behind an interface in `modules/core/`: DNS, status, monitoring, VPN, gateway) is a platform service; not every platform service is a core service.

14. **Code blocks: the file path as the first comment; a worked example near every option that isn't obvious.**
    Before (`docs/nextcloud.md`): a fenced ` ```nix ` block starting straight with `apps.nextcloud.native.services.nextcloud = {` - no path.
    After (`docs/nextcloud.md`, a few lines up): ` ```nix ` then `# vars.nix` as its own first line, before the setting.

15. **The rules apply to option descriptions, catalog meta/docs, platform/interface docs fields and alert summary/description/when strings** - see "Generated pages" below.

**Generated pages are never hand-edited.** Fix the generator, then regenerate:

| Page | Generator |
|---|---|
| `docs/catalog.md` | `catalog/_page.nix` |
| `docs/apps/` | `catalog/_apps-page.nix` |
| `docs/options/` | `modules/vars/doc.nix`, from the descriptions in `modules/vars/options.nix` |
| `docs/cli.md` | `tools/cli.nix` |
| `docs/alerts.md` | `modules/core/monitoring/alerts-page.nix` |
| `docs/credits.md` | `lib/build/credits-page.nix` |
| `docs/platform-services.md` | `modules/k8s/platform/_page.nix` |
| `docs/interfaces.md` | `modules/core/_page.nix` |

## Commit messages

Follow [Conventional Commits](https://www.conventionalcommits.org/):

```
feat: add signal-proxy ingress to externaldns group
fix: rollback script: handle missing old_roots directory
docs: add wireguard client setup section
chore: bump pihole to 2025.11.1
```

Subject line: imperative mood, no period, 72 characters max.
Body: explain the *why*, not the *what*, when it's not obvious.

## Use of generative AI

nixlab itself is largely written with AI assistance (see [AI usage disclosure](AI_DISCLOSURE.md)), and AI-assisted contributions are welcome on the same terms:

- **Disclose it in each commit** with a trailer naming the tool and model, e.g. `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`, or `Assisted-by: <tool> (<model and version>)`. Mention in the pull request how the tool helped (wrote the code, drafted the docs, reviewed only). Contributions without AI need nothing.
- **You are the author.** You must understand every line you submit, be able to explain its design, and have run it: the same bar as code you typed yourself. Pull requests that look generated and unreviewed will be closed.
- **Licensing:** make sure your tool's terms don't restrict how its output can be used under the MIT license, and that the output doesn't reproduce third-party code. If it does, the code needs its license and attribution, or it can't be contributed.
- **Tests and checks still decide.** AI-assisted or not, a change comes with tests and passes CI.

## Releasing

`main` only takes pull requests whose CI passed, so a release is two runs of **Actions → Release**:

1. As changes are merged, each pull request's own changelog fragment (`.changes/unreleased/`; a lab-affecting one with an **Upgrading** fragment too) piles up, unreleased.
2. **Release → step `prepare`**, with the version and a title. Pick the version by [nixlab's versioning](https://nixlab.sh/docs/updates.html#nixlabs-own-versions): fixes are a patch, anything new a minor. It batches every fragment into `## v0.32.0: <title>` (`changie batch`, then `changie merge`: `.changie.yaml`) and points new labs at the release, as a pull request. Merge it once CI passes.
3. **Release → step `publish`**, with the version. It releases the merge commit of step 2's pull request: checks that commit has the section and the pointers and that CI (`ci-ok`) passed on it, tags it, publishes the GitHub release with those notes, builds the installer images from the tag, and opens a pull request pointing the upgrade test (`vm-upgrade`) at the new release. Merge that once CI passes.

`main` needn't wait between steps 2 and 3: what merges after the release's pull request just isn't in the release. To release another commit (say, a fix merged since), give `publish` its `sha`: any commit on `main`'s history, checked the same way. Without a merged release pull request, `publish` takes `main`'s HEAD.

For those pull requests to run CI by themselves, the workflow needs a token that may open pull requests (`RELEASE_TOKEN`, or Renovate's `RENOVATE_TOKEN`); with only its own token, push an empty commit to the branch to start CI.

## License

MIT. By contributing you agree your changes are released under the same license.
