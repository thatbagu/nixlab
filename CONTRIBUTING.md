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
git clone https://github.com/thatbagu/nixlab
cd nixlab
```

There are no extra dev dependencies. The flake itself pulls everything in.

## What to work on

Issues labeled [good first issue](https://github.com/thatbagu/nixlab/labels/good%20first%20issue) are small and self-contained. Other good first contributions:

- **New apps** - drop a module into `apps/` (`nix run .#new-app` scaffolds one; see `docs/adding-charts.md`). Platform services go under `modules/k8s/platform/` and are imported in `modules/k8s/nixidy.nix`. Check the render with `nix run .#render`.
- **Start with `nix run .#new`** - `nix run .#new -- catalog-app <name>` or `nix run .#new -- platform-service <name>` writes the skeleton with everything it needs (its pin's stub, its switch, its CHANGELOG line, its test hookup); the build refuses it, naming each `# TODO(new):` line left, until you've filled them in. Then `nix run .#fix`.
- **vars.nix options** - if a service needs a new user-configurable field, declare it in `modules/vars/options.nix` and regenerate the Settings Reference (see [Developing nixlab: Adding a setting](https://thatbagu.github.io/nixlab/developing.html#adding-a-setting)).
- **Catalog apps** - one data file in `catalog/` turns on a popular app with one line of `vars.nix` (see [Adding an app to the catalog](https://thatbagu.github.io/nixlab/developing.html#adding-an-app-to-the-catalog)).
- **Documentation** - the docs live in `docs/`, in two levels: the Guide (running a lab) and Advanced (how it works, developing nixlab). Fix inaccuracies, expand thin sections, or add examples; see [Developing nixlab: The docs](https://thatbagu.github.io/nixlab/developing.html#the-docs).
- **Impermanence entries** - if a service needs state across reboots, add its paths to `modules/nixos/base/impermanence/default.nix`.

Before starting something large, open an issue to discuss the approach.

## Submitting changes

1. Fork the repo and create a branch from `main`.
2. Make your changes. Keep commits focused - one logical change per commit.
3. Open a pull request against `main`. Describe what changed and why.

CI runs every check on your pull request (forks too: nixlab's binary cache is readable without a token). A new setting or feature comes with a test: usually a test configuration in `tests/labs.nix` (it gets evaluation and render checks for free) and a few assertions in `tests/unit/`; see [Testing & CI](https://thatbagu.github.io/nixlab/testing.html). If you also tried it on real machines, say so in the pull request.

Changed a pin, a catalog entry, `vars.nix`'s options, the alert rules or anything else a generated file (`docs/cli.md`, `docs/catalog.md`, `docs/platform-services.md`, `docs/interfaces.md`, `docs/alerts.md`, `docs/options/`, `tests/snapshots/derived/`, `pins/lock.json`) follows from? Don't hand-edit it or its hashes. On a branch in this repo (not a fork's), `.github/workflows/fix.yml` runs `nix run .#fix` and pushes the result back to your pull request before the other checks run, so the diff you see is what CI checked. Run `nix run .#fix` yourself first if you can: it's faster than waiting for CI, and a fork's pull request has to (the workflow never runs there).

## Code layout

[Developing nixlab](https://thatbagu.github.io/nixlab/developing.html) walks through the code in more detail.

nixlab is a library flake; homelabs use it as an input (`nix flake init -t github:thatbagu/nixlab`).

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

See [Testing & CI](https://thatbagu.github.io/nixlab/testing.html) for what each check proves, how to run them locally (VM tests need KVM) and how to write one (tests are Nix data: lists of steps, see `tests/lib.nix`).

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

1. As changes are merged, the ones labs will notice go into `CHANGELOG.md` under **Unreleased**, with an **Upgrading** section when a lab must change something.
2. **Release → step `prepare`**, with the version and a title. Pick the version by [nixlab's versioning](https://thatbagu.github.io/nixlab/updates.html#nixlabs-own-versions): fixes are a patch, anything new a minor. It opens a pull request that turns **Unreleased** into `## v0.32.0: <title>` and points new labs at the release. Merge it once CI passes.
3. **Release → step `publish`**, with the version. It releases the merge commit of step 2's pull request: checks that commit has the section and the pointers and that CI (`ci-ok`) passed on it, tags it, publishes the GitHub release with those notes, builds the installer images from the tag, and opens a pull request pointing the upgrade test (`vm-upgrade`) at the new release. Merge that once CI passes.

`main` needn't wait between steps 2 and 3: what merges after the release's pull request just isn't in the release. To release another commit (say, a fix merged since), give `publish` its `sha`: any commit on `main`'s history, checked the same way. Without a merged release pull request, `publish` takes `main`'s HEAD.

For those pull requests to run CI by themselves, the workflow needs a token that may open pull requests (`RELEASE_TOKEN`, or Renovate's `RENOVATE_TOKEN`); with only its own token, push an empty commit to the branch to start CI.

## License

MIT. By contributing you agree your changes are released under the same license.
