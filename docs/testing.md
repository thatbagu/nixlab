# Testing & CI

There are two sets of checks: the ones that test **nixlab itself** (in the nixlab repo, before every release), and the ones in **your repo**, which make sure your configuration builds before it reaches the cluster.

## Your repo

`nix flake init -t github:nixlab-sh/nixlab/v0.40.0` gives your repo these workflows in `.github/workflows/`:

| Workflow | Runs | Does |
|---|---|---|
| `ci.yml` | every push and pull request | `nix flake check` (your manifests render, every node's configuration evaluates, the tools build), then a **full build of every node** in `vars.nix` (pushed to your binary cache, if you set one up) |
| `k8s-render.yml` | pushes to `main` that touch `vars.nix`, `apps/`, `pins/`, `charts/`, `secrets/`, `.sops.yaml`, `flake.nix` or `flake.lock` | renders the Kubernetes manifests and commits them to `renderedBranch`, which Argo CD syncs; a failed render opens an issue labelled `render-failure` (later failures comment on it) |
| `renovate.yml` | daily, or by hand | Renovate: one pull request per app, the safe ones merged when CI passes (see [Updates](./updates.md#renovate)) |
| `renovate-fix.yml` | each push to a Renovate branch | `nix run .#fix` on the branch (the lock's hashes, the update groups), pushed before the other checks |
| `update.yml` | Mondays 01:00 UTC, or by hand | the built-in alternative to Renovate: each app's update tested alone, merged or opened as a pull request (see [Updates](./updates.md#the-weekly-update)) |

`nixlab start` asks whether you want Renovate (the first two) or the weekly update, and removes the other.

### Binary cache

Helm charts download from GitHub release pages, which can time out for hours at a time. So every workflow first reads nixlab's public binary cache, `thatbagu0nixlab.cachix.org`: your charts are the same store paths as nixlab's (same chart versions, same hashes), so they come from there instead. This needs no account or token. A chart that isn't cached yet downloads from GitHub, and the render retries if that download fails.

Reading a cache means trusting its signing key, the same trust as running nixlab's code. To build everything yourself instead, delete the `cachix/cachix-action` step.

**Your own cache** (optional), e.g. for charts your apps add:
1. create a cache at [cachix.org](https://app.cachix.org) and a token with write access;
2. in your repo settings, add the variable `CACHIX_CACHE` (the cache's name) and the secret `CACHIX_AUTH_TOKEN`.

CI then reads both caches and pushes new **chart downloads** to yours. It pushes nothing else, so even a public cache never receives builds of your (possibly private) configuration.

`secrets.yaml` stays encrypted in CI: sops-nix only checks that the keys your configuration declares exist, it never decrypts them during a build.

Run the same checks locally before pushing:

```bash
nix flake check                 # render + evaluate every node + tools
nixlab render                # look at the manifests (./result, one directory per app)
nix build .#nixosConfigurations.<node>.config.system.build.toplevel   # build one node
```

## How nixlab is tested

Everything is a `nix flake check` check, defined in [`tests/`](https://github.com/nixlab-sh/nixlab/tree/main/tests). The starter repo's `vars.nix` has only placeholders, so the tests build a small **fake cluster** (two nodes, two VPN users, example secrets) and variants of it, each with the same `mkNixlab` your repo uses:

The checks fall into a few kinds (`nix flake show` lists every one):

| Kind | Examples | What they prove |
|---|---|---|
| **Renders and evaluations** | `render-<variant>`, `eval-<variant>`, `layers`, `template-node` | the manifests render and the master's NixOS configuration evaluates in each variant: no Cloudflare, every layer off, Flux, Cilium, one machine, no Kubernetes, backups to S3 or NFS, both monitoring flavors; and the starter repo's node evaluates through `mkFlake` |
| **Full builds** | `host-master`, `host-worker` | a master and a worker **build completely** |
| **Features** | `features`, `catalog`, `overrides`, `compose-app`, `chart-app`, `database`, `auth`, `devices`, `vpn-egress`, `status-page`, `native-apps`, `tunnel` | each switch and helper produces the right objects and nothing else: apps, pushed secrets, DNS records, routes, the upgrade schedule |
| **Validation** | `validation` | bad settings are refused with the right message (a malformed address, single sign-on without the VPN, the built-in Nextcloud's old settings, a misspelled app in `overrides`) |
| **Generated docs** | `options-doc`, `cli-reference`, `catalog-reference`, `apps-reference` | `docs/options/`, `docs/cli.md`, `docs/catalog.md` and `docs/apps/` match the code |
| **Alert rules** | `monitoring-rules` | `promtool` checks every alert rule and runs their **unit tests**: synthetic metrics in, expected alerts out, including the cases that must not fire |
| **Tools** | `tools`, `tool-install`, `tool-reinstall`, `tool-rekey`, `tool-status`, `tool-routes`, `nixlab-sh`, ... | the `nixlab` commands run **for real** in the build sandbox (no network, a throwaway `$HOME`) against a fresh copy of the starter repo |
| **VM tests** | `vm-*` | **real machines in QEMU**, booting the real configuration (below) |

The VM tests, by area:

| Area | Tests |
|---|---|
| The cluster | `vm-cluster` (k3s, secrets, Argo CD bootstrap, every object accepted), `vm-multinode`, `vm-ha` (three masters, one powered off), `vm-single`, `vm-minimal` (every layer off), `vm-flux-bootstrap`, `vm-cilium-bootstrap`, `vm-bootstrap`, `vm-gitops-switch` (Argo CD ↔ Flux on a running cluster) |
| Installing and lifecycle | `vm-install`, `vm-install-encrypted` (TPM unlock), `vm-netboot`, `vm-upgrade` (from the previous release's deployed state) |
| Network and access | `vm-gateway` (HTTPS, the edge proxy, the client's real address), `vm-sso`, `vm-auth`, `vm-tailscale`, `vm-tunnel` |
| Data | `vm-longhorn` (a backup restored byte for byte), `vm-app-backups`, `vm-cold-restore`, `vm-nas`, `vm-nas-app` |
| Apps | `vm-catalog-*`, `vm-compose-app`, `vm-compose-native`, `vm-native-app`, `vm-devices`, `vm-status-page` |
| Without Kubernetes | `vm-no-kubernetes`, `vm-no-kubernetes-multi` (two machines), `vm-native-vpn`, `vm-native-monitoring` |
| Operations | `vm-monitoring`, `vm-monitoring-full` (an alert reaches a webhook), `vm-power` (a UPS power cut) |

The VM tests boot exactly the modules your nodes run (the same `mkNixlab`), with three test-only changes: the disk layout comes from the VM, k3s gets its container images preloaded (the VM has no internet), and the secrets are decrypted with a **published test-only key** (`tests/vm/age-key.txt`; `tests/vm/secrets.yaml` holds only fake values).

### CI

`.github/workflows/ci.yml` runs on every pull request, push to `main`, and merge queue entry (GitHub's merge queue, `merge_group`, once the repo's ruleset turns it on: maintainers add a pull request to the queue instead of merging it by hand, and the queue itself waits on `ci-ok` before merging). The checks are split into parallel jobs so the slow ones don't queue behind each other: `quick` (split into 4 deterministic shards, `quick-1`..`quick-4`, by each check's position in the flake's own list, since lumping every cheap check into one job made it the slowest), `quick-eval` and `quick-render` (eval-*, render-*, still one job each: they're small already), `hosts` (`host-master`, `host-worker`), and one job per VM test (the groups are made from the flake's list of checks, so a new check runs without being listed anywhere). Next to them, `lint` checks the formatting (the flake's `formatting` check: nixfmt), lints the Nix (statix, with `statix.toml`; deadnix, unused let bindings), the workflows (actionlint), `nixlab.sh` (shellcheck), the Renovate preset, and every link and anchor in the docs site (mdBook, then lychee, offline), and `portable` runs `nixlab.sh` on machines without Nix. **`ci-ok`** sums them up: it's the one check `main` requires. A full run takes about 35 minutes (the slowest job, `vm-cilium-bootstrap`). A check that passed is pushed to the binary cache, so a later run whose inputs didn't change gets it from there instead of running it again, and a hung job is stopped after 60 minutes.

Each job caches its Nix store between runs. Helm charts come from a public binary cache (`thatbagu0nixlab.cachix.org`) rather than GitHub release pages, which time out for hours at a time; the jobs push new chart and image downloads (and passing checks) to it, and only where the `CACHIX_AUTH_TOKEN` secret is set (pull requests from forks read it without pushing). The same cache also lets a run skip a check outright, before any job for it even starts: the `changes` job asks [`nix-eval-jobs`](https://github.com/nix-community/nix-eval-jobs) to evaluate each selected check and check its cache status against the same substituters (no token needed: it's public-read), then drops a check that already has a passing result under today's exact inputs. A short selection is checked right there; a longer one is handed to `plan` (a matrix of parallel jobs, each evaluating its own slice of the selection) and `plan_merge` (which combines their results), since evaluating every NixOS system a check builds is the slow part, and that only shrinks by spreading it across runners, not just worker processes on one. A job is dropped only once every one of its checks is cached, so one new check in an otherwise-cached group still runs that whole group; a `plan` shard that fails just means its checks are treated as not cached, same as `checks` falling back to the unfiltered selection if `plan_merge` doesn't come back with one. `workflow_dispatch` and a pull request labelled `full-ci` skip this filter and build everything regardless. A build that still hits a chart or image download error (GitHub `5xx`) is tried up to 3 times. A change to only `docs/`, Markdown files or the license skips the checks and `portable` (decided by the `changes` job, from all of a pull request's changes), but still runs `lint` and gets a `ci-ok`.

A pull request (or a merge queue entry) also only runs the VM tests (and `installer-iso`) its files can affect, by the same `lib.testIndex` as [What a change affects](#what-a-change-affects) below: a catalog entry's own file runs only its VM tests, a platform service's module only its. A change too broad for `lib.testIndex` to place (the flake itself, `lib/`, `pins/`, the test labs, or any path no definition's sources mention) runs every VM test instead, the same as a push to `main`, `workflow_dispatch`, and a pull request labelled `full-ci` always do.

To run a single check, without the rest of CI: Actions, then *Run one check* (`.github/workflows/check.yml`), then *Run workflow* with the check's name (for example `vm-sso`). It streams the check's full build log into the job, and *rebuild* runs it again even when the binary cache already has a passing result. It's the quick way to iterate on one failing test.

nixlab's own updates come from Renovate (`renovate.yml`, with the same preset as your repo, plus the GitHub Actions pinned by digest): each is a pull request that CI tests. Its `update.yml` (Weekly updates) only runs by hand: it updates nixlab's inputs, the platform's image digests and the VM tests' images, the same way your repo's weekly update works. `fix.yml` runs `nix run .#fix` and pushes what changed, before the other checks, on Renovate's branches and on every pull request branch in this repo (never a fork's): nobody hand-edits a generated file or a placeholder hash, and `ci-ok` can't pass on a head whose generated files are stale (`cli-docs`, `catalog-docs`, `apps-docs`, `platform-services-docs`, `interfaces-docs`, `alerts-docs`, `options-doc` and `derived-snapshot` each diff the committed file against what generates it).

### Running the tests locally

```bash
git clone https://github.com/nixlab-sh/nixlab && cd nixlab
nix flake check                                            # everything (needs KVM for the VM tests)
nix build -L .#checks.x86_64-linux.features                # one check, with its log
nix build -L .#checks.x86_64-linux.vm-cluster              # one VM test
nix build .#checks.x86_64-linux.vm-cluster.driverInteractive && ./result/bin/nixos-test-driver   # a VM test, interactively
```

The VM tests need KVM (`/dev/kvm`) and a few GB of RAM each; running several at once on a small machine slows them down enough to time out.

To try a nixlab change against your real repo, point its input at your checkout:

```bash
cd myinfra && nix flake check --override-input nixlab path:/path/to/nixlab
```

### Where tests live

[`tests/default.nix`](https://github.com/nixlab-sh/nixlab/blob/main/tests/default.nix) only puts the checks together; the tests are in:

| File | What's in it | Add here |
|---|---|---|
| `tests/labs.nix` | the fake cluster (`baseVars`, `mkTestLab`), its **variants** and the setups the VM tests start from (`mkVmLab`, `vmNode`), plus helpers for reading a lab (`master`, `object`, `apps`, ...) | a test configuration: an entry in `variants` gets its `render-<name>` and `eval-<name>` checks for free |
| `tests/unit/<area>.nix` | every check that doesn't boot a VM, one file per area (`gateway.nix`, `edge.nix`, `monitoring.nix`, `backups.nix`, `nodes.nix`, `validation.nix`, `catalog.nix`, ...; `lib-<name>.nix` for each file of `lib/`), each check named after what it covers | assertions about a lab (`expect "name" [ (is condition "what it means") ]`), or a sandbox test; a new file in `tests/unit/` is picked up by itself |
| `tests/snapshots/derived/` | every test lab's derived values (`modules/vars/derived.nix`), checked by `derived-snapshot` | regenerated, not written: the check's failure prints the command; commit the diff when the change is meant |
| `tests/vm/default.nix` | the VM tests' registrations, each a `vm-<name>` check running `tests/vm/<name>.nix` (`callTest ./<name>.nix { }`) | a VM test |
| `tests/lib.nix` | tests as data (below), and `expect`/`is` | |

A test file is a function of the names it needs (`{ lib, labs, expect, is, ... }:`), taken from `labs.nix`, `lib.nix` and the flake, and returns its checks by name; a name defined twice is an error.

### What a change affects

`lib.testIndex` (built in `tests/generate/`, from `tests/index.nix` and each catalog entry) maps every definition (`catalog/<name>`, `platform/<name>`, ...) to its cheap checks, its VM tests, the source paths whose change affects it and the pins it owns; `lib.testCoverage` counts each definition's checks (`tests.skip` says why one has none), and `lib.testIndexUnmapped` lists the hand-written checks no definition claims (treated as affected by anything). Reading any of them forces no lab and no render.

`nix run .#check` reads it from the outside (nixlab's own repository only):

```bash
nix run .#check -- affected                 # against origin/main: the affected definitions, their checks
nix run .#check -- affected main --build    # ...and build their cheap checks, one at a time (never vm-*)
nix run .#check -- affected --json          # the same, as JSON
nix run .#check -- coverage                 # lib.testCoverage as a table (uncovered definitions first)
```

`affected [<base-ref>]` (default `origin/main`) diffs the working tree against `<base-ref>` and matches each changed file against a definition's `sources` (a source ending in `/` matches anything under it), and each changed pin (`pins/default.nix`, `pins/lock.json`) against what a definition owns. `coverage` exits non-zero if any definition has no checks and no `tests.skip` reason (not wired into CI yet).

`ci.yml`'s `changes` job uses the same `affected` (through `nix run .#check -- affected`) to narrow a pull request's VM matrix, and `lib.isFullRun` (`lib/tests/affected.nix`) to decide whether a change is too broad to narrow at all (see [CI](#ci) above).

### Writing a test

Tests are Nix data, compiled by [`tests/lib.nix`](https://github.com/nixlab-sh/nixlab/blob/main/tests/lib.nix). A test is a list of steps:

| Step | Meaning |
|---|---|
| `{ succeed = "cmd"; }` | the command must exit 0 |
| `{ fail = "cmd"; }` | the command must exit non-zero |
| `{ waitUntil = "cmd"; timeout = 300; }` | retry until it exits 0 |
| `{ waitForUnit = "k3s.service"; }` | wait for a systemd unit (VM tests only) |

Add `desc = "..."` to any step for a readable log line. A VM test, e.g. checking that an app comes up:

```nix
# tests/vm/my-test.nix
testLib.mkVmTest {
  name = "my-test";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";
  # The lab's node as a VM (labs.nix: memory, its /persist disk, preloaded images).
  node.imports = [ (vmNode lab "tmaster" { memory = 4096; }) ];
  subtests = [
    {
      name = "the app runs";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          waitUntil = "k3s kubectl -n myapp rollout status deploy/myapp --timeout=10s";
          timeout = 600;
        }
        {
          desc = "it answers";
          waitUntil = "curl -sf http://$(k3s kubectl -n myapp get svc myapp -o jsonpath='{.spec.clusterIP}')/ | grep -c ok >/dev/null";
        }
      ];
    }
  ];
  # Printed when a step fails, to see why.
  onFailure = [
    "k3s kubectl -n myapp get pods -o wide"
    "k3s kubectl -n myapp logs deploy/myapp --tail=50"
  ];
}
```

`mkSandboxTest` takes the same steps and runs them in the build sandbox instead (see `tests/unit/tools-sandbox.nix`). Most new checks don't need either: an assertion in the check of its area (e.g. `monitoring` in `tests/unit/monitoring.nix`) or in `validation` (`tests/unit/validation.nix`), `is condition "what it means"`, is usually enough.

Two things to know:

- **Never end a pipe in `grep -q` in a step.** The VM test driver uses `pipefail`; `grep -q` exits at the first match, the command writing into the pipe dies of SIGPIPE, and a successful match counts as a failure. Use `grep -c PATTERN >/dev/null`.
- **VM tests have no internet.** Each test preloads a group of images from `pins/lock.json` (`vmTests`: by digest, each digest's hash in `images`). `tests/vm/preloads.nix` says where each group's images come from: its test's lab, whose render's images are every image the cluster pulls (containers, init and ephemeral containers, the Prometheus operator's `spec.image`, and image references in a container's environment, args or command, such as Longhorn's `--engine-image`), only some apps' if the test applies no others, plus the test's own fixtures (`extraImages`). `nix run .#fix` writes them into the lock (Renovate runs it on every update), and the `vm-images-complete` check fails until it does. A new VM test that preloads images gets its group there. The tests preload images by tag and apply the renders without their digests.

### When a check fails

- Open the failing job in the Actions tab. VM tests print a `subtest:` line per subtest, so the last one shows where it stopped; their `onFailure` commands print logs and cluster state right after the failure.
- Reproduce it locally with `nix build -L .#checks.x86_64-linux.<check>`.
- A failing assertion in `features` or `validation` names the assertion that didn't hold.
