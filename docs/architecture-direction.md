# Architecture Direction

This page is for anyone curious where nixlab's internals are headed, and why. It's a direction, not a schedule, the same as [Roadmap](./roadmap.md): nothing here is promised for a release, and later steps can change as earlier ones land.

The short version: nixlab is moving every feature's NixOS, Kubernetes and settings aspects onto one top-level module evaluation, so a feature reads another's declared data directly instead of nixlab threading it through as an argument.

## One evaluation, not many stages

`lib/build/mk-nixlab.nix` builds a lab in stages: it loads `core` (`modules/core/default.nix`), then `names`, then `handover`, then wraps `core` a second time into `interfaces` (`modules/interfaces.nix`), and only then evaluates `vars.nix` against the typed options. Each stage's result is passed to the next as a plain argument.

That staging is why nixlab has two names for overlapping things. `nixlab.core` is loaded directly; `nixlab.interfaces` wraps it again, "only ever read for docs generation," because `lib/` can't reach into `modules/` itself (`tests/unit/repo.nix`'s `no-cross-imports` check) and needs `core` handed to it instead.

It's also why some code has to say it loads before nixlab exists:

- Authelia's contract (`modules/core/sso/providers/authelia/contract.nix`) takes a `net` argument for its forward-auth URL instead of reading `nixlab.net`, because, in its own comment, "this file loads before nixlab is built ..., so it can't reach lib/ itself."
- `catalog/nextcloud.nix` and `catalog/immich.nix` are the only two files `tests/unit/repo.nix`'s `no-hand-built-service-urls` check allows to hand-assemble a `svc.cluster.local` address, because a catalog entry is "pure data, evaluated before nixlab exists."

Neither case is really about DNS addresses. Both are about argument threading: a feature can only reach another feature's data once something has already built the argument that carries it, and passed it down far enough. One `lib.evalModules` evaluation (flake-parts is optional at the edge; the module system works directly too) removes the staging: every feature's declared data sits in the same option tree, and a feature reads another's directly. There's no "before nixlab exists" to write a comment about, and no second `nixlab.interfaces` next to `nixlab.core`.

## One folder per feature, auto-imported

Some features already live as one folder: `modules/core/dns/providers/<provider>/{contract,native,kubernetes}.nix`. DNS, GitOps and network-stack choices already read their folder with `builtins.readDir` instead of a hand-kept list (`modules/core/dns/default.nix`'s `providers`, `modules/k8s/backends/{gitops,network}/`). Step B generalized the same `readDir` pattern into a small shared helper, `lib.modulesIn` (a folder's modules, flatly, lexically sorted, `_`-prefixed names skipped): `modules/nixos/base/node.nix`'s native-runtime features (`native/`) and `modules/k8s/nixidy.nix`'s platform services and built-in apps (`platform/core/`, `apps/`) are no longer a hand-kept list either — a file dropped in the folder is imported by itself.

The direction generalizes that: one folder per feature, every file in it imported automatically, and each file declares which system it contributes to — NixOS, nixidy/Kubernetes, or settings/contracts — as a deferred module, instead of nixlab's own code importing it by name.

## Contracts as typed options; choices derived

Already true for the choices nixlab offers today: `dns.provider`, `sso.provider`, `gitops.engine` and `network.stack` are all `types.enum`s computed from a folder (`modules/vars/options.nix` reads `lib.attrNames nixlab.interfaces.modules.core-dns.providers`, and similarly for the others), not typed by hand. A provider's contract — Authelia's `capabilities = { native = true; mfa = true; passkeys = true; adminUi = false; }` — is a plain attrset a module loads, not an option the module system itself tracks.

The direction makes that typed: a contract is a top-level option, a provider registers its capabilities against it, and every enum or docs table that reads "what providers exist" reads the module system's own merged data, instead of a second loader (`modules/interfaces.nix`) built on the side to compute it.

## No order-sensitive list options

