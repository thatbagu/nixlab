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

## The public interface stays stable

nixlab isn't one person's lab. It's a library many repos' `flake.nix` depends on (`nixlab.lib.mkFlake`, `nixlab.lib.mkNixlab`), evaluated across several module systems at once: NixOS, nixidy's Kubernetes render, the Colmena hive, and `vars.nix`'s own typed settings. None of the above changes what a lab's repo sees. `vars.nix`'s options, the catalog entry format (`catalog/<name>.nix`) and the contracts a provider or engine implements stay exactly as they are. The move is internal: the same declarations in one evaluation, not a new interface to learn.

## Steps

Each step is independently useful, and proven with `drv-proof` before it merges: nothing deploys differently until a step's own pull requests land.

| Step | What | Status |
|---|---|---|
| A | This page: the direction, and credit, written down | Done |
| B | Derive the remaining hand-kept import lists — `modules/nixos/base/node.nix`'s 6 and `modules/k8s/nixidy.nix`'s 22 — from their feature folders, the way DNS providers already are | Done |
| C | Replace order-sensitive list options with keyed attribute sets and explicit priorities | Planned |
| D | Pilot one top-level evaluation on DNS: one folder contributing its contract, NixOS and nixidy modules through deferred modules, with no argument threading | Planned |
| E | Roll the same evaluation out feature by feature, proving each with `drv-proof`, with the public interface unchanged throughout | Planned |

## What this draws on

This direction is the [dendritic pattern](https://github.com/mightyiam/dendritic), by GitHub user [@mightyiam](https://github.com/mightyiam): every file but the entry point is a module of one top-level evaluation. It emerged in their own multi-host NixOS, home-manager and nix-darwin configuration, [mightyiam/infra](https://github.com/mightyiam/infra). Auto-importing every file into that evaluation (see "One folder per feature" above) is the pattern's own suggested library, [import-tree](https://github.com/vic/import-tree), by [@vic](https://github.com/vic).

nixlab takes the central idea — one evaluation, every file a module, features reading each other's declared data instead of nixlab threading arguments between them — and the auto-import approach for files within it. It differs in what it's built for: a personal infra repo evaluates one person's own hosts, and nothing outside it depends on its shape. nixlab is a product: several module systems (NixOS, nixidy's Kubernetes render, `vars.nix`'s typed settings), behind a public interface other repos depend on and that this page commits to keeping stable (see "The public interface stays stable" above). Steps B-E are about reaching the pattern's idea inside those constraints, not adopting it unchanged.