NixOS' module system merges most list options by concatenating them in import order: two modules appending to the same list end up with both values, in whichever order their imports happened to run. That's invisible as long as nothing reads the order — but a restructure that only moves files around, like replacing a hand-kept import list with `builtins.readDir`, can change that order without changing a single value. If anything downstream is order-sensitive, the restructure isn't the "pure move" it looks like. `tools/ci/drv-proof.sh` exists because of exactly this trap: it evaluates every check's derivation path before and after a refactor and fails if any of them differ, which is how a restructure — like the provider-folder moves above — can be shown to change nothing deployed, instead of just assumed.

The direction replaces order-sensitive list options with attribute sets keyed by name, with an explicit priority field wherever order genuinely matters. A feature's place in the merge then depends on its own declared priority, not on which folder `readDir` happened to visit first.

## Docs, tests, the Apps page and pins from the same declarations

Already true in several places: `docs/interfaces.md` is generated from each interface's own `docs` field (`modules/core/_page.nix`); `docs/apps/` from the catalog entries themselves (`catalog/_apps-page.nix`); `docs/credits.md` from `flake.lock`, `pins/default.nix` and the catalog's `meta.homepage` (`lib/build/credits-page.nix`); and CI already runs only the VM tests a changed file's own declared sources can affect (`lib.testIndex`, `lib/tests/affected.nix`).

The direction generalizes the pattern. Once a feature declares its own data once, in one evaluation, its docs, its tests, its entry on the Apps page and its pins all read that same declaration, instead of each generator reaching into a different set of files to reconstruct it.

## DNS: the pilot

Step D picked DNS to try the shape above on, and the folder was already most of the way there: `modules/core/dns/providers/<provider>/{contract,native,kubernetes}.nix`, read with `builtins.readDir`, not a hand-kept list (above). What was still scattered: `modules/nixos/base/node.nix` and `modules/k8s/nixidy.nix` each re-derived their own copy of "every provider with a `native.nix`/`kubernetes.nix`" (the same `readDir` + `lib.optional (pathExists ...)` written out twice), and the settings themselves (`pihole.enable`, `pihole.node`, `dns.provider`, `dns.dnssec`, `piholeIp`) were split between two sections of `modules/vars/options.nix` — one named `pihole`, after the default provider, not the feature.

The concrete shape, for step E to copy:

- **The folder computes its own import lists.** `modules/core/dns/default.nix` now exposes `nixosModules` and `kubernetesModules` (every provider's `native.nix`/`kubernetes.nix`, in `providers/`'s own lexical order) next to `providers`, `implementations` and `for`/`of`. `node.nix` imports `(import ../../core/dns { inherit lib; }).nixosModules` directly (like `modules/apps/catalog.nix`, it can't go through the `nixlab` argument inside `imports`: see its own comment); `nixidy.nix` imports `nixlab.core.dns.kubernetesModules`, since its `imports` already reads `nixlab.modulesIn` the same way. Neither file keeps a provider listing of its own any more.
- **The folder declares its own settings.** `modules/core/dns/options.nix` is a new file: one `options.dns = mkOption { type = types.submodule { ... }; ... }`, the same submodule-per-section shape every other setting in `options.nix` uses, with `enable`, `node`, `provider`, `dnssec` and `address`. `modules/vars/options.nix` adds one line, `imports = [ ../core/dns/options.nix ];`, and declares none of `dns`'s own settings itself — `lib.evalModules` merges the nested import exactly as if it were written inline, so every other caller of `modules/vars/options.nix` (the docs generator, the cheap settings checks, `nixlab new`) needs no change to pick it up. A feature's `vars.nix` settings live in its own folder; the shared `options.nix` only points at it.
- **The rename that came with it.** `pihole.enable` → `dns.enable`, `pihole.node` → `dns.node`, `piholeIp` → `dns.address`, folded into the one `dns` section next to `dns.provider` and `dns.dnssec` (previously split into a `pihole` section and a `dns` section — the aspect's own name, not its default provider's). Breaking, with no migration (no user labs yet): `.changes/unreleased/dns-aspect.yaml`. `nginxIp` and `wireguardIp` keep their names for now (a later release).
- **Self-containment, checked.** `tests/unit/docs.nix`'s `core-dns-options-self-contained` evaluates the typed settings and asserts `dns`'s settings are exactly those five, from one declaration — nothing elsewhere in `modules/vars/` adds to or duplicates them.
- **Before/after, adding a provider.** Before: a new folder in `providers/`, plus (if it needed a new generic setting) an edit to `modules/vars/options.nix`; `node.nix` and `nixidy.nix` already picked up `native.nix`/`kubernetes.nix` by themselves. After: the same, since that part was already derived — what changed is that `node.nix`, `nixidy.nix` and `options.nix` now each have one line pointing at the folder instead of their own copy of the listing logic, so a *second* feature doing the same thing (step E) doesn't add a third copy.

What this pilot didn't reach: `dns.provider`'s enum, and the one check that refuses another provider's `overrides.<app>`, still read `nixlab.interfaces.modules.core-dns.providers` (the second loader from "One evaluation, not many stages" above), not `nixlab.core.dns.providers` directly — `modules/vars`'s own evaluation wasn't given `nixlab.core` the way the NixOS and nixidy evaluations are, and widening that was a bigger change than one feature's pilot should carry on its own. Closed below, once GitOps and the network stacks needed the identical fix.

## Step E, converted so far

- **SSO** (`modules/core/sso/`, providers `dex` and `authelia`): `modules/core/sso/default.nix` now exposes `nixosModules` (Authelia's `native.nix`; Dex has none — `capabilities.native = false`), the same shape as DNS's, and `modules/nixos/base/node.nix` imports it in one line instead of re-deriving the `providers/` listing itself. `modules/core/sso/options.nix` declares `sso.enable`, `sso.provider` and `sso.clients` (no rename: `sso.*` already named the aspect, not a provider), and `modules/vars/options.nix` points at it with one line in its `imports`, next to DNS's. `tests/unit/docs.nix`'s `core-sso-options-self-contained` checks it the same way `core-dns-options-self-contained` does.

  No `kubernetesModules`: unlike every DNS provider's `kubernetes.nix`, SSO's aren't all the same shape. Authelia's is a self-gated nixidy module like DNS's, but reached through its contract field alone (`modules/k8s/platform/core/sso.nix`'s `provider.kubernetesModule`, the *selected* provider's, not every provider's at once — standalone providers are already picked up generically, nothing to collapse there). Dex's `kubernetesModule` isn't a nixidy module at all: it's a plain function with its own arguments (`vars`, `vpn`, `clients`, `dexSecrets`, `images`), called directly by its one consumer (`modules/k8s/platform/vpn/`). `nixidy.nix` already had no SSO listing of its own to replace.

  The gap DNS left open was still open here too, unwidened at the time: `sso.provider`'s enum (`modules/core/sso/options.nix`) and the checks in `modules/vars/derived/assertions.nix` and `modules/vars/derived/platform.nix` still read `nixlab.interfaces.modules.core-sso.providers`, not `nixlab.core.sso.providers` — giving `modules/vars`'s own evaluation `nixlab.core` touches `lib/build/mk-nixlab.nix` and every test that builds its own `nixlab` (`tests/unit/docs.nix`, `tests/unit/apps-settings.nix`, `tests/unit/handover.nix`, `tests/labs/settings.nix`, `tests/unit/scaffold.nix`), a wider change than this slice on its own carried, so it waited for `nixlab.interfaces`'s own collapse — done below, once GitOps and the network stacks needed it too.

- **GitOps and the network stacks** (`modules/k8s/backends/gitops/`, engines `argocd` and `flux`; `modules/k8s/backends/network/`, stacks `flannel` and `cilium`): the same shape as DNS, moved into `modules/k8s/backends/` rather than `modules/core/`, since (`docs/architecture.md`, "Core services behind one interface") these are Kubernetes backends, not core services — no native runtime to give a `nixosModules`. `modules/k8s/backends/gitops/default.nix` and `.../network/default.nix` now each expose `kubernetesModules` (every engine's `app.nix`, every stack's `<stack>-app.nix`, lexically sorted), and `modules/k8s/nixidy.nix` imports each in one line (`gitops.kubernetesModules`, `nixlab.core.network.kubernetesModules`) instead of re-deriving the two listings it used to keep by hand. `modules/k8s/backends/gitops/options.nix` declares `gitops.enable`, `gitops.engine` and `gitops.ui`; `modules/k8s/backends/network/options.nix` declares `network.stack` (no rename: both names already named the aspect, not an engine or a stack); `modules/vars/options.nix` points at each with one line in its `imports`, next to DNS's and SSO's. `tests/unit/docs.nix`'s `gitops-options-self-contained` and `network-options-self-contained` check them the same way `core-dns-options-self-contained` does.

  Closing the enum gap both DNS and SSO left open: `modules/core/default.nix` (`nixlab.core`) now also carries `gitops` and `network` — not core services either, but the one place every aspect's enum and cross-aspect check reads its implementations from, so `dns.provider`, `sso.provider`, `gitops.engine` and `network.stack`'s enums, and the checks in `modules/vars/derived/assertions.nix` and `modules/vars/derived/platform.nix`, all read `nixlab.core.<aspect>` directly now, never `nixlab.interfaces.modules.<key>`. `lib/build/mk-nixlab.nix`'s `varsEval` gives `modules/vars`'s own evaluation `nixlab.core`, the same object the NixOS and nixidy evaluations already had; every test that builds its own `nixlab` for a vars evaluation (`tests/unit/docs.nix`, `tests/unit/apps-settings.nix`, `tests/unit/handover.nix`, `tests/labs/settings.nix`, `tests/unit/scaffold.nix`, and `flake.nix`'s `mkTools`) does the same. `nixlab.interfaces` is still built, and still the only thing read for docs generation (`docs/interfaces.md`) and the few tools that print a provider's title (`tools/nodes/remove-node.nix`, `tools/ops/status.nix`) — it isn't gone, just no longer where an enum or a cross-aspect check looks.

## The public interface stays stable

nixlab isn't one person's lab. It's a library many repos' `flake.nix` depends on (`nixlab.lib.mkFlake`, `nixlab.lib.mkNixlab`), evaluated across several module systems at once: NixOS, nixidy's Kubernetes render, the Colmena hive, and `vars.nix`'s own typed settings. None of the above changes what a lab's repo sees. `vars.nix`'s options, the catalog entry format (`catalog/<name>.nix`) and the contracts a provider or engine implements stay exactly as they are. The move is internal: the same declarations in one evaluation, not a new interface to learn.

## Steps

Each step is independently useful, and proven with `drv-proof` before it merges: nothing deploys differently until a step's own pull requests land.

| Step | What | Status |
|---|---|---|
| A | This page: the direction, and credit, written down | Done |
| B | Derive the remaining hand-kept import lists — `modules/nixos/base/node.nix`'s 6 and `modules/k8s/nixidy.nix`'s 22 — from their feature folders, the way DNS providers already are | Done |
| C | Replace order-sensitive list options with keyed attribute sets and explicit priorities | Planned |
| D | Pilot one top-level evaluation on DNS: one folder contributing its contract, NixOS and nixidy modules through deferred modules, with no argument threading | Done |
| E | Roll the same evaluation out feature by feature, proving each with `drv-proof`, with the public interface unchanged throughout | In progress (SSO, GitOps and the network stacks converted; the enum gap DNS and SSO left open is closed) |

## What this draws on

This direction is the [dendritic pattern](https://github.com/mightyiam/dendritic), by GitHub user [@mightyiam](https://github.com/mightyiam): every file but the entry point is a module of one top-level evaluation. It emerged in their own multi-host NixOS, home-manager and nix-darwin configuration, [mightyiam/infra](https://github.com/mightyiam/infra). Auto-importing every file into that evaluation (see "One folder per feature" above) is the pattern's own suggested library, [import-tree](https://github.com/vic/import-tree), by [@vic](https://github.com/vic).

nixlab takes the central idea — one evaluation, every file a module, features reading each other's declared data instead of nixlab threading arguments between them — and the auto-import approach for files within it. It differs in what it's built for: a personal infra repo evaluates one person's own hosts, and nothing outside it depends on its shape. nixlab is a product: several module systems (NixOS, nixidy's Kubernetes render, `vars.nix`'s typed settings), behind a public interface other repos depend on and that this page commits to keeping stable (see "The public interface stays stable" above). Steps B-E are about reaching the pattern's idea inside those constraints, not adopting it unchanged.
