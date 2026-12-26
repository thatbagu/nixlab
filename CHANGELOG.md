# Changelog

Every nixlab release, newest first. Each one ends with **Upgrading**: what to do, if anything. How versions work: [nixlab's own versions](https://nixlab.sh/docs/updates.html#nixlabs-own-versions).

Releases before 0.31.1 were numbered 1.x; they were renumbered to 0.x on the same commits.

## v0.41.0: Fresh nixpkgs, import data and native sign-on

*Released 2026-12-26.*

### Upgrading
- **nixlab moved to the nixlab-sh organization: github.com/nixlab-sh/nixlab.**
Old github.com/thatbagu/nixlab URLs, clones and flake inputs redirect, so
nothing breaks; new labs' template, the quick start, the Renovate preset
(`local>nixlab-sh/nixlab//renovate/default.json5`) and the docs use the
new path. Optionally update your lab's `flake.nix` input to
`github:nixlab-sh/nixlab/<version>` and its `renovate.json5` preset; the
binary cache (thatbagu0nixlab.cachix.org) keeps its name.
- **nixpkgs moved forward seven months** (2026-05 to nixos-unstable,
systemd 260.1 to 262.2, k3s 1.35.4+k3s1 to 1.36.7+k3s1, Forgejo 15.0.1
to 17.0.5, Vaultwarden 1.36.0 to 1.38.0), following every renamed,
removed and changed-default option nixpkgs carried along (`journald`'s
`extraConfig`, Nextcloud's admin account, Avahi's `publish` options,
and nixpkgs dropping `minio`/`minio-client` outright, which only this
repo's own tests and `nix run .#try` used). Technitium DNS Server's
image moves along with it too (PR #554, folded in here): native and
the image both now run 15.6.2, so `dns.provider = "technitium"` stays
the same version either way `kubernetes.enable` is set.

### New
- **`nixlab import data <app> <source>`** (PLAN.md Phase M2): brings an
app's existing data in, reading only the catalog's import contract
(`lib/catalog/import.nix`, previous release): no app is ever special-
cased outside `catalog/*.nix`. `<source>`: a folder (local, or
`user@host:/path` over SSH), a Docker named volume
(`docker:<volume>[@host]`), an archive (`.tar`, `.tar.gz`, `.tar.zst`,
`.zip`) or a restic snapshot (`--restic-repo`/`--restic-snapshot`).
`--image <name>` says which of the entry's recognized images it's laid
out like (default: its own pinned image, or, with more than one,
whichever one's paths are the only ones found there). Its declared
volumes are copied in wherever the app runs now - natively (stopped,
each volume replaced and given back its owner, then started) or on
Kubernetes (scaled to 0, each claim filled through a short-lived helper
pod, then scaled back up) - respecting the entry's `after` hook; a
database goes through the entry's existing load path (`--db-dump
<file>`; refused clearly when the entry has none). Compares the
source's version against nixlab's pinned one when the contract's
`versionCommand` can read it: warns on a downgrade, refuses a major one
unless `--force`. Dry run by default (prints each volume's source,
target, size and owner, and the database and after steps); `--apply`
does it. `docs/importing-data.md` is now this command's guide, with the
manual copy kept as a fallback.
- **Every catalog entry has an import section** (`import`, mostly derived:
docs/catalog-entries-writing.md, "The import section"): the images
nixlab recognizes (its own pin, then an entry's declared `alternatives`,
e.g. linuxserver.io's or hotio's, researched per app), where each one's
data maps onto the entry's own `volumes`, its database (a plain file,
`"sqlite"`, or a server needing its existing load path, `"postgres"`)
and an optional `after` step, run once imported data is in place (same
shape as a handover hook). The contract requires it of every entry,
whichever tier (`lib/catalog/import.nix`'s `importErrors`), and generates
each app's own "Moving your data in" section on its page
(`catalog/_apps-page.nix`); `docs/importing-data.md` links to it.
Forgejo, Jellyfin, Nextcloud, Signal Proxy, Telegram Proxy, Uptime Kuma,
Vaultwarden, Immich, Home Assistant, Navidrome and Audiobookshelf all
have one now. A generated VM test (`tests/generate/catalog-import.nix`)
lays a fixture out at a recognized image's own path, imports it into the
entry's own volume, and starts the app on it: run for two entries so far
(Vaultwarden, with a database; Navidrome, without) - the rest are a
follow-up. No importer CLI yet (`nixlab import data`, planned next): only
the contract, its checks, its docs and its test.
- **Catalog apps' single sign-on works natively, with Authelia**
(`sso.provider = "authelia"`, PLAN 2g.A1): a provider whose
`capabilities.native` is true accepts a native catalog app's OIDC
client, registered and wired the same way as on Kubernetes
(`app.sso = { issuer; clientId; secretFile; caFile; }`), its secret
delivered through the same `secrets/k8s/` sops file, never the Nix
store. Dex (Kubernetes only) still refuses a native app's
`apps.<name>.sso = true`, now naming itself in the message instead of
being hardcoded there.

### Breaking
- **The VPN and monitoring are nixlab's next features on one top-level
evaluation** (the architecture rewrite's step E,
docs/architecture-direction.md, copying DNS's pilot): their folders
(`modules/core/vpn/`, `modules/core/monitoring/`) now contribute their
native NixOS module - WireGuard (moved in from
`modules/nixos/native/vpn/` to `modules/core/vpn/wireguard/`) and
Prometheus/Alertmanager/node-exporter (moved in from
`modules/nixos/native/monitoring/` to
`modules/core/monitoring/prometheus/`) - and `vars.nix`'s own settings,
from one place. Along with it, a clean rename (no migration: no user
labs yet):
  - **`wireguardIp` is now `vpn.address`.**
`vpn.node`, `vpn.subnet`, `vpn.groups`, `wireguardUsers` and every
`monitoring.*` setting keep their names. No rendered manifest or NixOS
system changes: only the setting's name and where the native modules'
code lives.
- **Storage's settings are named by what they do, not by their only
backend** (`modules/core/storage/options.nix`, the rename
`longhorn.*` was left waiting for: docs/architecture-direction.md,
"DNS: the pilot"). A clean rename, no migration (no user labs yet):
  - **`longhorn.enable` is now `storage.enable`.**
  - **`longhorn.autoUpdate` is now `storage.longhorn.autoUpdate`** and
    **`longhorn.ui` is now `storage.longhorn.ui`** (and its
  `storage.longhorn.ui.*` settings): both are genuinely Longhorn's own
  (its gated chart updates, its own web UI), so they stay under
  `storage.longhorn.*`. Longhorn itself, the Kubernetes component, is
  still called Longhorn everywhere else.

### Docs
- **The Apps page lists the app catalog first, then the built-in parts, and
every built-in card has a real, copyable vars.nix line** (e.g.
`dns.provider = "pihole";`, `storage.enable = true;`) like the apps',
with its alternatives or condition underneath, instead of a sentence with
code in it. **The docs menu's "Moving to nixlab" part lists its guides
directly** (an Overview page plus one entry per guide), not as a second
"Moving to nixlab" level inside it.
- **The landing page's `vars.nix` example gains a third popular app
(Immich) and single sign-on** (`sso.provider = "authelia";`), each with a
short comment a Docker user gets at a glance. A new unit test
(`tests/unit/landing-example.nix`) extracts the example straight from
`docs/site/index.html` and types it through nixlab's real settings
evaluation, so a renamed, misspelled or refused setting fails CI instead
of only a visitor's first run.

### Under the hood
- **The changelog-fragment check skips Renovate's and the Release workflow's
pull requests:** a dependency bump carries no fragment of its own, and a
release pull request batches the fragments away, so the check failed on
every one of them.
- **`nixlab import data`'s two untested paths now have end-to-end VM
coverage** (`tests/vm/catalog-import-cli-db.nix`, `tests/vm/catalog-
import-cli-kubernetes.nix`, the real CLI driven through the same SSH-
loopback stub as `tests/vm/catalog-import-cli.nix`): a database app
natively, through its entry's own handover load path (Nextcloud, via
`--db-dump`: a user made through its own `occ`, only in the fixture's
dump, signs in again once imported - the only catalog entry with a
database load path today), and a file-only app on Kubernetes (scaled to
0, a helper pod clears and fills its claim, scaled back up). The
Kubernetes apply's own helper pod image is now also `NIXLAB_IMPORT_
HELPER_IMAGE`-overridable, for a VM test with no internet to pull it by
digest.
- **A pin-only pull request (a Renovate chart or release bump) now runs only
the VM tests that use that pin, not the whole matrix.** `pins/` stopped
being an unconditionally global source for `.github/workflows/ci.yml`'s
narrowing (`lib/tests/affected.nix`'s `isFullRun`): a change confined to
`pins/default.nix` and `pins/lock.json` is placed by the pin names
`pins/lock.json`'s own diff names (cheap: no extra `nix eval`), the same
way `lib.testIndex`'s own `pins` field already let `nix run .#check --
affected` place it. An image-only bump (`pins/lock.json` keys those by
digest, not by name) or any other pin that isn't every one a definition
already owns still runs everything, the same safe default as before.
- **A pull request's changie fragment no longer runs the whole VM suite:**
`.changes/` counts as non-code, like `docs/`, both for skipping the VM
tests on a docs-only pull request and for narrowing them on a code one.
Since changie landed, every pull request's fragment (in no test's sources)
had made CI run all ~75 VM jobs, even for a two-file website change.
- **Backups and storage move onto one top-level evaluation** (the
architecture rewrite's step E, docs/architecture-direction.md): their
settings now live in their own folders, `modules/core/backups/options.nix`
(`backups.*`) and `modules/core/storage/options.nix` (`longhorn.*`),
imported by `modules/vars/options.nix` with one line each instead of
being declared there directly. No rename, and no rendered manifest or
NixOS system changes: only where the settings' declarations live.
- **The catalog import contract's generated VM test now runs for every
entry with data to import** (`tests/generate/catalog-import.nix`,
`tests/vm/`): Forgejo, Jellyfin, Uptime Kuma, Audiobookshelf, Home
Assistant, Nextcloud and Immich join Vaultwarden's and Navidrome's
(`catalog-import-contract.yaml`'s follow-up, PLAN.md Phase M1b). Each
lays a fixture out at its own recognized image's path, imports it into
its native volume, and starts the app on it: for Nextcloud and Immich,
their files only (their PostgreSQL stays in a volume of its own, carried
its own way, `meta.dbRestore`). Signal Proxy and Telegram Proxy have no
volumes at all, so neither gets one. The generator now also sizes its
VM's memory and cores from an entry's own `tests.resources` (the same
convention `tests/generate/catalog.nix`'s own bucketing reads), instead
of a flat default, so Nextcloud's, Immich's and Home Assistant's own
heavier VM comes up without widening a timeout.

### Fixes
- **`nixlab import data --db-dump` copied the dump under its own given
file name, not the name its load path actually reads** (`nixlab-
import-cli-db`'s new end-to-end coverage): an app's entry declares a
dumps directory (`meta.dbRestore.dumps`), but its restore unit always
loads one exact file in it (Nextcloud's `nextcloud-restore`, for
example, only ever reads `nextcloud.dump`); a `--db-dump` whose own
file wasn't named that landed next to it, unseen, so only the `restore`
request file was touched and nothing loaded. Every entry with a
database load path now also declares `meta.dbRestore.dumpFile` (the
exact name, required by `importErrors`), and the CLI copies the dump
there, natively and on Kubernetes, instead of keeping the source file's
own name.
- **`nixlab import data --apply` never ran an entry's `after` hook**
(`nixlab-import-cli-db`'s new end-to-end coverage): it was parsed from
the contract and shown in the dry run, but nothing ever invoked it once
the app was back up, so Nextcloud's own `occ maintenance:mode --off &&
... files:scan --all && ...` (docs/importing-data.md: "the entry's own
`after` step... runs once it's back up") silently never ran. It's now
run, best-effort, after the app comes back up, natively and on
Kubernetes (through its own pod).
- **Jellyfin's import mapping for LinuxServer's and hotio's images was
wrong** (`catalog/jellyfin.nix`): both set `JELLYFIN_DATA_DIR` one level
deeper than their own `/config`, at `/config/data` (their transcoding
cache at `/config/cache`), not `/config` itself the way the official
image does - importing from either would have landed Jellyfin's own
library and user database nowhere it looks, starting fresh instead of
with the real data. Caught researching every alternative image's own
layout for the import contract's generated VM test
(`tests/generate/catalog-import.nix`), before any release shipped it.

## v0.40.0: Try it in a VM, catalog tiers and moving guides

*Released 2026-12-25.*

### New
- **Signed release artifacts: every release's `nixlab.sh` and installer
images (`nixlab-installer-<system>.iso`) carry a GitHub build provenance
attestation**, proving they were built by this repository's own Release
workflow from the tagged commit. Verify a download with
`sha256sum -c nixlab.sh.sha256` and
`gh attestation verify nixlab.sh -R thatbagu/nixlab` (docs/getting-started.md,
Verifying the download).
- **Audiobookshelf in the catalog** (`apps.audiobookshelf.enable = true`): your
audiobook and podcast server, natively (nixpkgs' module) or on Kubernetes
(its official image directly: no maintained Helm chart exists). Its root
account is made at its first start; with single sign-on, its own OpenID
Connect login is wired up through its auth settings API.
- **Every catalog entry now has a tier, `meta.tier`: "popular" (full runtime
switching - native and Kubernetes, carrying its data, parity) or "standard"
(one recommended form, no switching required).** Today's apps with full
switching already (Forgejo, Jellyfin, Nextcloud, Uptime Kuma, Vaultwarden,
Immich, Home Assistant, Navidrome, Audiobookshelf) are popular; the two
platform-routed proxies (Signal Proxy, Telegram Proxy, one form each) are
standard. The checks each tier needs are derived from the entry's own data,
not a list of app names, so a new entry can't call itself popular without
earning it. Your own entries (`extraCatalog`) default to "standard", and so
does `nix run .#new`'s scaffold; promoting one to popular is a maintainer's
call once it meets the checks and there's demand for it
(docs/catalog-entries.md, "Catalog tiers"). The Apps page gets a Tier
facet, and both the catalog page and each app's own page show it.
- **`sh nixlab.sh try`: a whole lab, no hardware, no GitHub, no disk wipe.**
Boots a preset demo lab as a local VM (`vars.nix`: profile `single`,
Kubernetes on, a couple of catalog apps, a throwaway age key and fixture
secrets), with GitOps reading a local git repository served to it
instead of GitHub and per-app backups to a local S3, based on
`nix run .#vm` and the VM test labs. Checks for KVM first (Linux) or
[nested virtualization](https://lima-vm.io) (macOS, inside `nixlab.sh`'s
own Lima VM: macOS 15+ on an Apple M3 or newer chip), and says plainly
when neither is there (a downloadable demo image for that case is
planned, not out yet). Then runs a small tour (`tools/try/tour.py`,
chapters as data, resumable): chapter 1, one line adds an app (edit
`vars.nix`, push, HTTPS a minute later), and chapter 3, the runtime
switch, with data (move an app between Kubernetes and native, its data
carried along, waiting for the same handover signal a real lab would) --
every command the tour shows is the one a real lab uses. A VM test
(`tests/vm/try-demo.nix`) runs the same tour, scripted, through both
chapters in CI. Docs: [Try it](docs/getting-started.md#try-it), linked
from the top of Getting Started.
- **`sh nixlab.sh try`'s tour gets chapter 4, "restore from a backup", and
chapter 5, "typed config catches a typo".** Chapter 4 writes something to
Vaultwarden (native by chapter 3), backs it up with its own per-app
backup unit, deletes the data, and restores it -- the same backup and
restore a real lab's `nixlab backup`/`nixlab restore` trigger. Chapter 5
needs no VM state: a misspelled app name's real error (the same one
`nix flake check` -- what CI runs before a push can reach the machine --
throws, naming the closest match) is caught, and corrected, before
anything builds. Both run scripted in CI (`tests/vm/try-demo.nix`), in
order after chapters 1-3. Docs: [Try it](docs/getting-started.md#try-it)
and the [website](docs/site/index.html) now list all five chapters.
- **`sh nixlab.sh try`'s tour gets chapter 2, "nothing drifts".** Delete
Vaultwarden's Deployment and `/etc/hostname` by hand, without touching
`vars.nix`: Argo CD's self-heal puts the Deployment back on its own, and a
real reboot proves the machine rebuilds `/etc` from the declared config too
-- the app's data, on its volume, kept throughout. Runs between chapters 1
and 3 (the fastest order: only this chapter needs a real reboot), scripted
the same way in CI (`tests/vm/try-demo.nix`). The demo's domain is now
`nixlab.test`, not `nixlab.try` (RFC 6761 reserves `.test` for exactly
this), derived from `demo/vars.nix` everywhere else. Docs: [Try it](
docs/getting-started.md#try-it) now lists all three chapters as ready, and
the [website](docs/site/index.html) leads with `sh nixlab.sh try` next to
Quick start.

### Breaking
- **DNS is nixlab's first feature on one top-level evaluation** (the
architecture rewrite's step D, docs/architecture-direction.md): its
folder (`modules/core/dns/`) now contributes everything DNS needs - the
NixOS modules, the nixidy modules, `vars.nix`'s own settings and its
records - from one place, instead of each evaluation re-deriving its own
list of DNS providers. Along with it, a clean rename (no migration: no
user labs yet):
  - **`pihole.enable` is now `dns.enable`.**
  - **`pihole.node` is now `dns.node`.**
  - **`piholeIp` is now `dns.address`.**
`dns.provider` and `dns.dnssec` keep their names; the Pi-hole, Blocky,
AdGuard Home and Technitium providers themselves are unchanged.
`wireguardIp` keeps its name (a later release moves it; `nginxIp` moves
in this release, below). No rendered manifest or NixOS system changes: only the settings'
names and where DNS's own code lives.
- **The gateway is nixlab's second feature on one top-level evaluation**
(the architecture rewrite's step E, docs/architecture-direction.md,
copying DNS's pilot): its folder (`modules/core/gateway/`) now
contributes everything the gateway needs - the native Caddy gateway
(moved in from `modules/nixos/native/gateway/`), `vars.nix`'s own
settings and its Traefik/Cilium providers - from one place. Along with
it, a clean rename (no migration: no user labs yet):
  - **`nginxIp` is now `gateway.address`.**
  - **`ingress.implementation` is now `gateway.implementation`.**
`gateway.node` and `ingress.enable` keep their names; `lanGatewayIp` and
Traefik and Cilium themselves are unchanged. No rendered manifest or
NixOS system changes: only the settings' names and where the native
gateway's code lives.

### Docs
- **A step-by-step guide for moving from Docker Compose** (`docs/coming-from-docker-compose.md`):
taking stock of your services, mapping each to the catalog or `nixlab.composeApp`,
moving secrets and data, and a worked example, linked from
[Moving to nixlab](https://nixlab.sh/docs/moving-to-nixlab.html).
- **Glossary: nixidy, comin, Colmena, rendered branch, pod, Deployment and
namespace**, linked at their first use in `docs/architecture.md` and
`docs/how-it-works.md`. **Historical per-version upgrade steps move to
their own page** (`docs/upgrade-notes.md`, newest first); `docs/updates-basics.md`
stays the calm overview and links it. **The About page and the landing
page invite you to join Discussions and the Showcase**, in an "everything
starts somewhere" spirit, alongside the honest one-maintainer note.
- **The landing page leads with the essentials:** the slogan, one line, the
config and two buttons (Get started, Try it in a VM), then the cards;
the two ways to run are two cards instead of a paragraph, and Try it /
Quick start are a command and a line each. **About's facts line up:**
six boxed status tiles of equal height, then the generated numbers
(latest release, last commit, releases, contributors) as one row.
- **Step-by-step guides for moving from app platforms, Kubernetes and Synology**
(`docs/coming-from-app-platforms.md` for CasaOS, Umbrel, YunoHost and
Runtipi; `docs/coming-from-kubernetes.md` for k3s/Kubernetes with Helm,
Flux or Argo CD; `docs/coming-from-synology.md` for Container Manager):
each platform's own take-stock commands, its app IDs or charts mapped to
the catalog or `nixlab.composeApp`/`nixlab.chartApp`, moving data from its
own paths (per-app data folders, a PersistentVolumeClaim, or a shared
folder), YunoHost's own backup archives and Kubernetes' PVC copy/Longhorn
or Velero backups as sources, and not running two GitOps controllers on
one cluster; linked from
[Moving to nixlab](https://nixlab.sh/docs/moving-to-nixlab.html).
- **Step-by-step guides for moving from Unraid, TrueNAS SCALE and Proxmox**
(`docs/coming-from-unraid.md`, `docs/coming-from-truenas.md`,
`docs/coming-from-proxmox.md`): taking stock with each platform's own
commands, mapping each app to the catalog or `nixlab.composeApp`, moving
its data from that platform's own paths (Unraid's `appdata/<app>`,
TrueNAS's `ix-apps` datasets, a Proxmox LXC/VM's `pct pull`/`pct mount` or
a `vzdump` backup), using an existing NAS share or ZFS snapshots as a
safety net, and running nixlab itself as a Proxmox VM during the move;
linked from
[Moving to nixlab](https://nixlab.sh/docs/moving-to-nixlab.html).

### Under the hood
- **GitOps and the network stacks are nixlab's third and fourth features on
one top-level evaluation** (the architecture rewrite's step E,
docs/architecture-direction.md, copying DNS's and SSO's pilots, steps D
and E): `modules/k8s/backends/gitops/` and `.../network/` now each
expose their own nixidy modules (`kubernetesModules`) and declare their
own `vars.nix` settings (`gitops/options.nix`, `network/options.nix`),
instead of `modules/k8s/nixidy.nix` re-deriving the same two listings and
`modules/vars/options.nix` declaring `gitops.*` and `network.*` itself.
No settings renamed (`gitops.enable`, `gitops.engine`, `gitops.ui` and
`network.stack` keep their names). Along with it, the enum gap DNS and
SSO left open is closed: `dns.provider`, `sso.provider`, `gitops.engine`
and `network.stack`'s enums, and the checks that refuse another
provider's or engine's settings, now read `nixlab.core` directly instead
of the second loader kept only for docs generation. No rendered manifest
or NixOS system changes: only where these four aspects' own code and
settings live, and which internal object their enums and checks read.
- **`drv-proof` no longer fails every pure-move pull request on
`changelog-merge`:** that check reads `.changes/`, which each pull
request's own changie fragment changes, so it's now marked whole-tree
(`testLib.markWholeTree`) like the other checks that read the repository's
tree, and `tests/unit/drv-proof-allowlist.nix` proves it stays that way.
- **CHANGELOG.md's tooling is now changie** (https://changie.dev): a pull
request adds a fragment to `.changes/unreleased/` (`changie new`, or by
hand; see CONTRIBUTING.md) instead of editing CHANGELOG.md's Unreleased
section, which is gone. The release workflow's `prepare` step batches
them into the next version (`changie batch`, then `changie merge`) and
regenerates CHANGELOG.md; its history down to v0.39.0 is imported once
(`.changes/v0.39.0.md`), so `changie merge` reproduces today's file byte
for byte (`tests/unit/changelog.nix`'s `changelog-merge` check keeps it
that way). A pull request that changes code without a fragment fails CI
(`changelog-fragment`), unless labelled `no-changelog`. `nix run .#new`
writes a new catalog app's or platform service's fragment for you.
- **`nixlab.backupVolumes` (per-app backups) is now keyed by
`"<namespace>/<claim>"` instead of an order-sensitive list**: the same
volume declared by more than one module (architecture rewrite step C2) now
merges into one `ReplicationSource` when the declarations agree, and is
refused, naming both definitions, when they don't, instead of silently
producing a duplicate `ReplicationSource`. `lib/apps/{web-app,chart-app,database}.nix`
write it, `modules/k8s/platform/core/{app-backups,secrets}.nix` and
`lib/build/apps-data.nix` read it (`nixlab.backupVolumesResolved` stays a
plain list for them). No change to `vars.nix`.
- **Impermanence's persistence lists are order-independent now**: `nixlab.
persist.directories`/`.files`, keyed by path (step C2's shape, already
used for `nixlab.backupVolumes`), replace the plain lists several modules
appended to, so moving one of them between files no longer reorders
`environment.persistence."/persist"` (and the derivations that read it)
along with it. A prerequisite for moving VPN, monitoring and native apps
out of `modules/nixos/native/` (docs/architecture-direction.md, step E).
- **The generic catalog VM test now covers every catalog entry, Immich and
Home Assistant (its Kubernetes side too, for the first time) among them:
no entry needs `tests.vmGeneric = false` anymore.** Its packer now sizes
a bucket's VM from what each entry actually declares needing (a new
`tests.resources = { memoryMi; cores; }`, with defaults) instead of its
volumes' sizes (disk, not memory: Immich's own, ~120Gi, sized its VM's
memory, not its disk), those volumes now only informing the bucket's own
(sparse) disk size, itself capped (`diskCapacityMi`: Immich's declared
library size, a setting for real use and not a test budget, otherwise
sized its bucket's disk past what formatting it for real leaves a
runner); an entry whose declared need is over half a bucket's capacity,
or that sets `tests.isolated = true` (Home Assistant: its startup cost,
not its steady memory, once starved a co-tenant's health check), always
gets a bucket of its own. It also preloads every packed entry's own image
now (`tests/vm/preloads.nix`'s `vm-catalog-home-assistant`), not only
entries with a dedicated VM test of their own; and Home Assistant's own
config-writing init container now removes `configuration.yaml` before
writing it fresh (found switching it to Kubernetes for the first time:
natively it's a symlink, carried over as a now-dangling one by the
takeover, which writing through fails to resolve).
- **`drv-proof` no longer fails a pure move for adding a check:** a check
only in the head side is a new test, which a pure move may add; a check
that disappeared (only in base) still fails it.
- **`modules/nixos/base/node.nix`'s and `modules/k8s/nixidy.nix`'s last
hand-kept import lists are now derived from the directory tree**
(`lib.modulesIn`, the way DNS/SSO providers' own deployments already
are: architecture-direction.md step B): a native-runtime feature
(`modules/nixos/native/`), a platform service (`modules/k8s/platform/
core/`) or a built-in app (`modules/k8s/apps/`) is picked up by dropping
its file in the folder, not by editing an import list. No behavior
change.
- **CI's tools now come from nixlab's own pinned nixpkgs** (`nix run
--inputs-from . nixpkgs#…`) instead of the flake registry's floating
nixpkgs-unstable: a new upstream package that doesn't build (renovate
45.39.3 on 2026-12-25) can no longer turn every pull request's lint red,
and lint, drv-proof's nix-diff, the release's changie and the website
build use the same tool versions as `nix flake check`.
- **Single sign-on is nixlab's second feature on one top-level evaluation**
(the architecture rewrite's step E, docs/architecture-direction.md,
copying DNS's pilot, step D): `modules/core/sso/` now exposes its own
NixOS modules (`nixosModules`) and declares its own `vars.nix` settings
(`modules/core/sso/options.nix`), instead of `modules/nixos/base/node.nix`
re-deriving the same `providers/` listing and `modules/vars/options.nix`
declaring `sso.*` itself. No settings renamed (`sso.enable`,
`sso.provider`, `sso.clients` keep their names) and no rendered manifest
or NixOS system changes: only where single sign-on's own code and
settings live.
- **The About page's scale facts (the latest release and its date, the last
commit, how many releases, how many contributors) are now generated at
site build time** (`tools/ci/build-site.sh`, from this checkout's own git
history), instead of hand-written numbers that could drift.

### Fixes
- **Every catalog entry's and platform service's digest-pinned image now
pulls `IfNotPresent`, not just Audiobookshelf's.** A digest never moves,
so pulling it again never changes anything, but Kubernetes' own default
`imagePullPolicy` for a floating tag like `:latest` (or no tag at all) is
`Always`: an airgapped VM test, or an offline lab, kept hitting
`ImagePullBackOff` on an image it already had. #515 only fixed
Audiobookshelf's own curl-jq sidecar; Immich's chart "ops" sidecar (and
any other image pinned the same way) had the same gap. Fixed once, where
nixlab pins a container's image by digest (`lib/images.nix`
`pinChartImages`, run on every app's objects), for every container that
ends up with a digest, unless it already set its own policy - so the
same hand-set workarounds in `adguard`, `blocky`, `technitium` and
`wireguard` were redundant and are gone too.
- **A NixOS image on Kubernetes (`apps.<name>.nixosImage`) can now run a
unit with a non-root `User=` and common hardening settings**
(`ProtectHostname`, `RestrictNamespaces`, `PrivateDevices`, ...: nixpkgs'
own presets, most of them): its pod now also gets `CAP_SYS_ADMIN`
(`modules/apps/catalog.nix`'s `fallbackImage`), which systemd needs just
to keep running once it drops root, not to set up anything real (found
running Immich this way, the first such entry any test has ever put
through a runtime switch: every one of its units failed to start,
"Failed to keep CAP_SYS_ADMIN", in a crash loop). The pod now runs in its
own user namespace too (`spec.hostUsers = false`: Kubernetes user
namespaces, beta and on by default since 1.33), so that capability is
only ever real inside it, mapped to an unprivileged range on the node -
never the node's own root.
- **Immich's library (`var-lib-immich`) now mounts at the NixOS image's own
path (`/var/lib/immich`), not always at `/data` (its chart's own path,
carried over for every Kubernetes form by mistake)**: on Kubernetes by
default (a NixOS image), its data was restored into the right claim but
the pod mounted it where nothing read it, leaving `/var/lib/immich` an
empty, fresh directory every start - found switching it to Kubernetes for
the first time: its own startup check caught the mismatch (a folder
missing its mount marker) and refused to start, forever (the check never
retries writing one once its database, correctly restored, already says
it's there).
- **Immich's library and Home Assistant's config now reach their restored
owner, not root's.** Switching either to Kubernetes for the first time
left its data owned by whoever ran the takeover, not the app: Immich's
server couldn't read back its own marker files under it (`EACCES`,
pinning `services.immich.user`'s uid, `catalog/immich.nix`, so its
volume's `owner.kubernetes` can name it; nixpkgs leaves it dynamically
allocated, fine on a real host but not a NixOS image rebuilt fresh every
time), and Home Assistant's (root, every capability dropped, so even root
needs to actually own `/config`) couldn't open its own run lock
(`.ha_run.lock`) on its first start. Every volume that declares an owner
was always meant to come back to it
(`modules/apps/handover/volumes.nix`); these two just never had one.

## v0.39.0: Immich, Home Assistant, Navidrome and Authelia

*Released 2026-12-24.*

### New
- **The website's Apps page and `docs/catalog.md` now show what a lab already runs, "Built in", before the apps you add:** every swappable core provider (DNS's Pi-hole/AdGuard Home/Blocky/Technitium, single sign-on's Dex/Authelia, the Gateway API's Traefik/Cilium, GitOps' Argo CD/Flux, the network stack's flannel/Cilium) and every fixed platform service with its own switch (Longhorn, MetalLB, cert-manager, monitoring, backups, the VPN, the edge proxy, dynamic DNS, ExternalDNS, the internal CA), each with its own description, homepage, icon and how it's chosen (the setting and its alternatives, or the switch that turns it on): derived from the provider contracts (`modules/core/{dns,sso,gateway}/`, `modules/k8s/backends/{gitops,network}/`) and `lib/cluster/platform-services.nix`, with no app or provider named in `lib/build/catalog-site.nix`, `tools/ci/apps-page.py` or `catalog/_page.nix` themselves (`kind = "core"` vs `"app"` in `catalog.json`; a new provider appears on its own). Gateway's providers get the same catalog-facing data dns's and sso's always had (`providers/{traefik,cilium}/meta.nix`), and `ingress.implementation`'s enum is now derived from them too, like the other four axes.
- **Navidrome in the catalog** (`apps.navidrome.enable = true;`): stream your music library over the Subsonic API, natively (nixpkgs' module) or on Kubernetes (its official image directly: no maintained Helm chart exists). No single sign-on yet (it has no OpenID Connect provider of its own; see the note in `catalog/navidrome.nix`).
- **Immich in the catalog** (`apps.immich.enable = true`): back up and browse your photos and videos, with face recognition and search, natively (nixpkgs' module, PostgreSQL with the VectorChord vector extension) and on Kubernetes (its official images and the official `immich-app/immich-charts` chart, with its own PostgreSQL and the chart's own Valkey).
- **Home Assistant in the catalog** (`apps.home-assistant.enable = true`): your smart home's dashboard and automations, natively (nixpkgs' module) or on Kubernetes (its official image directly: no maintained Helm chart exists). Both sides write the same `default_config` and trust the gateway's own address for `X-Forwarded-For`, which it otherwise refuses.
- **Authelia, a second single sign-on provider (`sso.provider = "authelia"`)**: its own login, with a password of your own and a second factor (TOTP or WebAuthn/passkeys), instead of Dex's zero-click vouching over the VPN. Unlike Dex, it runs natively too (`kubernetes.enable = false`), and its own forward-auth endpoint protects `apps.<name>.auth` apps directly, instead of the generic oauth2-proxy. Accounts are the same VPN users Dex would vouch for (`wireguardUsers`), each with a generated password (`nixlab secrets sync`); OIDC clients are the same list every provider reads. See [Single Sign-On](docs/sso.md).
- **Kanidm, a third single sign-on provider (`sso.provider = "kanidm"`)**: the same VPN users as Authelia's, each with a generated password, and a passkey (WebAuthn) or TOTP of their own as a credential, not only a second factor. It runs natively too, behind a certificate of its own (Kanidm refuses plain HTTP, unlike Dex's and Authelia's backends). It has no forward-auth endpoint of its own, so `apps.<name>.auth` keeps the generic oauth2-proxy, like Dex's. Kanidm never accepts an admin-supplied secret (no password or client secret of nixlab's own choosing, by its own design): every OIDC client is public (PKCE). See [Single Sign-On](docs/sso.md).

### Docs
- **Contradiction audit, checked against today's code:** `auth = true` and Authelia both work without Kubernetes (`app-modules.md`, `without-kubernetes.md`, `choosing.md` said otherwise); a runtime switch carries an app's data along, Kubernetes or not (`without-kubernetes.md` was stale); *Choosing the Core*'s "Kubernetes, or not" table gains every differing setting (login, single sign-on, isolation, storage, monitoring), other pages and the website now link to it instead of repeating it; *How It Works* explains why each step of a push exists, how to check it and what happens when it fails; *Getting Started* and the website put trying it in a VM before the real install.
- **A new docs part, *Moving to nixlab*:** an overview of moving from another setup (try it first, take stock, map each app, bring the data, switch over), *Coming From Your Own Flake* and *Bringing Your Data*; Getting Started and the website point to it.
- **Clearer first steps for newcomers:** Getting Started explains the disk being erased (what to back up, trying it in a VM first, what survives a reboot, how to leave) and answers "just one mini PC?"; a new *Coming From Your Own Flake* page says what nixlab takes over and what stays yours; the website says what nixlab is (an OS built on NixOS) and what `nixlab.sh` does; the glossary gains age key, Argo CD, flake and Longhorn.
- **A new [Architecture Direction](docs/architecture-direction.md) page**: where nixlab's internals are heading (one top-level module evaluation for a feature's NixOS, Kubernetes and settings aspects) and why, with the steps that get there and credit to the [dendritic pattern](https://github.com/mightyiam/dendritic) it draws on; linked from [Architecture](docs/architecture.md), listed in the book's summary, and credited in `README.md`'s Acknowledgments, with `docs/credits.md` gaining a generated "Ideas and patterns" section (`lib/credits-influences.nix`) for this kind of non-dependency credit.
- **How It Works, Staying Up to Date and Architecture rewritten to the style guide**, and checked against today's `main`: Architecture's DNS section now covers all four DNS providers and the `modules/core/dns/providers/` layout, its VPN section the single sign-on provider contract (`modules/core/sso/`, Dex today) in place of the old `sso.nix` file, and the rest split into shorter sentences and tables.
- **Shorter sentences, and "Writing a Catalog Entry" is now five pages.** `docs/adding-charts.md` was rewritten to the style guide (short sentences, lists instead of colon chains, reason before detail). `docs/catalog-entries.md` is now a short overview that links to [Writing an Entry](https://nixlab.sh/docs/catalog-entries-writing.html), [Volumes and Data](https://nixlab.sh/docs/catalog-entries-volumes.html), [Switching Runtimes](https://nixlab.sh/docs/catalog-entries-switching.html), [Versions and Updates](https://nixlab.sh/docs/catalog-entries-versions.html) and [Testing an Entry](https://nixlab.sh/docs/catalog-entries-testing.html); its old anchors still resolve, redirecting onward.
- **Every catalog app has its own page, `docs/apps/<name>.md` (generated by the new `catalog/_apps-page.nix`): what it is, its homepage, how to turn it on, getting started, its own settings, the settings every app has and its data, all in one place.** `docs/catalog.md` is now the overview: the per-category tables, each row linking to its app's page, and keeping the old `#app-<name>` anchors so existing links still resolve. `packages.x86_64-linux.catalog-site`'s `settings` field (the website's Apps page) now points there too (`apps/<name>.html`).
- **"Settings every app has" now lists every `apps.<name>.*` setting (17, not 7), each linking to the Settings Reference with this app's own value** (`modules/vars/options-model.nix`, the option tree `modules/vars/doc.nix` already renders, shared with `catalog/_apps-page.nix`): one whose default depends on the entry (`runtime`'s choices, `exposure`'s) shows that; one that doesn't apply to it (`sso` without single sign-on, `nixosImage` or `kubernetes` without a Kubernetes side of its own, `native` without a NixOS form) is left off, read from the entry's own data, never its name.
- **A declared default of `null` now shows this app's own effective value next to it, e.g. `null (this app: true)`**, for `host`, `sso`, `node`, `fresh`, `keepOldData` and `isolation`: the same resolution `modules/apps/catalog.nix` and `lib/apps/isolation.nix` use, in a new `lib/apps/common-defaults.nix` both they and `catalog/_apps-page.nix` read, so the page can never disagree with the module.
- **The roadmap is caught up:** the apps and sign-on work that landed moved from Next to Now, done items (the four DNS servers, Nextcloud's chart, safer switching, automatic updates, the docs and the website) were removed, and Next and Later now match today's plan (the architecture work, more sign-on providers and apps, developer tools, local AI; later, game servers, email, the fediverse and more).

### Under the hood
- **Run one check on demand:** Actions → *Run one check* builds a single flake check by name (`vm-sso`, `quick-eval`, …) with its full log, optionally rebuilding past the binary cache: faster than the whole CI matrix when iterating on one failure.
- **`drv-proof`'s allowlist (the checks a pure-move refactor may legitimately leave differing, since they read the whole repository tree) is now derived from the checks themselves, not a hand-typed list**: each one marks itself (`tests/lib.nix`'s `markWholeTree`, on `tests/unit/repo.nix`'s `formatting`, `nextcloud-removed`, `no-cross-imports` and `no-hand-built-service-urls`, `tests/unit/pins.nix`'s `pins`, `tests/unit/scaffold.nix`'s `scaffold` and `tests/unit/tools.nix`'s `tool-library-root`), and `tools/ci/drv-proof.sh allowlist` computes the list with one `nix eval` over every check's `wholeTree` flag; the `workflow_dispatch` `allowlist` input still overrides it outright. A new whole-tree check needs only `markWholeTree`, not a second place to list it (a missing one broke #517's pure move).
- **Fixed `drv-proof`'s "list" job hanging for hours:** computing the whole-tree allowlist used to force every check's full evaluation a second time, in one unchunked `nix eval` with no memory freed between the ~580 checks' VM-test NixOS systems; `tools/ci/drv-proof.sh list` now reads each check's `wholeTree` flag straight off the same chunked, per-check eval it already does to get its `drvPath`, so the allowlist costs nothing extra.
- **`gitops.engine` and `network.stack`'s enums, and the GitOps engines' and network stacks' nixidy app imports, are derived from `modules/k8s/backends/{gitops,network}/` instead of a hand-kept list**, the same pattern `core/dns/` already uses for `dns.provider`: a new engine or stack needs only its own folder (its `app.nix`, or `<stack>-app.nix`, picked up by `readDir`).
- **Each network stack's code is now one folder, `modules/k8s/backends/network/stacks/{flannel,cilium}/`** (flannel's `flannel.nix`; Cilium's `cilium.nix` and its nixidy app `cilium-app.nix`), the same layout the GitOps engines already have. A pure move: nothing deployed changes.
- **A pull request's CI only runs the VM tests its files can affect**, by `lib.testIndex`'s own sources (`lib.isFullRun`, `lib/tests/affected.nix`): a catalog entry's file runs only its VM tests, a platform service's module only its. A change too broad to place this way (the flake itself, `lib/`, `pins/`, the test labs, or any path no definition's sources mention) still runs every VM test, the same as a push to `main`, `workflow_dispatch`, or a pull request labelled `full-ci` always do.
- **CI runs faster: a check already passing with these exact inputs is dropped from the matrix before any job for it starts** (`nix-eval-jobs` checks its cache status; a large selection is split across parallel `plan` jobs instead of one runner evaluating all of it, merged by `plan_merge`; `workflow_dispatch` and `full-ci` still build everything), the slow `quick` job is now 4 parallel shards (`quick-1`..`quick-4`), and `ci.yml` gained a `merge_group` trigger so GitHub's merge queue can run it.
- **Each DNS provider's code is now one feature folder:** `modules/core/dns/providers/<provider>/{contract,native,kubernetes}.nix`, instead of spread across `modules/core/dns/`, `modules/nixos/native/` and `modules/k8s/platform/dns/`. A pure move: nothing deployed changes.
- **Every in-cluster Service's URL or bare DNS name is built with a new `lib/network/net.nix` `serviceUrl`/`serviceHost`** (`"<name>.<namespace>.svc.cluster.local"`, with or without `http://`), instead of each call site typing `.svc.cluster.local` itself: the gateway's and VPN's route targets, the DNS providers' admin-login middleware, `oauth2-proxy`'s own address, the edge proxy's HAProxy and CoreDNS rewrite targets, and Pi-hole's ExternalDNS server. A new `tests/unit/repo.nix` check (`no-hand-built-service-urls`) fails on any other `.nix` file hand-assembling one. A pure move: nothing deployed changes.
- **The website's landing pages moved from the top-level `site/` to `docs/site/`** (the website and the docs live together): `tools/ci/build-site.sh` still assembles the same published site (and still builds an older release whose checkout has them at either location), and mdBook's own copy of them (`docs/book.toml`'s `src = "."`) is dropped from the output so they aren't duplicated at `/docs/site/`.
- **The Gateway API's implementation (`ingress.implementation`, Traefik or Cilium's gateway) is now one feature folder each:** `modules/core/gateway/providers/{traefik,cilium}/`, split out of `modules/k8s/platform/core/gateway.nix`'s inline `if`/`else` as plain functions, combined with `lib.mkMerge` (not a second `imports` list, which could reorder a list-typed option between them). A pure move: nothing deployed changes.
- **A new DNS provider needs only its `providers/<provider>/` folder now.** `modules/core/dns/default.nix`'s `providers`, `modules/nixos/base/node.nix`'s native imports and `modules/k8s/nixidy.nix`'s Kubernetes imports are derived from the folder (`builtins.readDir`) instead of a hand-kept list of the four providers, each only imported on the runtime it has a file for. Since each provider's runtime config is gated behind its own `dns.provider` check, the reordering this causes changes no deployed configuration.
- **`drv-proof`'s explain job now follows a check's embedded `.drv` path text into the real difference, and explains every unexplained check instead of just the first couple.** A check like `eval-sso` wraps another derivation's path as plain text (an env var), which `nix-diff` can't walk on its own; the new `tools/ci/drv-proof.sh follow-leaves` re-runs `nix-diff` on such embedded pairs itself (up to 3 hops, each capped), groups checks that bottom out at the same leaf difference, and renders the leaf with `nix-diff --character-oriented` (or `--line-oriented`, whichever the pinned `nix-diff` has) so a one-character change is visible, all under a total log-size cap.
- **A new catalog entry needs no hand edits to the tooling #505 (Immich) still had to make**, closing three gaps it exposed: `nix run .#fix` now computes catalog icons' hashes too (`icon_pins`, from every used `meta.icon`, not filled by hand); the generic catalog VM test's bucket VMs scale their memory with their packed entries' own declared weight instead of a fixed 4 GB/4-core budget (capped at a GitHub runner's 16 GB/4 cores, one named place), so Immich's `tests.vmGeneric = false` opt-out is gone; and `tests/unit/update-units.nix`'s nixpkgs/image-follower lists, `tests/unit/catalog-runtimes.nix`'s NixOS-image-default list, `tests/unit/catalog.nix`'s Redis "not data" map and `docs/SUMMARY.md`'s apps list are now all read or generated from the entries' own data (`version.follows`, `meta.kubernetesOptIn`, `services.redis.servers.<name>.save`, `meta.title`/`meta.guide`) instead of hand-kept.
- **Every writer of `networking.firewall.extraInputRules` (8 files across `modules/nixos/{base,cluster,extras,native}`) and of `systemd.services.k3s.preStart` (`cluster/k3s.nix`, `cluster/backup-safety.nix`) now wraps its text in `lib.mkOrder`, against the new named bands in `lib/helpers/order.nix`**, instead of relying on the module system's import-graph order (which a later auto-import could silently reorder). A pure move: the bands reproduce today's merge order exactly, so no rendered ruleset or `preStart` script changes.
- **Workflow tokens follow least privilege**: every workflow's top-level `permissions:` is now read-only, with `ci.yml`, `release.yml`, `update.yml`, `fix.yml` and `docs.yml` each declaring the write permissions only the job that actually needs them gets (e.g. `release.yml`'s `release` job for its tag/PR/dispatch, `docs.yml`'s `deploy` job for Pages); and a new `codeql.yml` runs CodeQL's default queries (`actions`, `python`, `javascript`) on push, pull request and weekly, informational like Scorecard (not in main's required checks).
### Fixes
- **The Apps page's Filters panel fits a phone's screen.** It opened from the Filters button, at the right of the search, and ran off the screen's right edge; it now spans the search row.
- **Renovate proposed bumping an entry's companion images on their own** (Immich's `version.follows = "nixpkgs"` only kept Renovate off the image named like the entry, not its machine-learning half or its PostgreSQL build, #510): `lib/pin-owners.nix`'s `followers` now reads every image an entry pins, generically, and a pin can mark its major version as data it alone owns (`images.<name>.major = false`, honoured by every entry through the new `lib/update-units.nix` `majorPinRules`, replacing the hard-coded PostgreSQL rule in `renovate/default.json5`) so no automated path bumps a database image's major version.


## v0.38.2: an Apps page on the website

*Released 2026-12-22.*

### New
- **Catalog entries have a display name and an icon (`meta.title`, `meta.icon`): Forgejo, Jellyfin, Nextcloud, Signal Proxy, Telegram Proxy, Uptime Kuma and Vaultwarden now have both**, the icon one of [homarr-labs/dashboard-icons](https://github.com/homarr-labs/dashboard-icons), pinned in `pins/default.nix` (`icons`). The flake's new `packages.x86_64-linux.catalog-site` output (`catalog.json`, the icons) is what the website's Apps page builds its cards from.
- **`docs/catalog.md` has a section per app** (an anchor `app-<name>`): what it is, its enable line, its own settings, the settings every app has (with this app's own values) and its data, each setting linking to its place in the Settings Reference. The per-category tables stay as the overview, each row now linking to its app's section.
- **Every setting in the Settings Reference (`docs/options/`) has its own anchor**, named after its path (e.g. `apps.nextcloud.dataSize`), so a link can target it directly.
- **An Apps page on the website (`nixlab.sh/apps.html`, the top bar's first link): a card per catalog app, all of it from the app's own entry** (its title, icon, category, description, enable line, runtimes, and links to its settings, guide and homepage), with a search and a Filters menu (category; where it runs) made from the cards' own values. `tools/ci/apps-page.py` renders it from the flake's `catalog-site` output at build time; a release without that output gets a page that sends you to the docs' catalog. The top bar is now Apps, Docs, Reference, About (the logo goes home), centered on phones.

### Under the hood
- **`renovate-fix.yml` is now `fix.yml`, and runs on every pull request branch in this repo too, not only Renovate's.** `nix run .#fix` and a push of what changed happen before the other checks on any maintainer's branch (never a fork's, which gets no token or push access), the same way it already did for `renovate/**`: nobody needs to hand-edit a generated file or a placeholder hash, or wait for a review comment asking for `nix run .#fix` to be run. Skips its own `chore: nix run .#fix` commit, so it never loops.

### Docs
- **A glossary of nixlab's own terms (`docs/glossary.md`, in the Reference part), linked from the Guide the first time each term appears**, and **Getting Started rewritten to match today's quick start** (the wizard's own steps, in order, with what you'll see and what to do if it fails).
- **A docs style guide, in `CONTRIBUTING.md`, and `README.md` rewritten to it.** Short sentences, lists instead of run-on sentences, consistent terms (app vs. entry, runtime vs. side, platform service vs. core service), and the quick start, DNS providers and app catalog links checked against today's `main`.


## v0.38.1: quick start without a USB stick

*Released 2026-12-22.*

### Fixes
- **`nixlab.sh start` no longer dies when no USB stick is plugged in.** Before downloading anything, it now asks how your machine will start nixlab's installer: a USB stick (the default), network boot from this computer (Linux only), a machine that already runs Linux with SSH (no installer needed), or writing the stick later. With a USB stick and none found yet, it waits and lets you give up and write it later instead; either way, the wizard still runs. `new`, run from inside `start`, no longer tells you to run `init` next, since `start` already does.

## v0.38.0: four DNS servers, Nextcloud's data on its chart, nixlab.sh

*Released 2026-12-22.*

### Upgrading
- **Your own catalog entries with `move.enable = false` that also run as a NixOS image (`nixosImage`):** the shorthand now means every switch, including `native->nixos-image` (before, only switches to the entry's own image or chart). To keep carrying the NixOS-image switch, name the refused switches instead: `move."native->chart" = { enable = false; reason = "..."; };` and back. Your `nixlab.app` with `move.enable = false` now fails the build unless `fresh = true` (before, it started afresh silently).
- **DNSSEC validation is now on by default for Pi-hole, AdGuard Home and Technitium; set `dns.dnssec = false` to keep the old behaviour.** Blocky has no DNSSEC validation support at all, so the setting has no effect with it, on or off. Off is still the right call if `upstreamDns` doesn't itself fully support DNSSEC (EDNS, DS/DNSKEY): with it, every forwarded lookup fails, not just signed ones.

### New
- **DNS providers: the lab's DNS server is now a choice, `dns.provider = "pihole"` (the default, unchanged), `"blocky"`, `"adguard"`, or `"technitium"`.** All four are the same interface (`modules/core/dns/`, now one implementation per provider on each runtime: `pihole-kubernetes`, `pihole-native`, `blocky-kubernetes`, `blocky-native`, `adguard-kubernetes`, `adguard-native`, `technitium-kubernetes`, `technitium-native`): at the same address (`piholeIp`, or `pihole.node`'s without Kubernetes), serving every name the lab routes (lan and public apps at the gateway, VPN-only ones at the VPN's proxy), blocking Steven Black's list and forwarding the rest to `upstreamDns`, for your LAN and VPN clients alike. `pihole.enable`, `pihole.node` and `piholeIp` turn on and place whichever it is. Switching is config only: change the setting and deploy (docs/choices.md, DNS provider; VM-tested natively through all four, `vm-dns-provider-switch`). What you changed in Pi-hole's, AdGuard's or Technitium's web UI and their query log don't carry over. `overrides.pihole` with another provider is refused, naming the setting.
- **Blocky, the first alternative to Pi-hole:** lighter and stateless (no volume, no database, no web UI), configured entirely from the render. On Kubernetes, the official image (`ghcr.io/0xerr0r/blocky`, pinned in `pins/default.nix`) as a DaemonSet (one on every node) behind the DNS address's LoadBalancer Services, its config in a ConfigMap, ready once its HTTP API answers, Prometheus metrics at `/metrics` (the `blocky-http` Service; nothing scrapes them yet, as nothing scrapes Pi-hole). Natively, nixpkgs' `services.blocky`, with nixpkgs' copy of Steven Black's list. Every routed name is in its config (Blocky has no ExternalDNS provider): with Blocky, ExternalDNS' Pi-hole instance, Pi-hole's Secrets and the hourly cleanup of Pi-hole's records (`nixlab-dns-records`) aren't rendered. New VM tests: `vm-dns-blocky` (Kubernetes) and `vm-dns-blocky-native`.
- **AdGuard Home, a second alternative: a web UI and query log like Pi-hole's, but fully declarative.** `mutableSettings = false` (natively) and a ConfigMap copied into a writable volume by an init container, hashed and all, before every start (Kubernetes): edits made in its own UI never survive a restart, let alone a deploy, which renders its config from `vars.nix` again every time. Every routed name is in its config as a rewrite (`dns.records`, the same source Blocky's `customDNS` takes: no ExternalDNS provider either), its ad lists by URL or `file://` path (nixpkgs' copy of Steven Black's list natively, downloaded in the cluster), and its upstream. On Kubernetes, the official image (`adguard/adguardhome`, pinned in `pins/default.nix`) as one Deployment (its work dir, query log and stats, on a volume, backed up per app, like Pi-hole's), the same LoadBalancer address as Pi-hole and Blocky; its admin password, a generated Secret like `pihole-admin`, is hashed into its config as bcrypt at deploy time (`htpasswd`, the only other image this pins), never written to disk or git in plain text. Its admin UI is routed through the gateway like Pi-hole's, and behind nixlab's login too when another of nixlab's own web UIs has already turned that on. No Prometheus metrics: nothing in nixpkgs to pin an exporter from, and faking one isn't worth it. New VM tests: `vm-dns-adguard` (Kubernetes) and `vm-dns-adguard-native`.
- **Technitium DNS Server, a third alternative: a web UI and query log too, configured entirely through its own HTTP API (it has no config file to render).** A oneshot step after every start (natively `ExecStartPost` on `technitium-dns-server.service`, on Kubernetes a sidecar container sharing the pod's loopback) logs in as its admin user and converges it to `vars.nix` through that API: every routed name its own authoritative zone (`dns.records`, the same source Blocky's and AdGuard's own take), its ad lists as `blockListUrls` (a `file://` path to nixpkgs' copy natively - Technitium reads a local list straight off disk - or the URL in the cluster), its upstream as `forwarders`. A zone it no longer declares is deleted at the next apply, so a UI edit outside `vars.nix` doesn't survive it either, the same as AdGuard's. Its admin password (a generated Secret like AdGuard's) is read as is, by Technitium itself at its own first start (`DNS_SERVER_ADMIN_PASSWORD_FILE`, through `LoadCredential=` natively, so no "+" step or lowered hardening is needed anywhere) and by the apply step's own login call every start - never hashed or templated, unlike AdGuard's bcrypt password. On Kubernetes, the official image (`technitium/dns-server`, pinned in `pins/default.nix`) as one Deployment (its config dir, zones, lists, query log and stats, on a volume, backed up per app), the same LoadBalancer address as the others; its container drops every capability and adds back only `NET_BIND_SERVICE`, proven necessary for the brief window after every start before the sidecar moves its DNS listener off the privileged port. Its admin UI is routed through the gateway like AdGuard's, and behind nixlab's login too once turned on. No Prometheus metrics, for the same reason as AdGuard's. New VM tests: `vm-dns-technitium` (Kubernetes) and `vm-dns-technitium-native`.
- **`dns.dnssec` (on by default): validate DNSSEC on upstream lookups.** One setting, one meaning for every provider (`modules/core/dns/`'s own `dnssec` capability, not hardcoded by name): Pi-hole's own `dns.dnssec` (`pihole.toml`, `FTLCONF_dns_dnssec`), AdGuard Home's `dns.enable_dnssec`, Technitium DNS Server's `dnssecValidation`. Blocky has no DNSSEC validation support at all, so the setting has no effect with it (docs/choices.md, DNS provider). Turn it off if `upstreamDns` doesn't itself fully support DNSSEC.
- **Your own steps in a runtime switch:** an app's handover overrides (a catalog entry's `catalog/handover/<name>.nix`, `apps.<name>.handover`, a `nixlab.app`'s `handover`) take `hooks.retire.before`, `hooks.retire.after`, `hooks.takeover.before` and `hooks.takeover.after`: shell run at those points of every switch that hands data over, on the side it leaves or reaches, with `APP`, `SIDE`, `HOOK`, `DIRECTION`, `FROM`, `TO`, `HANDOVER_ID`, `VOLUMES` and `VOLUME_<NAME>` set; natively as root with `hooks.packages`, on Kubernetes in a container of their own (`hooks.image`, `hooks.envFrom`). A failing hook fails the switch like a failing restore (retried, alerting, the app not started on the new side for the `before` hooks), and a pending one runs again on the next try: hooks must be idempotent. `convert` takes a direction's or a switch's own `dump`/`load`/`exclude` (`convert.toKubernetes`, `convert."native->chart"`). Unknown names are refused with the ones there are. Docs: [Hooks and conversions](https://nixlab.sh/docs/catalog-entries.html#hooks-and-conversions).
- **`hooks.retire.running`: your own step while the side it leaves is still up, before anything stops it** (the other hooks above only ever run once the app is already down there). Natively it's a companion unit's `ExecStop`, ordered to stop before the app's own unit; on Kubernetes it's a Job in the sync wave ahead of everything else in the app, so it runs (and Argo CD waits for it) before the app's workload is pruned - it mounts none of the app's volumes there (the still-running pod has them): reach the app over its own Service instead. Runs once per generation; unlike the other hooks, nothing retries it once it's run (there's nothing left to retry it against), though a failure still shows (`nixlab_handover_failed`, `NixlabHandoverStuck`) without blocking the rest of the handover. Docs: [Hooks and conversions](https://nixlab.sh/docs/catalog-entries.html#hooks-and-conversions).
- **Switches carried or not one by one:** `move."<from>-><to>" = { enable = false; reason; }` refuses one switch of an app's forms (`native`, `image`, `chart`, `nixos-image`), the others still carrying its data; `move.enable = false` stays the shorthand for all of them. Docs: [Switches](https://nixlab.sh/docs/catalog-entries.html#switches-move).
- **Nextcloud's data now goes with it between its native side and its chart, both ways:** switching `apps.nextcloud.runtime` with `kubernetesSide = "chart"` no longer refuses (it was a fresh install only). Its files are converted between the two layouts (the NixOS module's `config/`, `data/`, `store-apps/`; the chart's one volume with `html/`, `config/`, `data/`, `custom_apps/`, ... as subPaths, the image's own Nextcloud put in `html/` at the same release so it starts on your data as is); `config.php` keeps your instance and settings and drops what each side sets for itself, which the side it reaches sets from its own settings (the NixOS module natively, the chart's environment on Kubernetes); its database goes as a dump in the files' volume: natively the one Nextcloud's last stop takes (new: `nextcloud-final-dump`), on the chart `pg_dump` of its database, loaded on the other side by its hooks (`pg_restore` into the chart's database; natively plain SQL in one transaction that stops at the first error, leaving out only the session settings the dump's newer PostgreSQL release added). While Nextcloud runs natively the chart's database isn't served: `nixlab.database { serve = false; }` keeps only its volume, which the retire Job's hooks mount (`retireClaims`) to dump it with a server of their own. Docs: [Nextcloud, switching its runtime](https://nixlab.sh/docs/nextcloud.html#switching-its-runtime). New VM test: `vm-nextcloud-chart-roundtrip` (native, the chart, native: a WebDAV file, an account made with occ, the admin login, each side).
- **Volumes only one side has:** `volumes.<name>.kubernetes = null` makes a volume native only (one-sided): a switch never snapshots it, Kubernetes gets no claim for it, and the app's `hooks` carry its content (`retire.before` into a volume both sides have, `takeover.before` out of it). Without those hooks, or with a `convert` naming it, the build refuses it. Docs: [volumes](https://nixlab.sh/docs/catalog-entries.html#volumes-the-data-on-both-sides).
- **A Credits page:** [Credits](https://nixlab.sh/docs/credits.html) lists every open-source project nixlab is built on or runs for you, generated (`lib/build/credits-page.nix`, `nix run .#fix`) from the flake's own inputs (`flake.lock`), what's pinned (`pins/default.nix`'s charts, images and releases, a chart and the image it installs shown once), and the App Catalog's own entries, by their homepage. Nothing hand-kept: a new chart, image or catalog app is credited the next time docs are regenerated.

### Under the hood
- **A website around the docs:** a landing page and an About page (`site/`, plain HTML and CSS) at the site's root, the docs under `/docs/`, in Catppuccin (Latte light, Mocha dark, with a toggle; the docs' Light and Navy themes recoloured to match, the logo in both). The docs get a Reference part (settings, commands, platform services, interfaces, alerts: the generated pages). Every docs page also answers at its old address and sends you on, so existing links keep working. `tools/ci/build-site.sh` builds it, for the deploy and for CI's link check alike. Each release now carries `nixlab.sh` (and its checksum) next to the installers: the website's quick start fetches it from the latest release. The About page shows the roadmap, made from `docs/roadmap.md` at build time (`tools/ci/roadmap-section.py`): its stages along a line, tabs for each, every item opening for more.
- **The docs site follows releases:** it's deployed from each release's tag (the Release workflow's publish step dispatches it), not from `main`, so it never describes features that aren't released yet. Run Deploy docs by hand with a tag to redeploy.
- **A generic VM test, derived from the catalog, packs every catalog entry with a NixOS module of its own (by its declared volumes' sizes, or its own `tests.vmWeight`: never by name) into one or more VM tests of its own (`vm-catalog-gen-<n>`), each up through the gateway over HTTPS, surviving a restart, and keeping its data across a runtime switch to Kubernetes.** Registered in `lib.testIndex` like every other generated check. Kept next to the hand-written per-app VM tests (`tests/vm/catalog-forgejo.nix`, `catalog-jellyfin.nix`, `catalog-uptime-kuma.nix`, `catalog-vaultwarden.nix`, `catalog-nextcloud-chart.nix`) for now; once the generic one has proven itself in CI, those become redundant and can go.
- **Every lock is in `pins/lock.json`:** Jellyfin's .NET dependencies, until now `pins/nuget/jellyfin.jellyfin.json`, now live at `native.jellyfin.nuget.jellyfin` next to its other hashes; `pins/nuget/` is gone. `nix run .#fix` writes them there (still from the package's `fetch-deps`), and `buildDotnetModule`'s `nugetDeps` reads the list straight from the lock at evaluation (`builtins.toFile` of what `pins/lock.json` has, no separate file to keep in sync, no import-from-derivation). A homelab repo with its own leftover `pins/nuget/` can delete it; nothing reads it anymore.

### Fixes
- **A killed takeover or retire still leaves its retry file.** Interrupted mid-run (a shutdown, `systemctl kill`, a pod deleted), `on_exit`'s `EXIT` trap ran, but bash can read `$?` back as 0 for a bare signal kill, so the "was this a clean run" check it guards missed it and never wrote the `.retry` file the unit's `ExecStartPost` (or, on Kubernetes, the next init container) looks for to start the app once a later run works: nothing was left waiting for a human, but nothing restarted it either until the next scheduled retire or a human noticed. `modules/apps/handover/script.nix` now also traps `TERM`, `INT` and `HUP` directly, exiting with their code explicitly, so `on_exit` always sees a non-zero `rc`. Every runtime switch's script changes; a new VM test (`vm-handover-resume`) and a sandboxed one (`tests/unit/handover.nix`) check a takeover killed mid-restore, or mid-wait, resumes on its own.
- **A takeover no longer sees its own database's fresh, empty cluster as "data of its own".** The native takeover only gated the one systemd unit `unitOf` named (an app's own, e.g. `phpfpm-nextcloud`), so a second unit owning another of the app's state paths (Nextcloud's PostgreSQL, which manages `/var/lib/postgresql` itself: no `StateDirectory=`, `ReadWritePaths=` or `WorkingDirectory=` of its own to find it by) could run its own setup (`initdb`) before the takeover restored the volume, which then saw the fresh cluster as live data and refused to restore (`CONFLICT`), failing the switch. `lib/cluster/native-state.nix`'s new `handoverUnitsOf` gates every unit that owns one of an app's state paths (by `StateDirectory=`, `ReadWritePaths=` or `WorkingDirectory=`), plus a catalog entry's own `native.handoverUnits` for one the derivation can't find that way; Nextcloud's entry now gives `postgresql-setup` and `postgresql` explicitly. Unit tests (`tests/unit/lib-native-state.nix`, `tests/unit/catalog.nix`) check it.
- **Nextcloud after a runtime switch: its own steps run.** Every switch (native <-> its NixOS image too) leaves a mark its takeover's hook writes, and Nextcloud's own steps run on it before it serves anyone (natively and in its NixOS image `nextcloud-restored`, on the chart its `ops` sidecar): maintenance mode off, a new data fingerprint (sync clients re-check their files), `occ files:scan --all` (its file cache reconciled with the files that came), `occ maintenance:repair`. `vm-nextcloud-nixos-image-roundtrip` is back in CI: the empty file it read back before came from its own upload (a chunked `curl -T -`, which lands empty behind nginx and PHP-FPM), not from the switch; it now uploads with a length and reads the file back on the same side first. Back on Kubernetes as its NixOS image, Nextcloud no longer finds its `config.php` unreadable: its files were given to www-data (uid 33, the chart's user) there; that owner is now the chart's alone, and after any switch `nextcloud-handover-config` gives the files to the side's own `nextcloud` user.
- **The generated docs' tables no longer break on a multi-line description.** `docs/catalog.md` (the live break: Nextcloud's multi-line `kubernetesSide` setting ended its row early, leaving bogus one-cell rows and a stray `|` paragraph before the next section), `docs/interfaces.md`, `docs/platform-services.md`, `docs/cli.md` and `docs/alerts.md`'s alert index now all collapse a cell's newlines and whitespace runs to single spaces and escape `|`, `<` and `>` through one shared helper (`lib/helpers/strings.nix`'s `mdCell`), instead of each generator's own, partial escaping (or none at all).

## v0.37.0: catalog apps on Kubernetes, automatic version updates

*Released 2026-12-17.*

### Upgrading
- **Homelab repos using Renovate:** copy `.github/workflows/renovate-fix.yml` from nixlab's `template/` into your repo. On each Renovate branch it runs `nix run .#fix` (`pins/lock.json`, your update groups) and pushes what changed before the other checks, with the `RENOVATE_TOKEN` secret you already have (with the Renovate app, add that secret: a fine-grained token with Contents, Pull requests, Workflows and Issues read and write). Then add `postUpgradeTasks: { commands: [] },` to your `renovate.json5`, and remove `RENOVATE_ALLOWED_COMMANDS` from `.github/workflows/renovate.yml`. Until you do, nixlab's preset still runs the old fixup on self-hosted Renovate; that goes in a later release. Run `nix run .#fix` once too: it adds the update groups (one pull request per app) to your `renovate.json5`, or, if it already has `packageRules`, says which two lines to add there.
- **Homelab repos with a `charts/` directory:** after updating, run `nix run .#fix` once: it moves each `charts/<repo>/<chart>/default.nix` into `pins/default.nix` (as `charts."<repo>/<chart>"`) and its hash into `pins/lock.json`, and deletes `charts/`. Until then `charts/` still works, with a warning, but Renovate no longer updates it.
- **Images pinned inline in `apps/`:** they keep working and `nix run .#update` keeps updating them (with a warning), but nixlab's Renovate preset now reads `pins/default.nix` only: move each there (`images.<name> = "<ref>";`) and use `nixlab.images.<name>` in your app.
- **Breaking: an app's data is now its `volumes`, one description for both runtimes.** `nixlab.app`'s `state`, `stateMap` and `noBackup`, and a catalog entry's `native.state`, `native.noBackup`, `stateMap` and `migrate`, are gone: the build refuses them, naming the app. Write each volume once, with its path on either side: `volumes.data = { size = "1Gi"; native = "/var/lib/myapp"; kubernetes = "/data"; };` (`kubernetes` defaults to `native`; `backup = false;` is what `noBackup` was). **Name each volume as its claim was named, and nothing moves:** the old path as a name, `/data` → `data`, `/var/lib/myapp` → `var-lib-myapp` (for a catalog entry, the Kubernetes path: `stateMap."/var/lib/x" = "/data"` → `volumes.data = { size; native = "/var/lib/x"; kubernetes = "/data"; }`); its claim (`<app>-<volume>`) and its backup repository (`<namespace>-<app>-<volume>`) keep their names, with their data. Another name is a new, empty volume. `migrate` becomes `convert` and `move` moves, both into `handover/<name>.nix` next to your entries (or the entry's own `handover`). A chart entry's `backupClaims` is gone too: give it `volumes`, and the chart value that takes nixlab's claim (`claims.<volume>`). **Your own `catalog/*.nix` entries still on `native.state`, `stateMap` or `noBackup`:** `nixlab doctor --fix` rewrites one with a single, literal volume as `volumes` for you, named as above (a diff is shown); anything it can't follow with confidence (several volumes, `state` as a function, `stateMap`/`noBackup` read anywhere else) it leaves alone, naming what to change by hand.
- **Apps whose data a runtime switch carries (per-app backups to S3, with Kubernetes):** after updating, each one's pod restarts once, without the `nixlab-handover` init container (the takeover is a Job of its own now), and a new takeover Job runs once, finding the data where it is. The NixOS-image apps (Forgejo, Jellyfin, Nextcloud, Uptime Kuma with `nixosImage = true`) restart once too: their entries changed, and so their images' tags. With Argo CD, the CRDs' sync wave in an app is now -2 (was -1).
- **A new ValidatingAdmissionPolicy, `safe-upgrades.gateway.networking.k8s.io`** (and its binding), comes with the Gateway API's CRDs in the gateway's app (`traefik` or `cilium-gateway`): it refuses Gateway API CRDs older than the pinned release, or experimental-channel CRDs over the standard ones. Nothing to do; the CRDs themselves don't change. If you install experimental-channel Gateway API CRDs yourself, remove the policy first (and stop the app's self-heal, or its next sync puts it back).
- **Native follows the image: Uptime Kuma and Jellyfin now run the same release natively as on Kubernetes** (`services.uptime-kuma.package`, `services.jellyfin.package`, overridden to the pinned image's version in each entry's `native.extra`), so a runtime switch no longer risks a database migrated by a newer version being opened by an older one (checked, like Forgejo's chart, by `parity.version` on both sides). Each entry's native package restarts once, rebuilt from source at the newer version (longer than usual the first time). Vaultwarden stays as it was for now: its image's release needs a newer rustc than nixpkgs has.
- **Vaultwarden: the other way round, the image now follows nixpkgs.** Its newer releases need a newer rustc than nixpkgs has, so native can't follow the image as Uptime Kuma's and Jellyfin's now do; instead `pins/default.nix`'s `images.vaultwarden` goes back from `1.37.5` to `1.36.0`, the release nixpkgs' `vaultwarden` package is pinned to, so both runtimes run the same version again (checked by `parity.version`, as above) and a runtime switch stays safe either way. Renovate no longer bumps the image's version or major on its own; `nix run .#fix` moves it with nixpkgs' `vaultwarden` (`version.follows = "nixpkgs"`, under New). **If your lab already runs Vaultwarden on Kubernetes and has started it at `1.37.5`,** its database may have migrated: back up first (per-app backups to S3, or `vaultwarden backup-db`), and check [Vaultwarden's own release notes](https://github.com/dani-garcia/vaultwarden/releases) for anything a `1.37` series migrated before pushing this update. (nixlab's own lab doesn't run Vaultwarden, so this wasn't hit there.)

### New
- **Catalog entries say which side's version is the source of truth: `version.follows = "nixpkgs"` (the default) or `"image"`,** and both runtimes are kept on that one release automatically, with no hand-edited versions or hashes. `"nixpkgs"`: nixpkgs' package (`version.package`) decides; `nix run .#fix` pins the image's tag (`version.tagPrefix`/`tagSuffix` around it) and digest to its version, and Renovate never bumps that image's version (only its digest). `"image"`: the image's tag decides (Renovate bumps it, and its new patch and minor versions now merge by themselves once every check, the app's VM test among them, passes on the commit with fix's hashes; majors still wait); the native package is overridden to it (`version.override`, from `version.sources`: each a GitHub repository with `npm`, `cargo` or `nuget` dependencies), and `nix run .#fix` computes every hash it needs at that version. Forgejo, Nextcloud and Vaultwarden follow nixpkgs; Uptime Kuma and Jellyfin their image. The `catalog-versions` check fails, naming `nix run .#fix`, while either side is behind; `catalog-parity` still compares both. `nix run .#new catalog-app` asks for it (docs/catalog-entries.md, Versions).
- **Two new generated reference pages:** [Platform Services Reference](https://nixlab.sh/docs/platform-services.html) (one row per platform service: its summary, its vars.nix switch, its namespace and its pinned images) and [Interfaces Reference](https://nixlab.sh/docs/interfaces.html) (one row per interface: its summary, implementations, switch kind, how, and its VM test if any), generated from the services' and interfaces' own docs fields; linked from [Platform Services](https://nixlab.sh/docs/services.html) and [Choosing the Core](https://nixlab.sh/docs/choices.html). The catalog page's new "Getting started" section shows each entry's `firstSteps`, `notes`, `upgrade` and `data` (`catalog/docs/<name>.nix`), which it didn't read before. `nix run .#fix` keeps all three current; `platform-services-reference`, `interfaces-reference` and their `-docs` checks fail when they aren't.
- **Refused connections on Cilium too:** with Cilium as the pod network and monitoring on, Cilium's agents now serve their metrics (port 9962, opened to Prometheus on the nodes like the exporters' ports), and both flavors scrape them: the light flavor by the agents' annotations, the full flavor by a new ServiceMonitor (`cilium-agent`). A new alert, `NetworkPolicyDrops`, fires when isolation keeps refusing connections on a node (over 3 packets a minute for 15 minutes) and says where to look. `nixlab status` shows each node's count of refused connections since its Cilium agent started, as it shows the last hour's with flannel. Nothing changes without Cilium or without monitoring.
- **One data handover for apps from an image, a NixOS image or a Helm chart:** Jellyfin, Forgejo or Nextcloud from a Helm chart can now carry their data across a runtime switch like Vaultwarden from its image. An app's data is its `volumes`, and on Kubernetes nixlab makes every volume's claim, `<app>-<volume>`, for an image (mounted at its path) and a chart alike (given through one of its values, `existingClaim`; a StatefulSet's generated name works too); both runtimes back each volume up into one restic repository. The takeover on Kubernetes is a Job (`<app>-restore-<hash>`) that runs **before the app's workload exists**, so nothing changes a chart's pods: with Argo CD in a sync wave of the app's before the rest, with Flux in a Kustomization of its own (`<app>-handover`) the app's depends on, and without GitOps the master deploys the app's manifest once the Job is done. Everything else stays: it never starts an app empty while its data may be elsewhere, never restores over data (`NixlabHandoverConflict`), retries, `NixlabHandoverWaiting`/`NixlabHandoverStuck`, `keepOldData` and `fresh`. What an app needs beyond the defaults is in one file, `catalog/handover/<name>.nix` (yours: `handover/<name>.nix` next to your entries, or `apps.<name>.handover`): a chart's `claims.<volume>`, a volume's `subPath`, `owner` and `exclude` (caches, transcodes), `convert` (`handover.sqlite { ... }`, `handover.postgres { ... }`, or your own dump and load, run on the side it leaves and the side it reaches) and `move = { enable = false; reason; }`. The catalog page has a new section, [Data and switching](https://nixlab.sh/docs/catalog.html#data-and-switching): each app's volumes, where each one is on either side, its overrides, and whether it moves.
- **Uptime Kuma runs on Kubernetes from its official image** (`louislam/uptime-kuma`, its slim variant: like its NixOS package, without the embedded MariaDB or Chromium; pinned by tag and digest in `pins/default.nix`, so Renovate and `nix run .#fix` keep it current): in a lab with k3s, `apps.uptime-kuma.enable = true` is enough, no `nixosImage` or `runtime` needed. It starts from the same settings as natively: listening on its port (3001) for the gateway, its database in SQLite (no page asking which database to use). It runs as the image's unprivileged user (uid 1000, no privilege escalation, no capability held; its ping monitors use ICMP sockets, allowed for its group, with `NET_RAW` left in the bounding set only so the image's `ping` can start), reached only through its Service, behind its namespace's isolation, with its data in `/app/data` (`/var/lib/uptime-kuma` natively). `runtime = "native"` still runs it from its NixOS module, and switching between the two carries its data (with per-app backups to S3), checked both ways by a new VM test (`vm-catalog-uptime-kuma`).
- **Uptime Kuma's admin account is made for you:** until it had an account, its page let anyone who reached it create the admin. Now, on both sides, its first start runs it on localhost only, makes the account `admin` with a generated password (`nixlab secrets get uptime_kuma_admin_account_password`), and only then starts it for real: its setup page is never open to others. An install that already has an account keeps it (the password isn't changed). The secret's file is new (`secrets/k8s/uptime-kuma/uptime-kuma-admin-account.yaml`): pushed to `main`, the render workflow generates it, or run `nixlab secrets sync`.
- **Jellyfin runs on Kubernetes from its official image** (`jellyfin/jellyfin`, pinned by tag and digest in `pins/default.nix`, so Renovate and `nix run .#fix` keep it current): in a lab with k3s, `apps.jellyfin.enable = true` is enough, no `nixosImage` or `runtime` needed (the NixOS image it ran as before still works, with `nixosImage = true`, but is no longer the default). It runs as its own unprivileged user (uid 1000, no privilege escalation, no capability held: its `/config` and `/cache` are world-writable in the image), reached only through its Service, behind its namespace's isolation, with its data in `/config` (`/var/lib/jellyfin` natively) and its transcoding cache in `/cache` (`/var/cache/jellyfin` natively, not backed up). `runtime = "native"` still runs it from its NixOS module, and switching between the two carries its data (with per-app backups to S3), checked both ways by a new VM test (`vm-catalog-jellyfin`). GPU transcoding isn't set up on either side (it needs a device plugin or a node's `/dev/dri`, both per-cluster choices): the entry's comments say how to add it, through `apps.jellyfin.kubernetes` (or `apps.jellyfin.native` for its systemd unit's groups). Media from the NAS isn't wired up either: nixlab has no mechanism yet for a pod to mount one of the NAS's shares (a follow-up).
- **Jellyfin's admin account is made for you, like Uptime Kuma's:** its setup wizard let anyone who reached it first make the admin and finish it, with no setting to close it ahead of time. Now, on both sides, its first start binds to localhost only (its own `network.xml`, removed once the wizard is done), drives the wizard through its own REST API to make the account `admin` with a generated password (`nixlab secrets get jellyfin_admin_account_password`), and only then starts it for real. An install that already has an admin account keeps it. The secret's file is new (`secrets/k8s/jellyfin/jellyfin-admin-account.yaml`): pushed to `main`, the render workflow generates it, or run `nixlab secrets sync`.
- **Forgejo runs on Kubernetes from its official Helm chart** (`forgejo-helm`, pinned by version in `pins/default.nix`, so Renovate and `nix run .#fix` keep it current): in a lab with k3s, `apps.forgejo.enable = true` is enough, no `nixosImage` or `runtime` needed (the NixOS image it ran as before still works, with `nixosImage = true`, but is no longer the default). The chart's own default is SQLite, with no bundled PostgreSQL or Valkey to turn off, so it's used as it comes: rootless (its own default), as uid 1000, with no privilege escalation and no capability held, reached only through its Service, behind its namespace's isolation. Its database and repositories sit at the same relative paths under its volume (`/data` on Kubernetes, `/var/lib/forgejo` natively) as the NixOS module's, so a runtime switch carries its data with no conversion, checked both ways by a new VM test (`vm-catalog-forgejo`). The install page is never reachable (`INSTALL_LOCK`, set on every start, as the NixOS module already does): the account `nixlab` (the mirrors' own, an admin) is made with `forgejo admin user create`, the generated password (`nixlab secrets get forgejo_admin_account_password`), the same way on both sides (natively after its unit starts, on Kubernetes in a sidecar next to the main container, looping hourly, which also keeps its single sign-on login source and its pull mirrors current: the chart has no init container of its own to add to). The chart's own admin bootstrap, a second account (`gitea_admin`, with no password unless given one) that it tries to make by default, is turned off: `nixlab` is its only admin, checked by the VM test. Single sign-on reads the same Secret (`app.sso.secretName`) the sidecar mounts itself.
- **Route rules on native apps too:** `routeRules` (full Gateway API HTTPRoute rules) on `nixlab.app` or `nixlab.composeApp` with `runtime = "native"` was refused; now it works on both runtimes. With Kubernetes the gateway gets them as they are; without it, Caddy serves them in Gateway API's precedence, after the site's LAN/VPN allow-list: path matches (`Exact`, `PathPrefix`), `method`, `headers` and `queryParams` (`Exact`), request and response header changes, redirects, URL rewrites (host name and path) and several backends by weight, each a native app. What Caddy can't do exactly as Gateway API says (regular expressions, mirroring, CORS, other `ExtensionRef`s, timeouts, retries, a backend's own filters, a backend that isn't a native app) is refused, naming the app, the rule and what to change, rather than served differently. Both runtimes read the rules from one place (`modules/core/gateway/rules.nix`), and a test checks they route the same paths to the same apps with the same headers and redirects, and runs Caddy against the rules. `routeRules` with `auth = true` is refused on native apps for now. Nothing rendered changes for labs without route rules on native apps.
- **Per-app login on native apps too:** `auth = true` (and `apps.<name>.auth`) now works on apps with `runtime = "native"` instead of being refused. Next to Kubernetes, a native app's route goes through Traefik's login like any app's. Without Kubernetes, Caddy on the gateway's node asks the login (`forward_auth`, after the app's own allow-list) before the app: oauth2-proxy runs there from NixOS' package, at `login.<domain>` (a route of its own, as on Kubernetes: lan, or public once a protected app is), with the same provider (`auth.provider`, `auth.oidcIssuer`), the same Secret (`secrets/k8s/auth/oauth2-proxy.yaml`: `auth_client_id`, `auth_client_secret`, the generated cookie key) and the same rule for who gets in (only `auth.allowedEmails`). Without a session you're sent to your provider; another account it vouches for is refused; if the login is down, the app is unreachable, never open. `auth = true` on a VPN-only native app is refused, as on Kubernetes. Labs without Kubernetes that use it gain the `login.<domain>` name and certificate; nothing else changes. The gateway's parity test now checks both runtimes guard exactly the same hosts and let in the same emails, and a new VM test (`vm-native-auth`) logs in natively: no session, an allowed account, a refused one.
- **An alerts reference, generated from the rules:** the docs' new [Alerts Reference](https://nixlab.sh/docs/alerts.html) lists every alert nixlab defines, by group: its severity, how long it waits (`for`), when it fires in words, its message, what it means and what to do, and where it's loaded and what gives it data (Kubernetes or native, the light or full flavor, the feature behind it). It replaces the hand-kept tables in [Monitoring & Alerts](https://nixlab.sh/docs/monitoring.html). It's made from the rules themselves (`modules/core/monitoring/alerts-page.nix`), so every alert now carries a `summary`, a `description` that says what to do and a `when` annotation (its condition in words): an alert without one fails the check, naming the alert and its file. Your notifications gain those: every alert's `when`, and a `description` for the 34 alerts that had only a summary (backups, Longhorn, certificates, Argo CD and Flux, upgrades, native apps, the essentials and the native nodes' own); nothing else in the rules changes. `nix run .#fix` regenerates the page and a new check (`alerts-docs`) fails when it's out of date.
- **Nextcloud can run on Kubernetes from its official nextcloud/helm chart, opt-in:** `apps.nextcloud.kubernetesSide = "chart"` (a new setting), next to the chart's image pinned to the same release nixpkgs' `nextcloud33` is (natively, and the NixOS image). Its NixOS image stays the default and the fallback (`apps.nextcloud.nixosImage`): not proven enough yet in real use to switch everyone over, as Forgejo's and Jellyfin's charts were. The chart's own admin bootstrap runs with a throwaway password nobody needs; an "ops" sidecar resets the account `admin` to the declared secret (`nixlab_admin_account_password`, the same one the NixOS side uses) once the install is done, the same check the native side's `nextcloud-admin-password` unit does. Its own PostgreSQL, through `nixlab.database` next to the chart (its bundled one, and MariaDB and Redis, are off: nixlab's render refuses a Bitnami image). It runs as the image's own user (www-data, uid 33; the image needs root only to `chown` a fresh volume, which nixlab's claim already is), behind its namespace's isolation, with trusted proxies the gateway's. Switching to it is a fresh install for now (no conversion between its one volume and the native/NixOS-image side's three is written yet): asking for it while Nextcloud has data elsewhere is refused, naming `apps.nextcloud.fresh = true` as the way around it (docs/catalog-entries.md's `move.enable = false`). An entry offering its Kubernetes side this way, without it becoming the default, is new: `meta.kubernetesOptIn = true` (`lib/catalog.nix`'s `hasKube`/`kindOf`), for others to use later the same way. Checked by a new VM test, `vm-catalog-nextcloud-chart` (up through the gateway, an admin login, a restart keeps its data; no switch, `move.enable = false`).
- **A catalog entry's own Secret can carry a literal value too, not only generated or asked-for ones** (`nixlab.appSecrets.<name>.keys.<key>.literal`, `secrets.nix`'s key schema): for a value already known, never a secret itself (a database role's name a chart can only read from the same Secret as its generated password, `nixlab.database`'s new `username` key there). Nothing existing uses it yet besides that.

### Breaking
- **Uptime Kuma as a NixOS image (`apps.uptime-kuma.nixosImage = true`) now runs from its image instead,** on a new volume (`uptime-kuma-app-data`): its data doesn't follow by itself (`nixosImage` is ignored, with a warning). Before updating nixlab, set `apps.uptime-kuma.runtime = "native"` and push, so its data goes to its node (with per-app backups to S3); after the update remove `runtime` and `nixosImage`, and push: it goes on to the image. Without per-app backups, copy its data out of the old pod first (`/var/lib/uptime-kuma`, `kuma.db` above all) and into the new one's `/app/data` after.
- **Jellyfin as a NixOS image (`apps.jellyfin.nixosImage = true`) now runs from its image instead** (`nixosImage` is ignored, with a warning): its volume keeps its name (`jellyfin-var-lib-jellyfin`) and carries over, but its files were owned by the NixOS image's own `jellyfin` user, not uid 1000 (the official image's): the new pod may not be able to write them at first. Before updating nixlab, set `apps.jellyfin.runtime = "native"` and push, so its data goes to its node (with per-app backups to S3, the safe path either way); after the update remove `runtime` and `nixosImage`, and push: the takeover restores it as the image's user. Without per-app backups, `chown -R 1000:1000` its volume yourself before pushing without `runtime` or `nixosImage`.
- **Forgejo as a NixOS image (`apps.forgejo.nixosImage = true`) now runs from its chart instead** (`nixosImage` is ignored, with a warning): its volume keeps its name (`forgejo-var-lib-forgejo`) and carries over, but its files were owned by the NixOS image's own `forgejo` user, not uid 1000 (the chart's rootless image's): the new pod may not be able to write them at first. Before updating nixlab, set `apps.forgejo.runtime = "native"` and push, so its data goes to its node (with per-app backups to S3, the safe path either way); after the update remove `runtime` and `nixosImage`, and push: the takeover restores it as the chart's user. Without per-app backups, `chown -R 1000:1000` its volume yourself before pushing without `runtime` or `nixosImage`. The account the mirrors used, made with an ad hoc password in its data, is now the generated secret `forgejo_admin_account_password` (`nixlab secrets get`): its password changes once, at the next start.

### Under the hood
- **Native hashes are machine-written:** an image follower's source, npm and Cargo hashes are in `pins/lock.json` (`native.<app>`) and its .NET dependencies in `pins/nuget/<app>.<source>.json` (Jellyfin's moved there from `catalog/jellyfin-nuget-deps.json`), written by `nix run .#fix` (each from its fetcher's own build; the .NET ones from the package's `fetch-deps`), which CI runs on every Renovate branch, the weekly `flake.lock` update among them: a nixpkgs bump moves the images following it, an image bump recomputes its native package's hashes. Jellyfin's override now really uses its NuGet dependencies (through `buildDotnetModule`: `overrideAttrs` couldn't change them). The hand-written Renovate rule holding Forgejo's and Vaultwarden's images back is now generated from the catalog, with Nextcloud's.
- **Renovate batches digest-only updates:** a tag's new build (haproxy, nginx, postgres, ...) comes in one pull request a week (`weekly digests`, Monday mornings), still merged by itself once CI passes, instead of one each as they're published. It's written with the update groups by `nix run .#fix`, so homelab repos get it on their next fix (their Renovate branches run it) with nothing to copy.
- **The Gateway API's install is fetched, not committed:** `pins/gateway-api.yaml` (≈1.2 MB) is gone; the gateway's app now fetches upstream's `standard-install.yaml` by the hash `pins/lock.json` has for the pinned release (`releases.gateway-api`), a fixed-output fetch at evaluation, pure-eval safe. `nix run .#fix` and the release's own update (`release:gateway-api`) still write that hash; the `pins` check no longer compares a file (the fetch itself proves the hash), only that the pinned version matches the fetched bundle's own. Parsed exactly as before: the rendered manifests are unchanged.
- **Docs fields, so docs can be generated from them later:** every platform service and interface now carries `docs.summary` (and an interface's `docs.switch = { kind; how; test; }`); a catalog entry's prose beyond `meta.description` (`intro`, `notes`, `firstSteps`, `upgrade`, `data`) lives in a sibling file, `catalog/docs/<name>.nix` (and `<your catalog>/docs/<name>.nix`), merged into `meta.docs` by the catalog loader, never in the entry itself (it's hashed into its NixOS image's tag). `nix run .#new -- catalog-app <name>` now also writes a `catalog/docs/<name>.nix` stub. A new check, `docs-fields`, fails when a platform service or interface lacks `summary`, or an interface lacks `switch`. Nothing generates the docs yet.
- **What tests what, as data (`lib.testIndex`):** a new flake output maps each definition (`catalog/<name>`, `platform/<name>`, ...) to its cheap checks, its VM tests, the source paths whose change affects it, the labs its tests use and the pins it owns; `lib.testCoverage` counts each definition's checks (a definition can say why it has none: `tests.skip`), and `lib.testIndexUnmapped` lists the checks no definition claims yet. It's assembled in `tests/generate/` (also the shared lab cache for the generated tests to come) from `tests/index.nix`, the hand-written checks' definitions (seeded for every catalog entry and the gateway, monitoring, VPN and status page), and the pins from `lib/pin-owners.nix`. It reads names and paths only; a new check, `test-index-lazy`, evaluates it with every way to build a lab replaced by an error.
- **The catalog's cheap checks and a generic VM test are now derived from the catalog itself (`tests/generate/catalog.nix`):** every entry gets a `catalog-<name>-render` check (its NixOS module, with the app on, renders) instead of only the examples a few hand-written tests happened to cover; entries already checked generically by a hand-written one (`catalog-parity`, `catalog-units`, `catalog-state`, `catalog-entry-secrets`, `catalog-docs`, `catalog-reference`, and now `catalog-nixos-images` and `handover-volumes`, both made generic) are registered in `tests/index.nix` for every applicable entry instead of duplicated. A new `test-coverage` check fails when any definition, not only a catalog entry, has no check and no `tests.skip`; catalog entries can now set `tests.skip = "<reason>"` to say why (none of nixlab's own need it yet). Entries with a NixOS module of their own are also grouped, by a stable hash of their name, into at most two generic VM tests (`catalog-<name>-vm-catalog`, sharing one build per group): up through the gateway over HTTPS, surviving a restart, and keeping their data across a runtime switch to Kubernetes. This doesn't replace the hand-written per-app VM tests yet (`tests/vm/catalog*.nix`, `tests/vm/catalog-vaultwarden.nix`, `tests/vm/catalog-uptime-kuma.nix`); those go once the generic one proves itself in CI.
- **The platform's services and the interfaces now have cheap checks derived from their own files too (`tests/generate/platform.nix`, `tests/generate/interface.nix`):** each of the 15 platform services (`platform/<name>`, `platform-<name>-render`) renders with it on, and (where it has an off state of its own) `platform-<name>-leftovers` checks nothing of it is left in the render with it off; each of the 7 interfaces (`interface/<name>`) gets the switch's own VM test registered under it where `docs.switch.test` names one (only `interface/gitops`, `vm-gitops-switch`), and the two Kubernetes backends without a hand-written parity check (`interface/gitops`, `interface/network`) get a new `interface-<name>-all-implementations` check (every implementation provides the module's own `interface`); the five core services already had one by hand (`core-<dir>.nix`'s `coreParity`), registered instead of duplicated. Pins and preloaded VM images (`pins`, `pins-lock`, `vm-images-complete`) and `docs-fields` are registered for every platform service and interface that owns one, instead of duplicated per one.
- **`vars.nix`'s settings and its checks across settings now have cheap checks derived from `modules/vars/options.nix` and `modules/vars/derived.nix` too (`tests/generate/settings.nix`):** every enum and boolean setting (reading the typed options themselves, no lab needed to list them) gets a `setting-<option>-<value>` check, the base lab with it changed still renders; a setting already one of `tests/labs.nix`'s variants (`profile = "single"`, `network.stack = "cilium"`, `kubernetes.enable = false`, ...) reuses it rather than a lab of its own, and three more check the main axes (how apps run, storage, the pod network) pairwise. Every assertion in `derived.nix` that a single `vars.nix` combination can trigger gets an `assertion-<name>-refused` check: the base lab with a minimal change fails with that assertion's message (the same lab-free `typedVars`/`derivedOf` path `tests/unit/validation.nix`'s refusal checks already use). A value that's refused on its own (it needs another setting too, e.g. `ingress.implementation = "cilium"` without `network.stack = "cilium"`), and an assertion over a dynamic list (`wireguardUsers`, `nodes`, `nas.shares`, `sso.clients`, `cloudflare.ddns.records`: not a single settings combination), get `tests.skip` instead, saying why.
- **`nix run .#check` reads `lib.testIndex` from the outside:** `nix run .#check -- affected [<base-ref>]` (default `origin/main`) maps a change's files and its changed pins (`pins/default.nix`, `pins/lock.json`) onto the definitions they affect (`lib/affected.nix`), printing each one's cheap checks and VM tests, plus `lib.testIndexUnmapped`; `--build` builds the affected definitions' cheap checks, one at a time, never a VM test; `--json` for scripts. `nix run .#check -- coverage` prints `lib.testCoverage` as a table, definitions with no checks and no `tests.skip` reason first, and exits non-zero if there are any (not wired into CI yet). Nixlab's own repository only.
- **Renovate bumps pinned releases too (the Gateway API):** nixlab's preset has a regex manager for `releases.<name>` in `pins/default.nix`, reading its GitHub repository's `v<x.y.z>` tags (from `tags`) as the weekly update does: pre-releases and other tags never count, and only a newer version in the same major one is proposed. Its pull request changes `version`; `renovate-fix.yml` then runs `nix run .#fix`, which writes the new hash into `pins/lock.json`. Like the weekly update's `version:<definition>`, it waits for you, grouped with its owner's new image tags (`releases.gateway-api` in `platform/gateway`'s). A release whose tags aren't on GitHub is still the weekly update's alone.
- **A release no longer needs `main` frozen:** the Release workflow's `publish` step tags the merge commit of the release's pull request (or a commit given as `sha`, if it's on `main`'s history), checking that commit's notes, pointers and CI, rather than whatever `main` is by then; the installer images and the upgrade test's pull request follow the tag. Every commit on `main` now runs CI to the end, so the release commit's `ci-ok` isn't cancelled by the next merge.
- **One update per app, the same in Renovate and the weekly update:** everything a definition pins is now one update: a catalog app's images and chart (`update:catalog/vaultwarden`), a platform service's chart with the chart's own images and its other images (`update:platform/longhorn`), merged by itself when its tests pass; its newer image tags and releases (`version:<definition>`) and its new major versions (`major:<definition>`) are updates of their own that wait for you. A pin nobody owns, or several share (flake inputs, test fixtures, alpine, Caddy, PostgreSQL), stays an update of its own. Each update is still tested alone (the render diff and the images' digests pick its VM tests). Who owns what comes from `lib/pin-owners.nix`: catalog entries are read for the images and chart they name, platform services have a small map, and a chart's images follow the chart (it gives way to the test index's `pins` once that exists). `nix run .#fix` writes the same groups into `renovate.json5` as Renovate `packageRules` (nixlab's own and yours), and a new check, `renovate-groups`, says when they're out of date. The separate `chart-images` update is gone: a chart's image with a new build is part of its chart's update. A new workflow, `renovate-fix.yml`, runs `nix run .#fix` on each Renovate branch and pushes the result before the other checks, replacing Renovate's post-upgrade fixup (it also works with the Renovate app, which can't run commands).
- **`nix run .#new` starts a catalog app or a platform service from a skeleton:** `nix run .#new -- catalog-app <name>` writes `catalog/<name>.nix` with every part an entry needs, and `nix run .#new -- platform-service <name>` a module in `modules/k8s/platform/<area>/`, imported, behind its own switch (declared in `modules/vars/options.nix`, read as `vars.features.<name>`); each adds its image's stub to `pins/default.nix` (through the update tool's writer), its CHANGELOG line and, for a catalog app, its place in `vm-catalog-1`. Every decision left is a marked TODO line, and the build refuses the file, naming each one, until none is left (as it refuses the image's stub); a new `unfinished` check catches any left in the repository. Names must be kebab-case and nobody's yet. In a homelab repo, `nixlab new app` is `nixlab new-app`. See [Developing nixlab](https://nixlab.sh/docs/developing.html).
- **The Gateway API is upstream's install, as is:** nixlab deploys the pinned release's `standard-install.yaml` byte for byte (`pins/gateway-api.yaml`), its admission policy included, instead of the CRDs filtered out of it with yq. It's a release like any other: its version in `pins/default.nix`, its hash in `pins/lock.json`, and `nix run .#fix` or its own update (`release:gateway-api`) writes the file; the `pins` check fails unless the file has the lock's hash. The file is committed rather than downloaded when the manifests are built because the render parses it: the CRDs get their sync wave and their protection from pruning, and the bootstraps read them one file each. `pins/gateway-api-crds.yaml` and the update tool's yq step are gone. The policy is kept like the CRDs (never pruned, nor deleted with its app).
- **Pins in two files, like `flake.nix` and `flake.lock`:** `pins/default.nix` holds the decisions (images by tag and digest, Helm charts and releases by version; the only file Renovate edits, in one layout the new `pins-layout` check enforces) and `pins/lock.json` what follows from them (chart and release hashes, the VM tests' images keyed by digest), generated, never edited by hand. They replace `pins/images.nix`, `chart-images.nix`, `chart-images-unpinned.nix`, `test-images.nix`, `gateway-api.nix`, `pins/charts/` and `vm-images.json`; a homelab repo has the same two files, laid over nixlab's. `nix run .#fix` (also `nixlab fix`) writes everything that follows: the lock, the charts' image digests, the VM tests' images, `docs/cli.md`, `docs/catalog.md`, `docs/options/`, the derived values' snapshot, then nixfmt. Every check that finds one of them out of date says to run it, and a new one (`pins-lock`) fails when `pins/lock.json` doesn't match `pins/default.nix`. Renovate reads `pins/default.nix` with one regex manager. Nothing rendered changes.
- **The VM tests' images come from each test's render:** each group of preloaded images in `pins/lock.json` is now every image its test's render makes the cluster pull (containers, init and ephemeral containers, the Prometheus operator's `spec.image`, and image references in a container's environment, args or command, such as Longhorn's `--engine-image`), only some apps' for a test that applies no others, plus the test's own fixtures, declared in `tests/vm/preloads.nix` and exposed as each group's `passthru.images`. The update tool's hand-kept table of tests and apps and its Longhorn image pattern are gone. `vm-images-complete` now checks every group, not just the three bootstrap ones, both ways ("run `nix run .#fix`"). Several tests had been running a pod whose image they didn't preload, left in ImagePullBackOff unnoticed: the internal CA's page (Caddy) in `vm-gateway`, `vm-single`, `vm-auth` and `vm-native-app`, and VolSync and the snapshot controller in `vm-native-app`. `nix run .#update -- apply` now also runs every VM test whose preloaded images an update changes (by digest, from the lock: a pin, a chart's image or a test's fixture), and the tests that preload from the same group.
- **Error messages say how to fix them:** over 50 build and tool errors that only named the problem now also say the fix: a setting naming a node lists your nodes, a misspelled top-level setting or catalog app gets the closest name, an unpinned chart or image points at `pins/default.nix` and `nix run .#fix`, a broken Secret file says which `nixlab secrets` command repairs it, and the tools say what to set in `vars.nix` when a master or a node is missing. A new `errors-say-the-fix` check keeps a sample of each kind that way.
- **A "pure move" refactor PR can prove it changes no build output:** a new, opt-in workflow (`.github/workflows/drv-proof.yml`, `tools/drv-proof.sh`) evaluates (never builds) every flake check's `drvPath` at the PR's base and head and compares them, failing on any unexplained difference, a check on only one side, or an error on only one side. Label a pull request `pure-move` to run it (or dispatch it by hand with explicit refs); 6 checks that take the whole repository tree as their build input (`formatting`, `nextcloud-removed`, `no-cross-imports`, `pins`, `scaffold`, `tool-library-root`) are allowlisted, since a move changes their input hash without changing what they check. Not required by `main`'s ruleset.

### Fixes
- **Nextcloud's chart no longer fails its own permission check on a fresh install:** its data directory is a `subPath` of the same claim as everything else, which kubelet creates itself the first time, as root, at the claim's own mode (`local-path`'s default, 0777, owned by root). Nextcloud's own check then tries to tighten that directory's permissions, fails with `EPERM` (not its owner, no `CAP_FOWNER`), and `status.php` answers 503 forever, failing every probe (one alone never reached that code: added by this PR's Nextcloud work, found testing a fresh install). A new init container, running as root (the only one in this entry that does), gives that directory to www-data before the main container or the "ops" sidecar ever sees it, idempotent so an existing install's directory (already www-data's) is left alone.
- **An app's NixOS image next to another entry's no longer fails evaluation:** the handover's own record of it (`nixlab.handovers.<name>`) never carried its NixOS module (only a native app's did), so the retire step's dynamic state directories, needing it for two such apps retiring from the same node at once, hit a Nix coercion error there (one alone never reached that code: added by this PR's Nextcloud work, found testing its NixOS image next to another's). `modules/apps/catalog.nix`'s NixOS-image fallback now gives the handover the same module a native app's does. A new check, `handover-nixos-image-retire` (`tests/unit/handover.nix`), evaluates Nextcloud's and Jellyfin's NixOS images retiring together.
- **Cilium's manifests render the same every time:** the Cilium chart made a new Hubble CA and server certificate, with random keys, on every render, so labs with `network.stack = "cilium"` saw Cilium's app change on every render and sync. Hubble's TLS is now off: only Hubble Relay uses it, and nixlab turns Relay off; `hubble observe` in the Cilium pod keeps working. Only Cilium labs change.
- **Nodes no longer build and preload the NixOS images of apps pinned to another node:** every Kubernetes node built and loaded every catalog app's NixOS image (`apps.<name>.nixosImage`). Now a node loads the image of an app it can run: every node for an app that isn't pinned (the scheduler may put it anywhere), only that node for one pinned with `apps.<name>.node`. An `apps.<name>.node` that isn't one of your nodes' hostnames is now refused, naming them (the app would run nowhere).
- **Switching the gateway back from Cilium's to Traefik no longer stalls on a Traefik pod without network.** Traefik's pod is created while Cilium's agent restarts (it restarts to turn its Gateway API off), and it could lose its network for good: never Ready, its Service without a backend, Traefik's app Progressing forever, so Cilium's gateway app was never removed. The master's `nixlab-gateway-handover` now waits for Cilium's agent to roll out too, then checks Traefik's pods become Ready: one created before the agent was Ready again, or Running but not Ready for 5 minutes, is deleted once, so its Deployment starts it anew, and the handover waits for it again (still not Ready, the unit fails, saying so, and systemd's reruns check Traefik again until it's Ready, even with nothing of Cilium's left, but never restart a second pod: what it restarted is kept in `/var/lib/nixlab-gateway-handover`). It also removes Cilium's leftover Envoy config for the Gateway (`CiliumEnvoyConfig cilium-gateway-<name>`), which nothing else did. Only labs with Cilium as the pod network and Traefik as the gateway get the changed unit.
- **Removing stale Pi-hole records waits for a Ready Pi-hole:** `nixlab-dns-records` read Pi-hole's records from any Running Pi-hole pod, so while a fresh Pi-hole built its blocklists (Running, not yet Ready) each hourly run failed, noisily (nothing was removed; the next run retried). It now reads only from a Ready pod, and with none Ready it logs "Pi-hole isn't ready yet; next run" and stops there: nothing removed, nothing forgotten from what it remembers, no failure. Only the master's script changes.
- **Per-app backups work without GitOps again:** without Argo CD or Flux, k3s' manifest of every app started with a bare copy of its namespace, while nixlab's Secrets declared the same namespace with VolSync's privileged-movers annotation; whichever k3s applied last won, so the annotation often went and backups of volumes the mover can't read unprivileged failed ("permission denied"). Each namespace now has one manifest writing it: the app that declares it as an object, otherwise the first app in it.
- **A misspelled setting inside a section gets its suggestion when a doubled letter is dropped or added:** `autoUpgrade.alowReboot` now says "did you mean autoUpgrade.allowReboot?" (and `stagerSeconds` staggerSeconds), as the top-level and catalog hints already did; all of them now share one comparison (`lib/strings.nix`).
- **The admin login no longer asks Dex to "Grant access" every time:** oauth2-proxy asked for `approval_prompt=force`, so Dex showed its approval screen at each login to Longhorn, Prometheus or Alertmanager despite skipping it otherwise; it now asks `auto`.
- **The VPN's per-peer firewall is the same on Kubernetes as natively:** the WireGuard pod's chain (`WG-PEERS`) only filtered restricted peers in front of the pod's `FORWARD` accept, while the native chain decided everything, so the two behaved differently. Both now run the same rules in the same chain (`NIXLAB-WG-PEERS`), which decides everything in from the tunnel: replies, admins and each peer's DNS and group networks accepted, everything else dropped. On Kubernetes, an admin can now reach a restricted peer's device through the VPN (its replies were dropped before), as natively and as the docs say; a restricted peer still can't start anything beyond DNS and its group's networks, and nobody loses access. The native VPN's rules don't change. The VPN pod restarts once with the new config.
- **The master's maintenance jobs can't hang:** the backup maintenance (`nixlab-backup-maintenance`: restic check and prune of every repository, the off-site mirror) and the etcd snapshots' metrics (`nixlab-etcd-snapshot-metrics`) had no time limit, so one stuck on a hung S3 connection held its timer forever (a job still running is never started again), silently. Now the maintenance stops after 12 hours (the next day's run carries on; runs stopped day after day show as `BackupMaintenanceNotRecent`), the metrics after 10 minutes, and their rclone calls state their connection and idle timeouts (1 and 5 minutes; restic retries a stuck request after 5). The masters' hourly jobs that call the Kubernetes API get limits too: tidying up after removed apps and Pi-hole's records (`nixlab-leftovers`, `nixlab-dns-records`) 30 minutes, deleting replaced pods (`nixlab-gc-failed-pods`) 10.
- **The status page looks the same natively as on Kubernetes:** natively, Gatus listed the apps ungrouped, under Gatus' own header; on Kubernetes, grouped by namespace under "Status". Both now group the apps by namespace (an app's name, unless it sets `namespace`: apps you put in one namespace are shown together), sort them by host (each monitor's name on the page) and show the header "Status" (the browser tab's title already names your lab). This is decided once, in `modules/core/status/`, for both runtimes, and a test compares what each one's Gatus is given. On Kubernetes nothing changes; natively the page gains its groups and header.
- **The runtime switch never takes an S3 error for "no data":** before an app started on its new side, the takeover took any failure to open a repository whose message ended "Is there a repository at the following location?" for a repository that doesn't exist. restic prints that line for every such failure: S3 refusing the keys (Access Denied), an unreachable endpoint, a timeout. So with S3 briefly unreachable, or after its keys were rotated, an app whose data was still on its other side could be taken for a new one and started empty there, and the two sides' data split. Now only restic's own "repository does not exist" (exit code 10: S3 says the repository's config isn't there) counts as no data. Any other error counts as "can't read", so the takeover waits and then holds, with `NixlabHandoverWaiting` saying why (`marker-unreadable` or `backups-unreadable`). This applies on both sides: the node's units and the Kubernetes init container and retire Job.
- **A handover marker that can't be written is written later, and alerts:** when an app started with its data on its side (a new app, or one from before the runtime switch), a failed write of the marker that says where its data lives was only logged. Nothing wrote it again, so the other side wouldn't know to wait for the data if the app went there later. The app still starts (its data is there), but the run now counts as failed: `nixlab_handover_failed`, so `NixlabHandoverStuck` if it isn't fixed, a status line in `nixlab status` and a retry file, and its next run writes the marker. A repository that can't be created (`restic init` failing) is now reported and fails the run, instead of being ignored. A marker that can't be written after a restore, or after taking back a handover that was never taken, no longer leaves a false conflict that blocked the app's start: the next run restores (or takes it back) again. With an app running natively, its retire Job on Kubernetes gets a new name (its script changed), so it runs once more, which changes nothing: it only hands over data that hasn't been handed over yet.
- **The tools work whatever the nodes' login shell is (fish broke `nixlab upgrade` and others).** ssh hands a remote command to the node user's login shell, and the tools' commands are bash: with fish, `nixlab upgrade` stopped with "couldn't tell over SSH how it upgrades", and every command with `if` or `for` in it (`kubectl` on a master, `etcdctl`, backups, restores) failed the same way. Every command a tool runs on a node now reaches it as a line any shell passes to bash unchanged (the command base64-encoded, decoded and run by bash), so it runs under bash, with its input, output and exit status as before.
- **`nixlab reinstall` sees the node come back:** it asked a master's kubectl whether the reinstalled node was Ready with a `jsonpath=...` argument that reached the master's shell unquoted, a syntax error there, so it never saw it Ready and stopped after 10 minutes with "didn't get Ready", before forgetting its old Longhorn disk. The argument now arrives as one word.
- **The nodes' firewall is nftables, so k3s can no longer break it.** k3s' network policy controller (kube-router) rewrites the whole iptables filter table, which undid the NixOS firewall's changes mid-reload: a reload could fail and leave the firewall stopped, or "succeed" with rules missing. nixlab worked around it with a wrapper that retried the reload up to three times against a copy built in a network namespace. Every node now runs NixOS' nftables firewall (`networking.nftables.enable`), in a table of its own (`inet nixos-fw`) that k3s, flannel, kube-proxy and Podman never touch (they use iptables-nft, so everything is in nf_tables, with no legacy iptables mixed in), and the wrapper is gone. nixlab's own rules are nftables too: the cluster's ports for `lan.restrictClusterPorts`, the NAS, UPS, exporter, native-app, native-VPN and gateway rules (`networking.firewall.extraInputRules`), and the NodePort and container-port guards, now forward chains in tables of their own (`ip nixlab-nodeports`, `inet nixlab-native`). Podman switches to netavark's nftables driver (NixOS' default under nftables). The first switch removes the old iptables chains, so you don't need to reboot. The `iptables` command stays on the nodes, to read k3s' and the native VPN's rules. `nixlab reinstall` opens its netboot port on the serving node with `nixos-firewall-tool` (either firewall backend), no longer an iptables rule. **If you added your own rules** with `networking.firewall.extraCommands` in a node module, they now fail the build (NixOS refuses iptables commands with the nftables firewall): use `networking.firewall.extraInputRules` (nftables syntax) instead.


## v0.36.0: Longhorn fixed, Vaultwarden on Kubernetes, a fresh cluster that doesn't stall

*Released 2026-12-08.*

### Upgrading
- **Your own modules that set `nixlab.routes` or `nixlab.gateway.hosts`:** `nixlab.routes` is gone and `nixlab.gateway.hosts` is now worked out from the routes (read-only), so a module that sets either fails the build, naming its file. Register its route with `nixlab.exposeRoute`, or build it with `nixlab.routeFor` (as `nixlab.webApp` does), instead; the gateway's listener and the status page's monitor follow from that.
- **Vaultwarden as a NixOS image (`apps.vaultwarden.nixosImage = true`):** before updating, set `apps.vaultwarden.runtime = "native"` and push, so its data goes to its node (needs per-app backups to S3); after the update, remove `runtime` and `nixosImage` and push: it moves on to the official image, data included. Without per-app backups, export your vault first (Tools → Export vault) and import it afterwards.
- **Vaultwarden running natively:** update before the node's next reboot, so the vault still in `/var/lib/bitwarden_rs` is carried over.
- **Longhorn on v0.35.0** (its managers restarting with "timed out while waiting for old Longhorn manager pods"): nothing to do. Within about 10 minutes of the master having the new render, the gated Longhorn update applies it, and the managers start again. If you already set the manager's image back to its tag by hand, the same sync makes that permanent.
- **One more sync of `nixlab-secrets`** after the update puts back the namespaces' protection against pruning (Argo CD's namespace metadata had been overwriting it); nothing is deleted or moved.

### New
- **Vaultwarden runs on Kubernetes from its official image** (`vaultwarden/server`, pinned by tag and digest in `pins/images.nix`, so Renovate and `nix run .#update` keep it current): in a lab with k3s, `apps.vaultwarden.enable = true` is enough, no `nixosImage` or `runtime` needed. It starts from the same settings as natively: sign-ups off, the admin page disabled (no admin token), its URL and port (8222), and with single sign-on the client secret read from its Secret as a file. It runs as an unprivileged user (uid 1000, no capabilities), reached only through its Service, behind its namespace's isolation, with its data in `/data` (`/var/lib/vaultwarden` natively). Override it in its own words: `apps.vaultwarden.kubernetes.env.SMTP_HOST = "...";`. `runtime = "native"` still runs it from its NixOS module, and switching between the two carries its data (with per-app backups to S3), checked both ways by a new VM test (`vm-catalog-vaultwarden`).

### Breaking
- **Vaultwarden as a NixOS image (`apps.vaultwarden.nixosImage = true`) now runs from its image instead,** on a new volume (`vaultwarden-data`): its data doesn't follow by itself (`nixosImage` is ignored, with a warning). Before updating nixlab, set `apps.vaultwarden.runtime = "native"` and push, so its data goes to its node (with per-app backups to S3); after the update remove `runtime` and `nixosImage`, and push: it goes on to the image. Without per-app backups, export your vault first (Tools → Export vault) and import it after.

### Under the hood
- **One route list:** every route was registered three times (`nixlab.gateway.exposures`, `nixlab.gateway.hosts` and `nixlab.routes`, with the same condition), and native apps and Grafana built their HTTPRoutes by hand. Now the gateway's registry (`nixlab.gateway.exposures`, which `modules/core/gateway/` reads) is the only one: the Gateway's HTTPS listeners (`nixlab.gateway.hosts`, now read-only) and the status page's monitors are taken from it, and native apps and Grafana use the same route helper as `nixlab.webApp` (`nixlab.routeFor`). `nixlab.routes` is gone, and `nixlab.healthchecks` is declared with the platform (`modules/k8s/interface.nix`) instead of inside the optional status page. Every test lab renders byte for byte the same; nothing deployed changes. Your own modules that wrote `nixlab.gateway.hosts` or `nixlab.routes` should register their route with `nixlab.exposeRoute` (or `nixlab.routeFor`) instead.

### Fixes

- **A fresh Argo CD cluster no longer stalls at the gateway:** the Gateway API CRDs synced in the same wave as the GatewayClass and routes that use them (in `traefik` and `cilium-gateway`), so on a slow cluster some of those failed with "no matches for kind", and Argo CD then waited for the Gateway that did apply instead of retrying: the app and every wave after it never synced. Every app now syncs its CRDs one wave before its other objects (Argo CD waits for a CRD to be served before the next wave; Flux already applied CRDs first).
- **The Argo CD bootstrap no longer waits 5 minutes for nothing:** before Longhorn's first sync it waited for Argo CD's `default` project with `kubectl wait --for=create`, which ran its whole 5-minute timeout even when the project was there. It now polls and goes on as soon as the project exists.
- **A fresh cluster starts syncing with Argo CD minutes sooner.** Its bootstrap created the parent Application as soon as Argo CD was applied, before Argo CD's repo server answered, so the parent's first comparison failed (sync status `Unknown`) and Argo CD tried again only at its next reconciliation, about three minutes later, with every app waiting. The bootstrap now waits for the repo server first.
- **Longhorn's manager runs by tag again: v0.35.0's digest pinning crash-looped it.** v0.35.0 pinned every chart image by digest, Longhorn's manager included, but the manager compares its pods' images with the image it's told it runs (`--manager-image`, a tag) as strings: every manager, itself included, looked like an old one still running, so each waited 10 minutes, exited ("timed out while waiting for old Longhorn manager pods to be fully removed") and started over, on every node. Attached volumes kept working, but nothing new could attach and backups stopped. The manager (and the driver deployer, the same image) now runs by tag, as its arguments name it; Longhorn's other chart images still run by digest. Images that must run by tag are listed with why in `pins/chart-images-unpinned.nix`, and the update tool doesn't pin them. A lab on v0.35.0 recovers by itself once you update nixlab and push: Longhorn's gated sync applies the new render within 10 minutes (its health checks read Longhorn's resources, not the crashing managers), and the managers start.
- **Longhorn updates notice a change to its images' pinning:** the gated Longhorn update applies a render whose digest it hasn't tried yet, and that digest was of Longhorn's objects before nixlab pinned the charts' images by digest. A change to that pinning alone (a digest, or an image no longer pinned) kept the old digest, so the gate reported it "tried already" and didn't apply it. The digest is now of the objects with their images as deployed. Every lab with Longhorn sees a new digest once: the gate syncs Longhorn again at the same version, which changes nothing.
- **`nixlab-secrets` is no longer OutOfSync for good** (Argo CD: `Namespace//nextcloud`, or any namespace holding nixlab's Secrets that is also an app's own; the same for `nixlab-secrets-apps` and your apps' namespaces). Each namespace had two writers: the Namespace object that the Secrets' app declares, and the namespace's own app, whose Argo CD managed namespace metadata rewrote its labels and annotations at every sync (Prune=false among them). Now each namespace has one: the app that declares its Namespace object, or, for a namespace no app declares, Argo CD's metadata on the namespace's own app. The apps whose namespace is declared stop setting that metadata. Argo CD then leaves the namespace alone, and creates it only if it's missing. No namespace changes owner and none is deleted. After the update, `nixlab-secrets` syncs once more: that restores the namespace's `Prune=false,Delete=false`, and it stays Synced. A namespace that one of your apps declares itself is no longer declared by `nixlab-secrets` too (VolSync's annotation goes on your app's Namespace object). nixlab's Secrets in that namespace then sync with yours in `nixlab-secrets-apps`, after your app creates it. Argo CD never prunes the namespace on the way: every nixlab Namespace carries `Prune=false` and `IgnoreExtraneous`. A new check renders a default lab, a catalog-heavy lab and a Flux lab, and fails if a Namespace is declared twice.
- **Switching the gateway back from Cilium's to Traefik no longer stalls Argo CD.** On a lab with Cilium as its pod network, a route created while Cilium's operator still had the Gateway API on could keep Cilium's status entry (`Accepted=False`, `NoMatchingParent`) after the switch. Argo CD's UI route, which comes back with Traefik, is the usual one. Argo CD then showed that app as Degraded for good, so the app-of-apps never finished removing `cilium-gateway`. The master's gateway handover (`nixlab-gateway-handover`) already removes Cilium's leftover Service. It now also waits until Cilium's operator runs without the Gateway API, then removes Cilium's entries from the routes' status. Traefik's entries are kept.
- **Vaultwarden natively keeps its vault across reboots, and backs it up:** on nodes installed before NixOS 24.11 (nixlab's `stateVersion` is 24.05), its NixOS module kept its data in `/var/lib/bitwarden_rs`, outside its kept and backed-up state (`/var/lib/vaultwarden`), so a reboot emptied it. It's now in `/var/lib/vaultwarden` on every node; at its first start after the update, what's in `/var/lib/bitwarden_rs` is brought over (never over data already there; the old directory is renamed `bitwarden_rs.moved-to-vaultwarden`). Update before the node's next reboot to keep what's there.
- **Each alert is defined once:** `NixlabHandoverWaiting`, `NixlabHandoverStuck` and `NixlabHandoverConflict` each had two rules (one for a native node's handover, one for Kubernetes') with the same name and labels, which promtool flags as duplicates (two alerts with one identity). The rules now carry a `side` label, `native` or `kubernetes`, which the native metrics already had, so each alert's two rules are told apart and each alert is defined once. Notifications are unchanged, apart from the new label on the Kubernetes side's. The rules checks now fail on a duplicate rule (`promtool check rules --lint-fatal`) where they only printed it.
- **A renewed certificate no longer takes the VPN-only sites down.** The VPN pod's Caddy (single sign-on, apps with `exposure = "vpn"`) restarted when cert-manager renewed one of its certificates, so every VPN site dropped for up to 10 s. It now reloads gracefully: open requests finish on the old config and new connections get the new certificate. Caddy's admin API, off until now, listens only on a unix socket in its own container (`/tmp/caddy-admin.sock`), which nothing outside that container (not WireGuard in the same pod, not a VPN peer) can reach. If a reload fails, it restarts as before.
- **Pi-hole on Kubernetes is Ready only once it answers.** The chart's readiness check (`curl --silent ... | jq ...`) passed when nothing answered (a pipe's status is jq's, and jq accepts empty input). On a fresh install Pi-hole builds its blocklist before starting its web server, which takes minutes, so it looked Ready early: ExternalDNS for Pi-hole, the next sync wave, then couldn't log in (`connection refused`), crash-looped with a growing back-off of up to 5 minutes, and the LAN records arrived that much later. The check is now `curl -fsS ... | jq -e .dns`, which fails on no answer, an error status or DNS not up yet, so ExternalDNS starts once Pi-hole serves. The liveness check is unchanged (a strict one would restart Pi-hole during that first blocklist build). Pi-hole without Kubernetes is unaffected.
- **The master's maintenance jobs can't hang:** the backup maintenance (`nixlab-backup-maintenance`: restic check and prune of every repository, the off-site mirror) and the etcd snapshots' metrics (`nixlab-etcd-snapshot-metrics`) had no time limit, so one stuck on a hung S3 connection held its timer forever (a job still running is never started again), silently. Now the maintenance stops after 12 hours (the next day's run carries on; runs stopped day after day show as `BackupMaintenanceNotRecent`), the metrics after 10 minutes, and their rclone calls state their connection and idle timeouts (1 and 5 minutes; restic retries a stuck request after 5). The masters' hourly jobs that call the Kubernetes API get limits too: tidying up after removed apps and Pi-hole's records (`nixlab-leftovers`, `nixlab-dns-records`) 30 minutes, deleting replaced pods (`nixlab-gc-failed-pods`) 10.

## v0.35.0: no more workarounds: web UIs on routes, node commands, every secret and restore from your machine

*Released 2026-12-08.*

### Upgrading
In this order:

1. **Settings in `vars.toml` or `vars.yaml`:** write them as `vars.nix` before updating nixlab (below: "Settings: `vars.nix` only").
2. **Update nixlab, then run `nixlab doctor --fix`.** Every setting is now declared and typed: a typo, an unknown setting or an old setting name is an error that names it, where it used to be a warning. `doctor --fix` rewrites the renames it can (`apps.<name>.nixos` → `apps.<name>.native`, `wireguardUsers.<name>.nextcloudUser` → `ssoUser`, `signalProxy.enable` and `telegramProxy.enable` → `apps.signal-proxy.enable` and `apps.telegram-proxy.enable`), commits and pushes them, and says what to change by hand (`nextcloud = { ... }`, `sso.clients.<id>.secretEnv`, an app that sets both names). Then fix what the build still names: among them, on Kubernetes, Forgejo, Jellyfin, Nextcloud, Uptime Kuma and Vaultwarden need `runtime = "native"` or `nixosImage = true`, and an app that calls another app needs `calls` (or `allowFrom`).
3. **Keep a namespace you added things to by hand:** a namespace nixlab made that no app uses any more, with no pod and no volume, is deleted a day later with everything in it (#306). `kubectl annotate namespace <name> nixlab.dev/keep=true` keeps one.
4. **Copy the template's new `.github/workflows/k8s-render.yml` and `ci.yml`** into your repo: the render workflow now generates new Secrets and commits them to `main` (#284). With `main` protected, let `github-actions[bot]` push to it.
5. **Push, then run `nixlab secrets sync` once.** The render workflow generates new Secrets itself; `sync` also adds the ones only your age key can (the render says when), such as Nextcloud's admin account (`nextcloud_admin_account_password`) and, with single sign-on, the admin login's (`admin-login`, `sso-admin-login`, `dex-client-admin-login`). An OIDC client of yours named `admin-login` needs another id.
6. **Old Pi-hole records** of names nixlab no longer routes are removed by themselves (#308), except on a lab of one machine and a lab with `edge.tcp` ports: there, records pointing at the gateway's (or edge proxy's) address stay. Delete those once in Pi-hole's UI.

What to expect: Nextcloud's pod restarts once (a new image tag, #307), and the other restarts listed under Breaking.

New, worth knowing:
- **The platform's web UIs on routes:** `https://argocd.<domain>` (`lan`, its own login), and `longhorn.`, `prometheus.` and `alertmanager.<domain>`, which have no login: behind nixlab's login for the VPN's `admin` group with single sign-on, otherwise for that group over the VPN only, and not routed without the VPN.
- **`nixlab ca`** fetches the internal CA's certificate (or `https://ca.<domain>`).
- **`nixlab logs`, `nixlab backup` and `nixlab restore`** work from your machine; **`nixlab remove-node`** and **`nixlab promote`** replace the manual steps.
- **`nixlab secrets`** covers the nodes' secrets (`secrets.yaml`) too: no more `sops` by hand.
- **`nixlab upgrade`** also covers nodes without the nightly upgrade: with continuous deploys it has comin deploy `main` now and waits for it; with `autoUpgrade.enable = false` the node switches to `main`.
- **`nixlab exec` is removed**, and so is `nixlab move-app` (below).

### New

- **`nixlab restore --storage-class <class> <app>`** (or `<namespace>/<claim>`) moves an app's volumes to another storage class from your machine, after `longhorn.enable` changed. The `VolumeStorageClassChanged` alert and the masters' journal now name it, instead of `sudo nixlab restore` on a master. It's never automatic: it recreates the volumes.

#### `nixlab secrets` covers the nodes' secrets too
No more `sops secrets.yaml` by hand. `nixlab secrets list`, `set`, `get` and `sync` now work on the nodes' secrets (`secrets.yaml`) as on the cluster's. Which ones exist comes from your config: every `sops.secrets` entry your nodes declare for `secrets.yaml` (nixlab's for the features you turned on, and yours in `extraNixosModules`), read from the nodes' configuration when the command runs, plus the disk passphrase while a node has `encrypt`. `list` adds a table of them, set or missing, with the nodes that use each (never a value). `set <name>` asks for it hidden, or reads stdin or a file (`< ~/.ssh/nixlab-cluster`). `user_password` is stored hashed, and `private_ssh_key` must match `clusterSshKey`. `get <name>` prints one. `sync` generates the missing ones that can be: `k3s_token`, `disk_encryption_passphrase`, `ups_password`, `nas_password_<user>`. Replacing the k3s token or the disk passphrase asks first, since the cluster and the disks keep the old one (`--force` in a script). A name your config doesn't declare is refused. A change is committed and pushed (`--no-commit`: not), and the command names the nodes that use it, which get it at their next upgrade (`--apply`: `nixlab upgrade` now). The NAS, UPS, Tailscale and encryption guides use it. See [The nodes' secrets](https://nixlab.sh/docs/secrets.html#the-nodes-secrets). **Upgrading:** nothing to do.

#### The platform's web UIs on routes, safely; the internal CA as a download
No more `kubectl port-forward` to look at the platform: Argo CD's UI is at `https://argocd.<domain>`, Longhorn's at `https://longhorn.<domain>`, Prometheus' and Alertmanager's (both monitoring flavors) at `https://prometheus.<domain>` and `https://alertmanager.<domain>`. Each has a setting, `gitops.ui`, `longhorn.ui`, `monitoring.prometheus.ui` and `monitoring.alertmanager.ui`, with `enable`, `exposure` and `vpnGroups`.
- **Argo CD** has its own login: `lan` by default. Its server now speaks plain HTTP behind the gateway (`server.insecure`).
- **Longhorn, Prometheus and Alertmanager have no login** (Longhorn's UI can delete volumes and backups, Alertmanager's silence alerts). With single sign-on (`sso.enable`, with Traefik) they're on `lan` behind nixlab's new login: oauth2-proxy at `https://admin-login.<domain>`, a client of Dex, letting in only the `admin` group's VPN users (log in over the VPN once; the session then works from the LAN too); an identity an admin shares with a non-admin device is left out, with a warning. Without it, they're `vpn` for the `admin` group only, and without the VPN, not routed. `exposure = "public"` for them is refused unless they're behind the login (`login`).
- Through the tunnel, where `lan` can't be enforced, and with Cilium's gateway without `lanGatewayIp`, they all default to `vpn`.
- **The internal CA** (no Cloudflare): `https://ca.<domain>` (`certManager.caPage`, `lan`) downloads its certificate and says how to trust it on macOS, Windows, iOS, Android, Linux and Firefox; **`nixlab ca [--out <file>]`** fetches it over SSH (natively, the gateway's Caddy's root), with its SHA-256 fingerprint. Both only ever serve the public certificate, never a key.

See [The platform's web UIs](https://nixlab.sh/docs/services.html#the-platforms-web-uis). **Upgrading:** with single sign-on, the login's generated secrets (`admin-login`, `sso-admin-login`, Dex's `dex-client-admin-login`) are new files the render workflow generates on your next push (or `nixlab secrets sync`). An OIDC client of yours named `admin-login` needs another id.

#### Longhorn updates apply themselves when it's safe; the first Longhorn sync is checked
A new Longhorn render (Renovate's chart bump, an upgrade, changed settings) used to sit OutOfSync until you synced it by hand. Now the primary master looks every 10 minutes (`nixlab-longhorn-update.timer`, with `longhorn.autoUpdate`, on by default) and applies it only when it's a safe step: a patch release or exactly one minor version up from the running Longhorn (never a major change or a downgrade), with every volume healthy or detached and no rebuild or engine upgrade running. Otherwise it holds and says why (`/var/lib/nixlab-longhorn-update/status`, `journalctl -u nixlab-longhorn-update`). It syncs the revision the root `apps` object was synced to (Argo CD: an operation on the Application; Flux: the suspended Kustomization reconciled once, then suspended again) and waits for the result. New textfile metrics `nixlab_longhorn_update{state="pending|held|applied|failed",reason}` and alerts `LonghornUpdateHeld` (held for a day, with what to do: e.g. bump the chart one minor version at a time) and `LonghornUpdateFailed` (a failed sync isn't retried for the same render). The render carries Longhorn's version and a digest of its objects as annotations on its Application (Flux: Kustomization), `nixlab.dev/longhorn-version` and `nixlab.dev/longhorn-render`. `longhorn.autoUpdate = false` keeps syncing by hand. See [Longhorn upgrades](https://nixlab.sh/docs/services.html#longhorn-upgrades).
- **The bootstrap checks Longhorn's first sync:** Argo CD's waits until the Application is Synced with its objects there, starting the sync again when it fails; Flux's waits until Longhorn's manager runs. A bootstrap that stopped after creating `apps` but before Longhorn synced (its early exit looked only at `apps`) now finishes that at its next run: the early exit also needs Longhorn to have synced once (Argo CD: the Application's sync history; Flux: Longhorn's recorded version).

#### Generated Secrets fill themselves in; only values from elsewhere are asked for
Turning on single sign-on, a database, a login, monitoring or a catalog app with a generated password no longer fails the render until you run `nixlab secrets sync`. The render workflow (`template/.github/workflows/k8s-render.yml`) now runs **`nixlab secrets sync --generated-only`** before rendering: for every Secret file that doesn't exist yet, it generates the values that need nobody (passwords, both halves of the WireGuard key pair, client secrets, fixed defaults), with the same code as `sync`, encrypts the file for the public age keys in `.sops.yaml` (no private key on the runner; the values stay in its memory, never on a command line or in the log), commits it to `main` as `chore(secrets): generate <names> [skip ci]` and renders that commit. Your repo's CI check generates them for its own run, without committing, so a pull request turning something on passes. Values from elsewhere (tokens, credentials) are never generated: the run's summary lists the missing ones with their hints, and the render's message now gives each one's hint with its `nixlab secrets set` command. A missing generated key says it's generated on your next push, or, when only your key can add it (a file that exists, a value already in another Secret), to run `nixlab secrets sync`. Single sign-on's clients now give Dex its copy of each secret in a Secret of its own, `dex-client-<id>` in the VPN's namespace, so turning SSO on or adding a client only makes new files; labs from before keep Dex's copies in `wireguard-secrets`. See [Generated Secrets appear by themselves](https://nixlab.sh/docs/secrets.html#generated-secrets-appear-by-themselves). **Upgrading:** copy the new `.github/workflows/k8s-render.yml` and `ci.yml` from nixlab's template into your repo; with `main` protected, let `github-actions[bot]` push to it.

#### `nixlab logs`, `nixlab backup` and `nixlab restore`, from your machine
- **`nixlab logs <app|node> [unit]`**: an app's logs wherever it runs (on Kubernetes all its containers, natively its service's journal on its node), or a machine's errors since boot or one unit's journal. `-f` follows, `--since 1h` starts there.
- **`nixlab backup <app>`** (or `--all`) and **`nixlab restore <app>`** (`--as-of <time>`, or `--all --as-of <time>`): per-app backups and restores without SSH or sudo on a master, on Kubernetes or natively alike. A native app is restored on its node by the new `nixlab-restore-app`, from the same repositories its backups and the runtime switch use.
- **`nixlab restore --db`** goes back to a database dump: `--db nextcloud` (its dumps restored first with `--as-of`), or `--db <namespace>/<name>` for a `nixlab.database`. Nextcloud now runs `maintenance:repair` and `maintenance:data-fingerprint` by itself after any restore of its database, so sync clients re-check their files.
- The node commands (`sudo nixlab backup-now`, `restore`, `restore-all`, `restore-db` on a master) stay, but the docs now use these.

#### Commands commit and push what they change; add-wg-user writes vars.nix
The commands that change your repository finish the job instead of ending with "now commit and push" or "paste this into vars.nix": `new-app`, `add-node`, `replace-node`, `install` (the hardware config it reads), `rekey` and `add-wg-user` commit exactly the files they changed (nothing else you staged, and no file that already had changes of yours: they say so) and push them to the branch's upstream. Without a remote, or when the push fails, they say how to push and keep the commit; `--no-commit` leaves both to you, and `new-app` asks first in a terminal. `nixlab add-wg-user <name> [--group <group>] [--ip <address>]` now writes the user into `wireguardUsers` itself (refusing, with nothing changed, a user who's already there or a layout it doesn't know), runs `nixlab secrets sync` (or `init`) when the keys need it, and prints the client config with a QR code to scan, saved as `./<name>.conf`; `--show <name>` prints it again and `--remove <name>` takes the user out of `vars.nix` and the secrets. The tools also run from any folder of the repository, and `sh nixlab.sh doctor` runs `nixlab doctor` after saying how it runs. See [VPN Users](https://nixlab.sh/docs/wireguard.html#adding-a-user).

#### `nixlab remove-node`, `nixlab promote`, `status --offline`, waking sleeping nodes, `doctor --fix`
- **`nixlab remove-node <node>... [--poweroff]`** takes machines out of the lab: from another master it cordons the node, has Longhorn move its replicas to the other nodes, drains it (evictions respect PodDisruptionBudgets), waits for the volumes to be healthy, and deletes it from the cluster and Longhorn, stopping k3s on it. Masters go one at a time, each while the others are still up. It checks that each master left etcd (its member list one shorter), uses `etcdctl member remove` if deleting the node didn't do it, and waits for the API to be healthy before the next. Masters now have `etcdctl` for this. It then removes its entry from `vars.nix` and its `hosts/<hostname>/`, and commits and pushes that. It refuses the last master, a master that would leave an even number of them (etcd), a node your settings still name (it shows the lines), and a node running apps natively or a core service. It asks you to type the node's name (`--yes` doesn't), and `--dry-run` shows the steps. A failed step stops it with the node cordoned, and running it again goes on from there. It replaces the manual steps under [Removing a node](https://nixlab.sh/docs/adding-nodes.html#removing-a-node).
- **`nixlab promote <worker>...`** turns workers into masters. It sets `master = true` (and `clusterInit` on the master the cluster grew from), commits and pushes, upgrades the masters, then drains, deletes, upgrades and waits for each worker until it's a Ready control-plane node, with Longhorn restarted on it and its volumes healthy. It refuses an even number of masters, so from one master you promote two workers at once. It replaces the procedure under High availability.
- **`nixlab status --offline`** (or `--routes`, `--json`) prints the routes table from your repository, without SSH. `nixlab routes` still works and prints the same.
- **Sleeping nodes are woken:** `status`, `upgrade`, `logs`, `remove-node` and `promote` send a Wake-on-LAN packet to a node with `wakeOnLan` that doesn't answer over SSH, say "waking ...", wait for it (`NIXLAB_WAKE_TIMEOUT`, 5 minutes by default) and go on.
- **`nixlab doctor --fix`** makes the fixes doctor knows itself and says what it changed. It turns the leak guard on, creates missing keys and secrets (including a generated secret a newer setting needs, such as the disk passphrase after `encrypt = true`), creates missing generated Secrets (`nixlab secrets sync --generated-only`), and rewrites settings a release renamed: `apps.<name>.nixos` → `native`, `wireguardUsers.<name>.nextcloudUser` → `ssoUser`, `signalProxy.enable`/`telegramProxy.enable` → `apps.<proxy>.enable`. It rewrites one only when the change is unambiguous and the result checks out; otherwise it says what to change (an app that sets both names, `nextcloud = { ... }`, `sso.clients.<id>.secretEnv`). What it changed is committed and pushed (`--no-commit`: not). `doctor` alone now also lists those settings and the missing Secrets.
- **`nixlab start` is the way in:** `nixlab init` leaves `nixlab help` and the docs' tables. It still works, as the command that repairs a repo's keys and secrets (`doctor --fix` runs it), and its closing words now point at `start` and `add-node`. The manual way creates keys and secrets with `nixlab doctor --fix`.

#### Without Kubernetes: choose which machine runs each core service
In a lab without Kubernetes the core services were fixed to the first master. Now each can run on a node of your choice, by its key in `nodes` or its hostname (default: the first master, so existing labs don't change): `gateway.node` (Caddy with every app's route, the status page, DDNS and the tunnel's client), `pihole.node`, `vpn.node` and `monitoring.node` (Prometheus and Alertmanager). What points at a service follows it: VPN clients' DNS is Pi-hole at its node's address (the VPN server's address when both share a node), Pi-hole's records and the apps' firewalls point at the gateway's node, the exporters accept the monitoring node only. A node that isn't one of yours is refused with the setting's name; one set for the gateway, Pi-hole or the VPN needs its fixed address; VPN-only apps need the VPN and the gateway on one node. With Kubernetes the settings are ignored, with a warning. `nixlab status` lists which node runs each, and `vm-no-kubernetes-multi` runs Pi-hole on the worker. See [Placing the core services](https://nixlab.sh/docs/without-kubernetes.html#placing-the-core-services).

#### Switching an app between Kubernetes and native takes its data along
`nixlab move-app` was removed for being a command to run; now changing `runtime` (`apps.<name>.runtime`, or a `nixlab.app`'s) and pushing is enough: the lab converges and the app's data follows. See [Switching an app between Kubernetes and native](https://nixlab.sh/docs/catalog-entries.html#switching-an-app-between-kubernetes-and-native).
- **One set of backups for both runtimes:** native apps' restic backups now go into the same repositories as Kubernetes' (one per state path, named after its volume, `stateMap` giving its path there), with each path's contents at the snapshot's root as VolSync's: either runtime restores the other's backups (Breaking, below).
- **The side the app leaves hands its data over** while it still has it: on Kubernetes a Job next to the app's kept volumes (`<app>-handover-<hash>`, in VolSync's image), natively a unit on its former node (`nixlab-handover-retire-<app>`, or the NAS node for data on the NAS). A final snapshot per path, a marker next to the repositories (`<namespace>-<app>.handover`) naming them, and the paths stamped so it's handed over once.
- **The side it reaches takes it over before the app starts:** an init container in the app's pod, or a unit the app's unit requires (`nixlab-handover-<app>`), restoring into the app's paths (a `DynamicUser`'s too), only when they're empty. With its paths empty and the data maybe elsewhere (the marker points to the other side, backups but no marker, or S3 can't be read to tell) it waits for the other side and never starts the app empty: after 30 minutes it holds, saying why (`NixlabHandoverWaiting`, with the reason), and goes on looking, less often, until the data comes (or `fresh = true`).
- **Nothing is restored over data:** data of its own where a handover waits is a conflict: the app doesn't start, nothing is overwritten, `NixlabHandoverConflict` fires, and the docs say how to choose a side. The side left keeps its copy (`apps.<name>.keepOldData = false` deletes it once taken over); a copy from before is set aside, not overwritten, when the app comes back.
- **The build can't know an app's history,** so both steps are always there and act only when their conditions hold. An app that can run either way without per-app backups to S3 gets a warning that switching it won't carry its data; `apps.<name>.fresh = true` says each side starts with what it has. An entry that can't carry its data (`move.enable = false`) is refused on its non-default side unless `fresh = true`.
- **Visible:** `nixlab status` lists handovers in progress (a takeover waiting or failing, a retire Job not done, a node's step), new alerts `NixlabHandoverWaiting` (waiting 30 minutes, with the reason), `NixlabHandoverStuck` (a step that keeps failing, a failed retire Job) and `NixlabHandoverConflict`, textfile metrics `nixlab_handover_waiting` (with `reason`), `nixlab_handover_conflict`, `nixlab_handover_failed`.
- **Every step finishes or is tried again:** a failed native step is restarted by systemd (30 seconds to a minute later, then up to every 10 or 15 minutes; the takeover's success then starts the app); the retire Job is tried 6 times, never runs past 6 hours, and is deleted a day after it finished and run again by the GitOps controller (a done one does nothing). A new VM test, `vm-runtime-switch`, switches an app to native and back through MinIO.

#### Apps are isolated from each other: default-deny network policies
Inside the cluster, any pod could reach any app's Service and database, so an app that was broken into could move on to the others; `exposure` only protects apps from the outside. Now every namespace an app helper renders an app in (`webApp`, `app` and `composeApp` on Kubernetes, `chartApp`, `database`, catalog apps on Kubernetes, the status page, the login) gets a NetworkPolicy, `nixlab-isolation-<app>`, that denies ingress to all its pods but from what reaches the app: its own namespace (its database, sidecars, a chart's components, backups), the gateway (`gateway-system`, when it routes the app or with `edge.tcp`; with Cilium's gateway a CiliumNetworkPolicy lets in Cilium's `ingress` identity), the VPN's Caddy (`exposure = "vpn"`), the status page, monitoring, and the namespaces in the new `allowFrom` (`apps.<name>.allowFrom` for catalog apps). The kubelet's probes come from the node and pass on both network stacks. Opt out per app with `isolation = false` (`apps.<name>.isolation`), or for the lab with `networkPolicies.enable = false`. Outgoing traffic isn't restricted yet. See [Apps are isolated from each other](https://nixlab.sh/docs/adding-charts.html#apps-are-isolated-from-each-other).

#### Isolation that doesn't get in the way: automatic allows, calls, and seeing what's allowed
Default-deny made new apps harder: a chart's webhook, a LoadBalancer Service, an app calling another each needed a workaround, and a refused connection just timed out. Now (modules/k8s/isolation.nix, reading the whole render):
- **Automatic allows**, as policies of their own next to the Service they're for (`nixlab-isolation-webhook-<service>`, `nixlab-isolation-lb-<service>`, annotated `nixlab.dev/allows`), selecting its pods, on its target ports only, for any object rendered into an isolated namespace (an app's, a chart's, raw manifests): a ValidatingWebhookConfiguration, MutatingWebhookConfiguration, APIService or CRD conversion webhook pointing at a Service there lets the nodes in (the API server calls it from a master: with flannel the LAN and the pod network, where the nodes' flannel addresses are; with Cilium a CiliumNetworkPolicy from the `kube-apiserver`, `remote-node` and `host` entities); a LoadBalancer or NodePort Service with `externalTrafficPolicy` Cluster (the default) lets anyone in (its traffic arrives with a node's address; that's what such a Service already means). `chartApp` namespaces stay isolated: charts work as they come.
- **`calls`**: an app names what it connects to (`calls = [ "postgres" ];`, `apps.<name>.calls` for catalog apps), and each of those lets it in: the dependency is written once, on the caller. **`allowFrom` takes app names** (their namespace) as well as namespaces. A name that's neither an app nor a namespace stops the render, with the apps there are.
- **Visible:** `nixlab routes` ends with each app namespace's isolation (on/off) and who gets in (gateway, VPN, status page, monitoring, apps by name, the automatic allows). With flannel, every connection the policies refuse is in the node's journal (`journalctl -t ulogd`: ulogd reads what k3s' kube-router already logs), and `nixlab status` counts the last hour's per node; with Cilium, its agent's `hubble observe --verdict DROPPED`. `vm-gateway` checks `calls` and the log.
See [Apps are isolated from each other](https://nixlab.sh/docs/adding-charts.html#apps-are-isolated-from-each-other).

#### Backups the cluster can't delete; the control plane off-site
- **etcd snapshots to S3** (`backups.etcd`, on by default): with backups going to S3 and embedded etcd (every profile but `single`), every master snapshots the control plane into the backup bucket under `<path>/etcd`, every 6 hours, keeping 28 each. The settings and keys go in `/etc/rancher/k3s/config.yaml.d/` (root only), so `k3s etcd-snapshot` uses them too. **`nixlab restore-etcd [<snapshot>]`** on a master brings the cluster back from one (`k3s server --cluster-reset --cluster-reset-restore-path`). Before, only local snapshots existed: a lost master disk meant a new cluster.
- **`backups.appendOnly`**: the cluster's S3 key (`backup_s3_*`) no longer needs delete rights. VolSync's restic only backs up (no forget, no prune), native apps' restic too, and the off-site copy only adds (`rclone copy`). Pruning, with `backups.apps.retain`, and mirroring the off-site copy's deletions move to the master, with a second key, `backup_prune_s3_*`, kept in `secrets.yaml` (the cluster never gets it). Refused with Longhorn on an S3 target (it prunes its own backups).
- **`backups.immutable.days`**: Object Lock on the bucket, documented per provider (AWS, B2, MinIO, Wasabi; R2's bucket locks and why they don't fit restic and Longhorn); the off-site copy sets each upload's retention.
- **A nightly backup check on the master** (`nixlab-backup-maintenance`, `backups.maintenance.schedule`): `restic check` and a snapshot count for every repository, the off-site copy's object count, with alerts: `BackupRepositoryCheckFailed`, `BackupSnapshotsDropped`, `BackupOffsiteShrunk`, `BackupPruneFailed`, `BackupMaintenanceFailed`, `BackupMaintenanceNotRecent`, and `EtcdSnapshotOffsiteNotRecent` (hourly).
- **`nixlab secrets` handles values for the nodes only**, in `secrets.yaml` (the prune key): `list`, `sync`, `set` and `get`.
- docs/backups.md: what protects backups from what, key scoping and Object Lock per provider, restoring the control plane.

#### Every pin in one place: pins/
Every version nixlab pins is now in `pins/`: the images it runs itself in `pins/images.nix` (each by tag and digest, read as `nixlab.images.<name>`), the Helm charts in `pins/charts/` (moved from `modules/k8s/charts/`), and the VM tests' own images in `pins/test-images.nix`. Before, images were written into a dozen modules, the catalog and the tools, and `nix run .#update` only refreshed the digests under `modules/` and `lib/`, so the catalog's and the tools' pins were never refreshed. A new check, `pins`, fails on an image reference or digest anywhere else. Nothing you render changes.

- **Pi-hole is pinned by digest too**, and the VM tests' preloaded images moved to `pins/vm-images.json` (from `tests/vm/images.json`).

#### NixOS images: real systemd in the pod, as an explicit fallback
A catalog app without a Kubernetes deployment of its own (no chart or image: today every nixlab entry but the proxies) can run on Kubernetes as a **NixOS image**, if you allow it per app: `apps.<name>.nixosImage = true`. Its NixOS configuration (the entry's, with your `apps.<name>.native`) is built on your nodes into an image whose entrypoint is systemd, so every unit runs as natively: real timers, `Restart=`, ordering, conditions, socket activation, credentials, tmpfiles, and the units' own seccomp and capability settings. See [NixOS images](https://nixlab.sh/docs/catalog.html#nixos-images).
- **No pod privileges:** the default capabilities, `allowPrivilegeEscalation: false`, the RuntimeDefault seccomp profile. What systemd needs is a writable cgroup of its own (a private cgroup namespace: it can't raise its limits): a containerd runtime `nixlab-systemd` with `cgroup_writable` (a k3s drop-in on every Kubernetes node) and the RuntimeClass of the same name.
- **The pod:** a terminal (the journal goes to `kubectl logs`), `/run` (in memory) and `/tmp` emptyDirs, 60 seconds to stop (systemd stops on SIGRTMIN+3), the app's health path as startup and liveness probes (a dead service restarts the pod), its data at the same paths as natively, single sign-on as before (the internal CA's bundle reaches every unit through `systemd.globalEnvironment`).
- **Visible:** the catalog page's Runs column says `kubernetes (NixOS image)`, `nixlab status` and `nixlab routes` say `kubernetes (NixOS image)`, the Deployment has the label `nixlab.dev/kind: nixos-image`.
- **Refused at build time, naming the unit and the setting** (they need a mount namespace): `DynamicUser`, `TemporaryFileSystem`, `BindPaths`/`BindReadOnlyPaths` onto another path, `RootDirectory`/`RootImage`, `MountImages`, extensions. `PrivateUsers` is turned off. Uptime Kuma gets a static user in its NixOS image for that (natively it keeps nixpkgs' `DynamicUser`). A new check, `catalog-nixos-images`, builds every such entry's image configuration; a new VM test, `vm-nixos-images`, runs Forgejo this way on k3s.

#### Nightly upgrades: one node at a time for real
The nightly upgrade was "one node at a time" only by the clock: each node started `spacingMinutes` after the one before, whether that one had finished, worked or come back, and nodes rebooted without moving their pods first. A slow build or a bad commit could take several nodes down at once. Now, with Kubernetes (see [One node at a time, for real](https://nixlab.sh/docs/updates.html#one-node-at-a-time-for-real)):
- **Each node waits for the ones before it** to have upgraded, be Ready and be schedulable again (up to `autoUpgrade.waitMinutes`, 120; after that it skips the night), then **builds the same commit** they did: one commit goes down the order, and no node gets ahead of the ones before it.
- **A failed upgrade stops the rollout:** the nodes after it don't upgrade until it succeeds (new alert `NixlabUpgradeHeld`). `nixlab upgrade --force` upgrades anyway; `nixlab upgrade -- <node>` upgrades that node alone, to `main`.
- **Drain before a reboot:** a node that needs a reboot cordons itself and evicts its pods (respecting PodDisruptionBudgets) first, and uncordons itself once it's back and Ready. Pods that don't leave within `autoUpgrade.drainMinutes` (15) cancel the reboot (the new system starts at the next boot). Longhorn's `node-drain-policy` is now set explicitly to `block-if-contains-last-replica` (its default), so the node holding a volume's last replica doesn't go.
- **Visible:** each node's state is the annotation `nixlab.dev/upgrade` on its Node object; new textfile metrics `nixlab_upgrade_held`, `nixlab_upgrade_waiting` and `nixlab_upgrade_skipped_runs`, and the alert `NixlabUpgradeSkipped` (3 runs in a row).
- Nothing new to set up: a node uses its own kubelet credentials (a node may change its own Node object and evict its own pods) and k3s' controller credentials to read the others. Without Kubernetes, and with continuous deploys, upgrades stay staggered by time.

#### A node switches by itself when a catalog image it needs is missing
A catalog app running as a NixOS image uses an image each node builds when it switches, but the render reaches the cluster first: a newly enabled or changed app used to wait for the nightly upgrade (or `nix run .#upgrade`). Now, in nightly mode with Kubernetes, every node checks its own pods every 3 minutes (`nixlab-image-upgrade.timer`, with its own kubelet credentials), and when one waits for an image of the catalog's (`ErrImageNeverPull`, `ErrImagePull` or `ImagePullBackOff` on `docker.io/nixlab-catalog/...`), it upgrades to `main` at once. See [A missing catalog image switches the node](https://nixlab.sh/docs/updates.html#a-missing-catalog-image-switches-the-node).
- **Targeted:** it doesn't wait for the nodes before it, builds `main` as it is, and only switches (a new kernel waits for the nightly reboot). A held rollout (a node before it failed) still stops it. Its record on the Node object keeps the last nightly start, so the nightly rollout goes on in order as before.
- **At most once per commit of `main`**, never while an upgrade runs. A failed run is tried again 5 minutes later, then doubling up to every hour (`NixlabUpgradeFailed` at once; after 3 failures in a row `NixlabImageSwitchFailing`, naming the node and the image).
- **Trade-off:** the node switches to all of `main`, so other changes you pushed reach it mid-day too (a switch, no reboot). `autoUpgrade.imageSwitch = false` turns it off.
- `nixlab status` says so next to a NixOS image not on its node yet (or, with `imageSwitch = false`, to run `nix run .#upgrade`); `NixlabCatalogImageMissing` (15 minutes) now means that switch failed or is off.
- New textfile metrics: `nixlab_image_upgrade_triggered_total`, `nixlab_image_upgrade_last_timestamp_seconds`, `nixlab_image_upgrade_last_commit`, `nixlab_image_upgrade_failures{image}`.

#### Catalog entries v2: a real Kubernetes side, per-runtime overrides, your own entries (#225)
A catalog entry can now have a **Kubernetes side of its own**: its official image (through `nixlab.webApp`) or its upstream Helm chart (through `nixlab.chartApp`, a pin in `charts/`), next to its NixOS form, with the same defaults. nixlab applies the platform's part itself (host, exposure, VPN groups, login, single sign-on, health path, volumes from the native state and their backups), so an entry doesn't repeat it. An entry without one runs on Kubernetes as a NixOS image, when allowed (below). No app in nixlab's catalog uses it yet. See [Writing a catalog entry](https://nixlab.sh/docs/catalog-entries.html).
- **Overrides per runtime, each in its own words:** `apps.<name>.native` (NixOS settings) and `apps.<name>.kubernetes` (Helm values for a chart, `nixlab.webApp` arguments for an image). An override for the side an app doesn't run on is kept and warned about at build time.
- **nixlab's settings for an app are typed:** an entry's `settings` are module options with explicit defaults (`apps.forgejo.mirrors`, `apps.nextcloud.dataSize`), type-checked in `vars.nix` and listed in the Settings Reference and on the catalog page.
- **Your own entries:** `catalog/<name>.nix` in your repo (mkFlake's `extraCatalog`, picked up by itself), in nixlab's format, win over nixlab's of the same name. The template has a commented example.
- **`stateMap`** says where an app's data is on each side (and `migrate`, or `move.enable = false`, for data that differs), for the declarative runtime switch coming next; it's in the render's data for the tools.
- **The catalog page and `nixlab status`** say what an app runs on Kubernetes: `chart`, `image` or `NixOS image`. A new check, `catalog-parity`, requires every entry with both sides to declare the defaults they share, and checks they match.

#### Catalog entries declare their secrets; Nextcloud's admin password is one
- **`secrets` in a catalog entry** (`secrets.admin-account.password.generate = 24;`): each is the Secret `<app>-<secret>` in the app's namespace, in a file of its own (so the render workflow generates it on the next push, like the platform's), each key a value named `<app>_<secret>_<key>` for `nixlab secrets get`, `set` and `list` (or a value you set, by its name). The entry's NixOS form reads it from `app.secretFiles.<secret>.<key>`, wherever it runs: on Kubernetes the Secret mounted in its pod (`/nixlab/secrets/<secret>/`), natively sops-nix's copy on its node (`/run/secrets/nixlab-<app>-<secret>-<key>`); root's only, for `LoadCredential`. A new value restarts the pod, or natively the app's main unit. See [Catalog entries](https://nixlab.sh/docs/catalog-entries.html#secrets).
- **Nextcloud's admin password** is now one: `nixlab secrets get nextcloud_admin_account_password` (it was made by a unit at the first start, in `/var/lib/nextcloud/admin-password` inside the app). An install from before keeps working: at every start, after Nextcloud's setup, an admin password that isn't the secret's is set to it (`occ user:resetpassword --password-from-env`, never logged), and the old file is deleted. The secret's file is new (`secrets/k8s/nextcloud/nextcloud-admin-account.yaml`): pushed to `main`, the render workflow generates it, or `nixlab secrets sync` now; until then the app waits for it. (A `secrets/k8s/nextcloud/nextcloud-admin.yaml` left from the built-in Nextcloud is another file, not used.) Nextcloud's NixOS image gets a new tag: its pod restarts once.

#### A removed app leaves nothing behind, and no alert firing for good
Turning an app off left its volumes, namespace, backups and Pi-hole record in place, and Argo CD showed the app it came from OutOfSync (`ArgoAppOutOfSync` firing) for as long as a kept object lived. Now:
- **No app stuck OutOfSync:** every object Argo CD keeps (`Prune=false`: volumes, namespaces, CRDs, the Gateway) also carries `argocd.argoproj.io/compare-options: IgnoreExtraneous`, so once the render no longer has it, it stays out of its app's sync status. (Flux was fine: an object with `kustomize.toolkit.fluxcd.io/prune: disabled` leaves its inventory and the Kustomization stays Ready.)
- **nixlab's marks:** the namespaces nixlab makes carry `app.kubernetes.io/managed-by: nixlab` (the render's Namespace objects, Flux's, k3s' without GitOps, and those Argo CD creates for an app, through the Applications' `managedNamespaceMetadata`; never Kubernetes' own), and each volume of the render `nixlab.dev/app: <app>`.
- **Empty namespaces go:** the primary master (`nixlab-leftovers`, hourly) deletes a namespace of nixlab's a day after no app has it (in its render, or in Argo CD or Flux) and it has no pod and no volume. `nixlab.dev/keep=true` on one keeps it.
- **Orphaned volumes are named:** `OrphanedVolume` fires a day after a volume's app went, with its namespace, name and size. With per-app backups, the new `cleanup.volumes.delete` (off by default) deletes such a volume `cleanup.volumes.afterDays` (14) days on, only once a final backup of it into its own repository succeeded (`OrphanedVolumeFinalBackupFailed` otherwise); without per-app backups, never.
- **Old backups of removed apps are listed:** `RemovedAppBackups` (per-app repositories, from the nightly backup maintenance) and `RemovedAppLonghornBackups` (Longhorn's backups of deleted volumes) list them once their newest backup is `cleanup.backups.afterDays` (30) days old; `cleanup.backups.delete` (off by default) deletes them, never with `backups.immutable` (kept, with a log line). An app whose namespace is still in your lab never counts as removed.
- **Stale Pi-hole records go:** ExternalDNS can only add Pi-hole records (Pi-hole keeps no owner records), so the master (`nixlab-dns-records`, hourly) removes the records of names nixlab's routes had and no longer have, after an hour. Records from before this version go the same way when they point at an address only nixlab serves (the gateway's, the edge proxy's, the VPN proxy's) or are an alias of a nixlab name: such a name, routed nowhere, only got a 404, so nothing to delete by hand (except the gateway's address on a lab of one machine, which is the node's own, and the edge proxy's while it forwards `edge.tcp` ports: those records stay). Records pointing anywhere else (your NAS, your router), and names outside your lab's domains, are never touched; each removal is logged with why.

Every app's render changes once (the annotation and labels), and its objects are updated in place. See [After removing an app](https://nixlab.sh/docs/troubleshooting.html#after-removing-an-app).

#### Nothing automatic hangs silently: sync timeouts, retries with backoff, alerts when they give up
- **Argo CD retries a failed sync for an hour, not forever:** every Application (the app-of-apps too) retries every minute at most, 60 times, then the sync ends as Failed; a sync still running after 2 hours (a hook or a resource that never becomes healthy, holding its app) is stopped (`controller.sync.timeout.seconds`). Argo CD doesn't try the same commit again after that, but syncs the next one by itself. New alerts `ArgoAppSyncFailed` (it gave up) and `ArgoAppSyncRunningTooLong` (a sync running over 30 minutes), from kube-state-metrics' new `nixlab_argocd_app_operation{name,phase}`. Longhorn's gated sync keeps its own 3 attempts. Flux already gave each attempt 5 minutes and tried again every 2 (`FluxNotReady`).
- **Every Job nixlab renders goes after it finished:** a CronJob's runs (off-site copy, DDNS, database dumps) 3 days after (a failed run's logs over a weekend; their history limits often remove them first), the runtime switch's retire Job after a day (above). The render checks fail on a Job without `ttlSecondsAfterFinished` (a chart's Helm hooks aside: their GitOps engine handles them).
- See [Troubleshooting](https://nixlab.sh/docs/troubleshooting.html) for what each new alert means and what to do.

### Fixed

- **`nixlab upgrade` deploys nodes without the nightly upgrade.** With `autoUpgrade.enable = false` or continuous deploys, it stopped and pointed at `colmena apply`. It now reads from each node how it upgrades: with continuous deploys it asks comin to fetch `main` (`comin fetch`) and waits until comin records main's commit as deployed, stopping with comin's journal to read when the deploy failed or timed out (never a second deployer beside comin); with `autoUpgrade.enable = false` the node builds `main` and switches to it (`nixos-rebuild switch`, no reboot). Either way the next node waits for it as usual. The docs use `nixlab upgrade` wherever they said `colmena apply`, except to deploy your working tree without pushing it, or to a private repository the nodes can't read.
- **Nodes without Kubernetes accept SSH keys only.** The settings that turn off password and root login were part of the k3s module, so with `kubernetes.enable = false` every node accepted the admin user's password over SSH.
- **Upgrades work for nodes whose name differs from their hostname** (the template's example, `nodes.master.hostname = "mymaster"`). The nightly upgrade and continuous deploys looked for the node's configuration by its hostname and failed every time; `nix run .#vm` did the same.
- **A NixOS-module app whose service lists several state directories in one `StateDirectory=` string** (`"app app-cache"`) gets the right main unit: finding the unit with the app's state compared each path with the whole string, so it fell back to the unit named like the app (what its backup stops, its env goes to, `nixlab exec` enters).

### Breaking

#### Empty namespaces of removed apps are deleted
A namespace nixlab made (now labelled `app.kubernetes.io/managed-by: nixlab`) that no app has any more, with no pod and no volume in it, is deleted a day later, with whatever else is in it (Secrets, ConfigMaps you added by hand). To keep one: `kubectl annotate namespace <name> nixlab.dev/keep=true`.

#### `nixlab exec` is removed
The command added earlier in this release cycle is gone: what it was used for has a way of its own. An app's logs: `nixlab logs <app>` (natively `nixlab logs <app> <unit>` for one of its units). Whether it's up: `nixlab status`. Nextcloud's admin password: `nixlab secrets get nextcloud_admin_account_password`. Nextcloud's settings and users: `apps.nextcloud.native` and single sign-on. Going back to a database dump: `nixlab restore --db <app>`. For anything else, `kubectl exec` on a master, or SSH to the app's node.

#### Native apps' backups: new repositories
Native apps' per-app backups go into new restic repositories, one per state path (`<namespace>-<app>-<path as name>`, the same as the app's volume on Kubernetes), with the path's contents at each snapshot's root; the unit is `nixlab-backup-<app>` (was `restic-backups-nixlab-<app>`), and `restic-nixlab-<app>-<path as name>` replaces `restic-nixlab-<app>` on the node. The first backup after the upgrade starts each repository from scratch (a full upload). The old one-per-app repositories (`<namespace>-<app>`, every path at its absolute path) stay, readable, and are never written again: restore from one with `restic -r <it> restore latest:<path> --target <path>`, and delete it once you no longer need it (docs/backups.md, "The repositories' layout"). The bucket grows by a marker repository per switchable app (`<namespace>-<app>.handover`), and the S3 key needs no new rights. With per-app backups on, the pods of catalog apps that can run either way (and `nixlab.app`s with an image and a `node`) restart once (a new init container, the takeover), and such an app running natively gets its volumes on Kubernetes back in the render (kept, empty for an app that never ran there).

#### Apps can't reach each other unless allowed
With the new network policies (above), a pod reaches another app's namespace only if that app names the pod's namespace in `allowFrom`. An app that calls another app's Service (a dashboard querying APIs, an app using a `nixlab.database` in another namespace, a tool scraping an app) now times out: name the called app in the caller's `calls`, or the caller in the called app's `allowFrom` (`apps.<name>.calls`, `apps.<name>.allowFrom` for a catalog app), or set `isolation = false` on it. Webhooks the API server calls and LoadBalancer or NodePort Services with `externalTrafficPolicy` Cluster are let in automatically; other things that reach apps from outside the pod network, other than the kubelet's probes and the gateway, are refused: host-network processes on another node, a LoadBalancer with `externalTrafficPolicy` Local (a NetworkPolicy of your own in `extraResources`, or `isolation = false`). `networkPolicies.enable = false` keeps the old behaviour for the whole lab.

#### Backups: etcd snapshots off-site
- **Masters restart k3s once** when backups go to S3 (a new file in `config.yaml.d`), and start uploading etcd snapshots to the backup bucket under `<path>/etcd`: the S3 key needs write access there (and delete, for k3s' retention), and the bucket grows by `retain` snapshots per master. Turn it off with `backups.etcd.enable = false`.
- **The master reads the backup S3 keys** (from `secrets/k8s/`, as native apps do) for its nightly check; with monitoring on, a repository that fails `restic check` now alerts.

#### `nixlab move-app` is removed
`nixlab move-app` (and `nix run .#move-app`) is gone. Switching an app between Kubernetes and running natively is its `runtime` (and `node`) setting, and with per-app backups to S3 its data is handed over by the lab itself (above: the declarative runtime switch replaces it). The VM test `vm-move-app` is gone with it.


#### NixOS images replace the catalog's translator; they're opt-in
- **An app without a Kubernetes deployment of its own needs a choice on Kubernetes:** in a lab with k3s, `apps.<name>.enable = true` alone is now an error for Forgejo, Jellyfin, Nextcloud, Uptime Kuma and Vaultwarden: *"apps.foo has no Kubernetes deployment of its own (no chart or image). Run it natively (apps.foo.runtime = "native"), or allow a NixOS image on Kubernetes: apps.foo.nixosImage = true."* Add one of the two. (`nixosImage` is ignored, with a warning, for an app that has a chart or image.)
- **The translator is gone** (`lib/oci.nix`'s supervisor, its `systemctl` shim, timers as loops, its users): `oci.translate`, `oci.graph`, `oci.applied`, `oci.notEnforced` and friends no longer exist, and the catalog page's "What changes on Kubernetes" section is replaced by "NixOS images".
- **k3s restarts once** on every Kubernetes node at the first deploy, to load the new containerd runtime (pods keep running).
- **The images' tags change** (a new image builder): each NixOS image is rebuilt on the nodes and its pod replaced once. Its data stays where it was.
- **Images are bigger** (a NixOS base system, about 400 MB more, shared between apps on a node) and need more memory: a NixOS image's pod defaults to 256Mi requested and a 2Gi limit.
- **The SSO CA bundle's init container** uses the pinned alpine image for every app (it used the app's own image for translated ones).

#### Old settings no longer refused by name
The messages that pointed settings removed in earlier releases to their replacements are gone: `signalProxy` and `telegramProxy` (v0.33: `apps.signal-proxy` and `apps.telegram-proxy`), `nextcloud` (v0.34: `apps.nextcloud`) are now only warned about as settings nixlab doesn't have, and `wireguardUsers.<name>.nextcloudUser` (v0.34: `ssoUser`) is ignored. `sso.clients.<id>.secretEnv` is refused as an unknown setting. `nixlab.webApp`'s `ingressAnnotations` (v0.7: `responseHeaders` or `routeRules`) is an unexpected argument. If you still have one of them, `nixlab doctor` names it, and `nixlab doctor --fix` rewrites the plain renames; for the others, follow the v0.33 or v0.34 upgrade notes.

#### `modules.k8s.bootstrap` replaces `bootstrapArgo` and `bootstrapFlux`
One NixOS option turns the GitOps engine's install on a fresh cluster off, whichever engine it is: `modules.k8s.bootstrap = false` (default true). Rename `modules.k8s.bootstrapArgo` or `bootstrapFlux` if you set one.
- The NixOS options `diskConfig.*`, `modules.sys-packages.enable` and `modules.sops.enable` are gone: nixlab always set them (the disk from `nodes.<name>.disk`, `espSize` and `encrypt`). Remove them if a module of yours sets them.

#### Settings: `vars.nix` only, no more TOML or YAML
A lab's settings are `vars.nix` again: `vars.toml` and `vars.yaml` (`vars.yml`) aren't read any more. With them go `nixlab init --format` (and `NIXLAB_FORMAT`), `sh nixlab.sh new --format`, the format question in `nixlab start`, and the TOML and YAML editing in `init`, `add-node`, `replace-node` and `add-wg-user`. mkFlake's `varsFile` defaults to `"vars.nix"`.
- **How to move:** before updating nixlab, write the same settings as `vars.nix`. From TOML: `nix eval --impure --expr 'builtins.fromTOML (builtins.readFile ./vars.toml)' | nixfmt > vars.nix`; from YAML: `yq -o json . vars.yaml > vars.json`, then the same with `builtins.fromJSON (builtins.readFile ./vars.json)`. Then `git rm vars.toml` (or `vars.yaml`), `git add vars.nix`, and take `vars.toml`, `vars.yaml` and `vars.yml` out of `.github/workflows/k8s-render.yml`'s paths.

#### The tools drop what was only there for old layouts
- **`nixlab secrets migrate` is gone**, with what it was for: moving the cluster's values out of a single `secrets.yaml` (v0.29.0's change to `secrets/k8s/`). A lab that hasn't made that move: run `nixlab secrets migrate` with v0.34.0 first.
- **`nixlab secrets` no longer adds the `secrets/k8s/` rule to `.sops.yaml`** when it's missing (it's in the template since v0.29.0); it says to run `nixlab doctor --fix` when there's no `.sops.yaml` at all.
- **`sh nixlab.sh new` no longer rewrites the new repo's `flake.nix`** to point at the release it came from: a release's template already names its release. With `NIXLAB_REF` set to an older one whose template pointed at `main`, set the nixlab input in `flake.nix` yourself.

#### Settings: one default each, checked by their types (#226)
Your settings are read once, typed, with their defaults in one place (`modules/vars/options.nix`); what nixlab works out from them is one module (`modules/vars/derived.nix`), and generic helpers live in `lib/` (`net.nix`, `names.nix`, `attrs.nix`). Nothing you render changes.
- **A wrong value is refused by its type**, with the setting's name: `vpn.subnet` (a /24), node addresses, `lanGatewayIp`, `cloudflare.publicIp` (IPv4), MAC addresses, disk device paths, time zones, `ssoUser`, `backups.apps.volumes`.
- **On a cluster (not `profile = "single"`), `nginxIp`, `piholeIp` and `wireguardIp` are required** when the gateway, Pi-hole or the VPN is on: one left out used to stop the render with a missing attribute, now it says which setting.
- **`wireguardUsers.<name>.enabled` defaults to false** (a user without it used to break the VPN).
- **Your own checks:** modules in `extraVarsModules` can add `assertions` (as in NixOS); `assertions` and `_nixlab` are reserved names there.

#### Settings: stricter where a mistake passed silently (#233)
- **A VPN user takes only its own settings** (`ip`, `group`, `enabled`, `publicKeySecret`, `allowedIPs`, `description`, `ssoUser`): any other one is refused, with a suggestion (`enable`: "did you mean `enabled`?"), where it used to be ignored and the user silently left out of the VPN. Each user's `ip` is `.2` to `.254` of `vpn.subnet` (`.1` is the server), and enabled users each have their own: single sign-on tells VPN users apart by their address, so two users on one would sign in as each other.
- **Stricter types:** `nginxIp`, `piholeIp` and `wireguardIp` are IPv4 addresses (like `lanGatewayIp`); `upstreamDns` can't be empty (without Pi-hole, the VPN's clients would get no DNS server); `monitoring.alerts.telegram.chatId` is a number (Alertmanager refused its whole configuration for a string, so no alert went anywhere), needed when Telegram alerts are on; `nodes.<name>.wakeOnLan` needs its `interface` (the power module always did).

#### Catalog apps: `apps.<name>.nixos` is `apps.<name>.native`; app knobs are overrides (#225)
- **`apps.<name>.nixos` is renamed `apps.<name>.native`** (no alias: the old name is refused). Rename it in `vars.nix`.
- **`apps.vaultwarden.signups` and `apps.forgejo.signups` are gone:** sign-ups are a default of the app's NixOS form (off), overridden there: `apps.vaultwarden.native.services.vaultwarden.config.SIGNUPS_ALLOWED = true;`, or for Forgejo `apps.forgejo.native.services.forgejo.settings.service = { DISABLE_REGISTRATION = false; ALLOW_ONLY_EXTERNAL_REGISTRATION = false; };`.
- **An app's settings are typed:** a wrong type (e.g. `apps.forgejo.mirrors = "https://...";`, or `apps.nextcloud.dataSize = 50;`) is refused, where it used to pass.
- Images of the catalog apps whose entry changed (Forgejo, Nextcloud, Vaultwarden) get a new tag, so their pods restart once; the others keep theirs.

#### Every section takes only its own settings
`ups`, `nas`, `backups`, `monitoring`, a node and every other section of `vars.nix` now take only the settings they have (the [Settings Reference](https://nixlab.sh/docs/options/index.html) lists them): a misspelled or unknown one is an error naming it, with a "did you mean" when a setting is close (`ups.drivr isn't a setting: did you mean ups.driver?`), where it used to be a warning and the setting was ignored. Fix or remove what the error names. (Still open on purpose: `overrides`, `apps.<name>.kubernetes` and `.native`, which take Helm values, webApp arguments or NixOS settings; `vpn.groups.<name>`; `sso.clients`.)

### Fixes
- **Scheduled jobs can't stall forever:** DDNS, the off-site copy and the database dumps run one at a time (a run that's still going skips the next), so one stuck on a hung connection held every later run, silently. Each run now has a deadline sized to its work: DDNS 4 minutes (it takes seconds; stopped before the next is due), the off-site copy 12 hours (only what changed is uploaded; the next run carries on from what a stopped one uploaded), a database's dump an hour (as before). DDNS's calls give up after 10 seconds connecting and 30 in all, and are tried 3 times (not the one creating a record, which would create it twice); the off-site copy states rclone's connection and idle timeouts (1 and 5 minutes); a dump gives up connecting after 30 seconds. Natively, the same limits: DDNS 4 minutes, a native app's backup 6 hours (its app, stopped meanwhile, starts again), Nextcloud's database dump an hour. The render checks fail on a CronJob without `activeDeadlineSeconds`. (Nextcloud's NixOS image gets a new tag for its dump's limit: its pod restarts once.)
- **A `nixlab.database`'s password follows its Secret:** Postgres reads `POSTGRES_PASSWORD` only when it creates the database, so a new password (`nixlab secrets set`, or a Secret file generated anew by CI) left the app unable to log in, silently. Now an init container sets the role's password to the Secret's at every start (`ALTER ROLE`, on a private socket of a server that logs no statements; the password goes from the mounted Secret file into psql, never onto a command line or into a log), and a changed encrypted file restarts the database and its apps (their `nixlab.dev/secrets-hash`). `nixlab secrets set` no longer asks before replacing such a password; it still does for a database of your own whose Secret key carries a `database` hint. (The catalog's Nextcloud reaches its database over its socket, without a password: nothing to change.) See [nixlab.database](https://nixlab.sh/docs/app-modules.html#nixlabdatabase).
- **A volume whose storage class changed is explained and can be moved:** Kubernetes can't change a volume's storage class, so turning `longhorn.enable` on or off on a running cluster left every existing volume's app failing to sync forever (`spec is immutable`), with no word why. Every 15 minutes the masters now compare the volumes with the render (`nixlab-changed-storage-classes`): each one on another class is explained in its journal with the command that moves it, and with monitoring the new `VolumeStorageClassChanged` alert says the same (metric `nixlab_volume_storage_class_changed`). **`sudo nixlab restore <namespace>/<claim> --storage-class <class>`** on a master moves a backed-up volume: its apps stopped, it's backed up, created anew on the class and restored. A volume without per-app backups needs them first (or, if its data doesn't matter, deleting it). See [Changing a volume's storage class](https://nixlab.sh/docs/backups.html#changing-a-volumes-storage-class).
- **Every setting the code reads is declared, typed and checked, with one default:** `ups.driver`, `ups.port` and `ups.shutdownAtCharge` (1 to 100), `tailscale.loginServer` and `tailscale.advertiseRoutes`, `diskEncryption.tpm` and `diskEncryption.remoteUnlock`, `lan.restrictClusterPorts`, `nas.pool.name`, `nas.snapshots.{hourly,daily,monthly}` and `nas.shares.<name>.nfs` worked, but no option declared them: the code read them with defaults of its own (`nixlab install` and `unlock` repeated `diskEncryption`'s, the login page `auth`'s). A wrong type (`lan.restrictClusterPorts = "yes"`, `ups.shutdownAtCharge = "50"`) is now refused with the setting's name, where it slipped through to a broken build or a wrong value; they're in the Settings Reference. Defaults unchanged: every node's configuration stays the same.
- **A node whose nightly upgrade starts outside `autoUpgrade.rebootWindow` is warned about** (with `allowReboot`): its turn (`time` + its position × `spacingMinutes`, past midnight wrapping) falls where it may not reboot, so a new kernel waits for a reboot of yours. The warning names the nodes and their start times, and suggests a smaller `spacingMinutes` or a wider window.
- **Security: one `edge.tcp` port no longer opens every app to the gateway's namespace.** With any `edge.tcp` entry, every isolated app's policy let `gateway-system` in (Traefik and HAProxy, on every port). Now the edge proxy gets into the Service an `edge.tcp` entry forwards to (`<service>.<namespace>[.svc...]:<port>`), to its pods on that Service's target port only (`nixlab-isolation-edge-<service>`); into the whole namespace only when that Service isn't in the render; and apps Traefik doesn't route don't let the gateway in.

What upgrading a real lab from v0.33.0 to v0.34.0 showed (the steps v0.34.0's notes missed: [Upgrading from v0.33.0](https://nixlab.sh/docs/updates-basics.html#upgrading-from-v0330)):
- **An upgrade no longer sticks on a changed selector:** Kubernetes can't change a Deployment's selector, and v0.34.0's catalog Nextcloud has the built-in one's name with another selector, so Argo CD retried forever (`spec.selector: ... field is immutable`) while the old pods kept running. The masters now delete a Deployment, StatefulSet or DaemonSet whose selector the render changed, once (`nixlab-changed-selectors`, at boot and when the render changes), for the GitOps controller (or k3s' auto-deploy) to create it anew; volumes stay. `nixlab.webApp`'s selector (`app.kubernetes.io/name` only) is documented as stable, and tested (`web-app-selector`).
- **Stale public DNS records are removed:** v0.33.0's DDNS published `nextcloud.<domain>` and `auth.<domain>` at the VPN address; v0.34.0 stopped writing them but left them public. DDNS (on Kubernetes and natively) now writes its records with the comment `managed by nixlab: <domain> (cluster)` (or `(native)`), gives it to a record of a name it keeps, and deletes the zone's A records with that exact comment that it no longer keeps. A record without it is never deleted: yours, another lab's, and the two v0.33.0 left (delete those by hand).
- **A NixOS image the nodes haven't built yet says so:** its pod is never pulled (`imagePullPolicy: Never`), so it waits in `ErrImageNeverPull` instead of a misleading `repository does not exist`; `nixlab status` lists it (`catalog image <app>:<tag> ... is not on its node yet: run nix run .#upgrade`), and a new alert, `NixlabCatalogImageMissing`, fires after 15 minutes. The node then switches by itself within minutes (below: a node switches by itself when a catalog image it needs is missing).
- **`nextcloud-occ` works on Kubernetes:** `kubectl -n nextcloud exec deploy/nextcloud -- nextcloud-occ status`. In the NixOS image, root's `nextcloud-occ` becomes the user `nextcloud` with `setpriv` (the module's wrapper needed `$USER`, which `kubectl exec` doesn't set, and then sudo or runuser, which the pod can't use). NixOS images have `PATH` set for `kubectl exec`. See [Running occ](https://nixlab.sh/docs/nextcloud.html#managing-it).
- **Nextcloud's `nextcloud-update-db` no longer logs "Cannot write into config directory!"** at every start: its check that Nextcloud is installed ran without `NEXTCLOUD_CONFIG_DIR` (the NixOS module sets it for the cron, not there), so Nextcloud looked in its read-only package.
- **Images:** Nextcloud's gets a new tag (its entry changed), and every NixOS image too (their builder changed): their pods restart once.
- **Settings, as vars.nix was read before #226's types (#233):**
  - **Every mistake is listed at once again**: the values of the wrong type (each by name) together with the checks across settings, where #226 stopped at the first wrong value. A refused value is left out (its default used), so `nixlab doctor`, `status` and `install` still work with, say, a misspelled `timezone`.
  - **A setting set to null means its default again** (`backups.s3Endpoint = null`), where #226 refused it for about 40 settings; `tailscale.routers = null` no longer breaks the checks. `apps.<name>.kubernetes` and `.native` keep their nulls (a Helm value set to null).
  - **`k3s.deadNodeTolerationSeconds = "300"`** (a number in quotes) is taken again.
  - **No false "did you mean" for VPN users, NAS shares and DDNS records named like a setting** (a user `pi`, `tv` or `ip`): their settings are checked, not their names.
  - **A disabled VPN user needs no `group`**; an enabled one without it is told to give one (it said `group = ""`).
  - **An `assertions` in `vars.nix`** is pointed out as a setting nixlab doesn't have, not added to nixlab's checks.
  - **The tunnel without the gateway** (`ingress.enable = false`) and no `nginxIp`: the message says to turn the tunnel off, not the gateway (off already).
- **`tunnel.enable` without `tunnel.server`** is refused, naming the setting (rathole was started with nowhere to connect to).
- **Without Kubernetes, `pihole.enable` needs the first master's `address`**, and says so: the build used to stop with "cannot coerce null to a string" (Pi-hole points every app's name at that address).
- **`k3s.leaderElection` takes `{ }`** (a 60s lease renewed within 40s) or just one of `leaseDuration` and `renewDeadline`, the other defaulted; an unknown key is refused. A missing one used to stop the master's build with a missing attribute.
- **`acmeEmail` is a setting** (the email of the Let's Encrypt account of the gateway without Kubernetes, with Cloudflare; default `admin@<domain>`), listed in the Settings Reference: it was read, but warned about as "isn't a nixlab setting" and ignored.
- **Native apps' backups without Kubernetes** (`kubernetes.enable = false`, `backups.apps.enable` with an S3 target): the render no longer tries to deploy VolSync (it refused to build: "these apps run on Kubernetes: snapshot-controller, volsync"), and `nixlab secrets sync` creates `secrets/k8s/_shared/backup-credentials.yaml`, which the nodes' backup jobs read. It was only declared for Kubernetes volumes' backups, so with native apps alone (also with Kubernetes, when no volume was backed up) the node's build failed on the missing file. The cluster gets no Secret from it.
- **Native apps' mistakes stop the nodes' builds too**, listed like the render's ("please fix your native apps"): an unknown node, `stateOn = "nas"` without the NAS or its address, two apps on one port, a wrong exposure. They used to stop only the render, so a node deployed without, say, its NAS mount. New: without Kubernetes, an app on another node than the first master needs that master's `address` (the app's port is opened to it only); without one, the port was silently left closed to the gateway.
- **The backup schedules' descriptions (#233)** said UTC: `backups.schedule`, `dumpSchedule` and `offsite.schedule` run in the nodes' time zone (as `docs/backups.md` and the template say); only `backups.apps.schedule` is UTC.
- **Compose apps (`nixlab.composeApp`):**
  - **Names Kubernetes can't take** (a volume `postgres_data`, a service `db_backup`, a tmpfs of one) made a pod Kubernetes refused: they're now made into valid names, with a short hash (`shop-postgres-data-7be89fcf`). Names that were already valid stay exactly the same, so no existing volume is renamed. A service whose name can't be a host name isn't added to the pod's `/etc/hosts` (a warning says so).
  - **Variables are interpolated** as Compose does (`$$`, `${VAR}`, `${VAR:-default}`, `${VAR:?message}`, ...), from the app's `env` and a `.env` file next to the Compose file; one with no value and no default is refused. `$$` used to reach the container as `$$`.
  - **Read-only volumes** (`data:/srv:ro`, long syntax `read_only: true`) are mounted read-only, on Kubernetes and natively (they were mounted read-write).
  - **A `user` with volumes** sets the pod's `fsGroup` (its group, else its uid; `fsGroupChangePolicy: OnRootMismatch`), so it can write to a new volume. On the first deploy Kubernetes gives an existing volume whose root isn't that group's to the group (`chgrp`, group read-write) once; set `pod.securityContext.fsGroup = null` to keep the old behaviour (e.g. for a PostgreSQL data directory at the volume's root, which refuses group access).
  - **`- FOO` and `FOO:`** (an environment entry without a value) set `FOO` empty: they now take their value from the app's `env` or `.env`, or leave it unset.
- **Environment values** in `env` (every app type, and Compose's `environment`): `true`/`false` became `"1"`/`""` and `0.5` became `"0.500000"`; they're now `"true"`, `"false"` and `"0.5"`. A null one is left out (it was set empty). Check an app that relied on `"1"` for `true`.
- **Storage paths that aren't valid names** (`storage."/app/.config"`, in `nixlab.webApp` and `nixlab.app`) gave a volume name Kubernetes refused; they're made into valid ones (with a short hash). Valid ones don't change.
- **Native apps' backup schedule `backups.apps.schedule` with a weekday range from Sunday** (`0 3 * * 0-5`) became `Sun..Fri`, which systemd refuses (its weeks start on Monday): it's now `Sun,Mon..Fri`. A range backwards (`5-1`) is refused with the cron message.
- **NixOS images ignored their node's stateVersion and overlays in their tag**: two nodes could build different images under one tag, and a change didn't replace the pod. The image now has its own stateVersion (24.05, nixlab's default) and is built from nixpkgs without the node's overlays, as its tag says. The tags change once (the image's builder changed).
- **`nix run .#update -- list`** (Renovate's fixup, the weekly update workflow) stopped, saying nothing, when GitHub couldn't be reached for a flake input: that input is skipped now, as a chart repository out of reach already was.
- **The Settings Reference (#233)** lists `cloudflare.ddns.records`, `nas.shares` and `nodes.<name>.wakeOnLan` (with `interface`) with their descriptions, the VPN users' settings, and shows `<namespace>/<claim>` (it read "list of /").
- **The weekly update never lands an update untested:** when `nix run .#update -- apply` couldn't tell which checks to run (a flake that fails to evaluate gave an empty list), the unit passed with nothing tested and was merged; now apply fails (the unit is reported as not prepared), and `update test` with no checks fails.
- **`nix run .#update` no longer writes half a pin:** a chart that failed to download (or an image whose digest couldn't be read) left a new `version` with an empty `chartHash` (or `name:tag@` with no digest) behind, with only a warning. Such a unit is now skipped and its pin left as it was.
- **The template's render workflow works after its first run:** every later push failed at `git worktree add rendered origin/k8s-rendered` (the shallow checkout doesn't have that branch). It fetches the branch first. Copy `.github/workflows/k8s-render.yml` from the template into your repo.
- **`nixlab upgrade` in a lab without Kubernetes** waited 20 minutes for `kubectl` to call each node Ready, then stopped. It now waits for the node to be back over SSH, booted and done upgrading.
- **`nixlab rekey --finish` checks the cluster's Secrets with the new key alone:** your `~/.config/sops/age/keys.txt` (which still has the old key) made the check of `secrets/k8s/` pass even for a file not re-encrypted, so the old key could be removed while the cluster still needed it.
- **`nixlab init` (and `nixlab start`) sync the cluster's Secrets for the settings they just wrote:** after choosing one machine without Kubernetes, or no Cloudflare, the sync still used the template's settings (Secrets for Kubernetes, a Cloudflare token asked for). It now runs your repo's secrets tool evaluated with the new settings (if the repo can't be evaluated yet, it says so and syncs as before: run `nixlab secrets sync` again later).
- **`nixlab pair` (and `nixlab start`) with a reinstalled or rebooted installer** failed as if the code were wrong: the installer's new host key clashed with the one remembered from its last boot, which turns password login off. The installer's host key is no longer checked or remembered (it's new every boot), and an address with nothing to pair with is said as it is (ssh's error), not as a wrong code followed by a wait.
- **`nixlab install` of an encrypted node no longer takes an SSH failure for "no TPM"** (it then went on without enrolling it), and no longer says "Installed" when it couldn't reach the machine to enroll the TPM or reboot it: it lists what's left to do by hand and exits with an error.
- **Native Pi-hole had no admin password.** Without Kubernetes, Pi-hole FTL ran with none (its web server is off, nixpkgs' default, so nothing was reachable through it, but the API would have been open the moment it was turned on). It now has the same generated password as on Kubernetes: the `pihole-admin` Secret (which Secret is decided once, in `modules/core/dns`), read on its node by sops-nix from `secrets/k8s/pihole-system/pihole-admin.yaml` and given to Pi-hole as `FTLCONF_webserver_api_password` in an environment file (Pi-hole hashes it at start; nothing in the Nix store). A lab without Kubernetes with Pi-hole now declares that Secret: run `nixlab secrets sync` once to create it.
- **Native Nextcloud's backup stopped the wrong unit.** nixlab took a NixOS-module app's unit to be the one named like it, else the first with its state: for Nextcloud (whose module has no `nextcloud.service`) that was `nextcloud-dump`, a oneshot, so its backup didn't stop Nextcloud. A catalog entry can now name its main unit (`native.unit`); Nextcloud's is `phpfpm-nextcloud`, which its backup stops and `nixlab logs` shows. A new check, `catalog-units`, requires every entry's main unit to be a running service of its NixOS module. Nextcloud's NixOS image gets a new tag (its entry changed): its pod restarts once.
- **A fresh cluster's GitOps bootstrap no longer fails on a CRD without a status yet:** `kubectl wait --for=condition=Established` fails at once (`.status.conditions accessor error: <nil>`) on a CRD the API server hasn't filled in yet, right after it's applied; Argo CD's and Flux's bootstraps now try again until every CRD is established, for up to 2 minutes (a new sandbox test, `gitops-bootstrap`, runs both against a kubectl that fails that way first).
- **Forgejo's mirrors and single sign-on wait for Forgejo through systemd, and fail when they fail.** `forgejo-mirrors` and `forgejo-sso` polled Forgejo's API for up to 5 minutes and then exited successfully whatever happened (no Forgejo, no `nixlab` account, no token, no login source), so a broken setup looked fine. Forgejo's unit is `Type=notify` (it tells systemd when it's serving), so both now require it and start after it, with no polling; a failure of their own work fails the unit (`systemctl --failed` shows it). `forgejo-sso` retries every 30 seconds (adding the login source needs Dex to answer); a mirror that can't be cloned (no internet) is still left for the next hourly run. Forgejo's NixOS image gets a new tag (its entry changed): its pod restarts once.
- **Native Pi-hole's blocklist waits for FTL once instead of signalling it over and over.** `nixlab-pihole-blocklist` re-sent FTL's reload signal every 2 seconds for up to 2 minutes, because a list loaded while FTL was still starting was missed. FTL has no readiness signal (`Type=simple`), so the unit now waits (up to a minute) until FTL answers DNS, then loads the lists once: a running FTL reloads them by itself within a second of the gravity database changing, and the unit checks, for up to 30 seconds, that a listed domain is blocked.
- **`autoUpgrade`'s `time`, `spacingMinutes`, `allowReboot` and `rebootWindow` are typed and checked** (they worked, but no option declared them): a malformed time (`time = "3:30"`, `"25:00"`, `rebootWindow.lower = "3am"`) is refused with the setting's name, where it used to slip through to a wrong timer or a script error; `autoUpgrade` takes only its own settings, so a misspelled one (`rebootwindow`, `reboot_window`, `spacing`) is a mistake (with a "did you mean" when a setting is close), not silently ignored; a partial `rebootWindow = { lower = "01:00"; }` keeps `upper`'s default (it replaced the whole window, leaving `upper` out); a window with `lower` equal to `upper` (every minute but that one, for nixpkgs' script and the gate) is refused; one across midnight (`23:00` to `02:00`) works as before, now tested. They're in the Settings Reference, with one default each. Defaults unchanged: every node's configuration stays the same.

### Under the hood
- **CI runs every check without a hand-kept list:** the checks' jobs were a list of names in `ci.yml`, and a VM test left out of it never ran. The `changes` job now makes the groups from the flake's checks (`quick`, `quick-eval`, `quick-render`, `hosts`, one per VM test and `installer-iso`) and fails unless every check is in exactly one; each job gets its checks through the matrix instead of evaluating them again. `vm-gitops-switch` and `vm-gateway-switch` ask for 3 cores instead of 6 (CI's runners have 4).
- **CI's quick checks evaluate three at a time:** most are evaluation only, and their batches ran one nix process after another. The store cache (`cache-nix-action`) is kept for the VM tests only (the other groups' results and downloads are in the binary cache), and Nix retries its own downloads (`connect-timeout`, `download-attempts`) before a build is retried.
- **DNS behind one interface (core v2):** what the lab's DNS serves is computed once, in `modules/core/dns/`, and both runtimes read it: the routed names, the VPN-only names (Pi-hole's records, ExternalDNS' exclusions, the edge proxy's refusals, the gateway's `vpnHosts`: four copies before), the upstream, the ad list, VPN clients' DNS. The native gateway and native Pi-hole now share one route list instead of computing it twice. On Kubernetes, routed names still reach Pi-hole through ExternalDNS. A conformance test and parity tests (a lab rendered natively and on Kubernetes serves the same names, upstreams and list) guard it; nothing deployed changes. See [Core services behind one interface](https://nixlab.sh/docs/architecture.html#core-services-behind-one-interface).
- **The status page behind one interface (core v2):** what Gatus monitors and how is computed once, in `modules/core/status/`, and both runtimes read it: the monitored apps with their health paths, the checks (written twice before), the page's host, exposure and title. Each runtime only says where it reaches an app: on Kubernetes the route's Service, natively the app's node and port (the address the native gateway's Caddy proxies to, now one function). The lab's DNS names the page from it natively. A conformance test and parity tests (a lab rendered natively and on Kubernetes monitors the same apps, at the same hosts and paths, with targets that lead to the same app) guard it; nothing deployed changes. See [Core services behind one interface](https://nixlab.sh/docs/architecture.html#core-services-behind-one-interface).
- **Monitoring behind one interface (core v2):** what monitoring alerts on, whom it tells and what it scrapes is computed once, in `modules/core/monitoring/`, and both runtimes read it: the alert rules (moved there from `modules/k8s/platform/core/`, unchanged: `rules.nix`, `rules-essential.nix`), with a table of which groups each runtime loads (the disks', the upgrades' and the native apps' on both; backups, storage, certificates, GitOps and the runtime switch on Kubernetes only; the nodes' own health natively), Alertmanager's routes and receivers (`alertmanager.nix`, each runtime only saying where it keeps the secret files), every node's exporters and their ports, nixlab's textfile metrics, the retention. The light flavor's essentials, the full flavor's `KubeJobFailed`, the GitOps filter and the native rules' reuse of `NodeSystemdUnitFailed` now live with their runtime's implementation. A conformance test and parity tests (a lab rendered natively and on Kubernetes gives Alertmanager the same routes and receivers, loads the same shared rule groups, scrapes every node's exporters) guard it; nothing deployed changes. See [Core services behind one interface](https://nixlab.sh/docs/architecture.html#core-services-behind-one-interface).
- **The VPN behind one interface (core v2); the VPN pod's module split by concern:** who the VPN's peers are, what each may reach, their client configs and the VPN-only sites are computed once, in `modules/core/vpn/`, and both runtimes read it: the enabled users with their addresses, groups, networks, keys' references and single sign-on identities; the per-peer firewall as data (admins unrestricted; every other peer DNS and its group's networks), rendered to iptables by one function for both the pod's `WG-PEERS` and the native `NIXLAB-WG-PEERS` (built separately before, which #207 had to fix to match), each in its runtime's style; the client configs (also `nixlab add-wg-user`'s); the VPN-only sites with whom each lets in (the native gateway's Caddy reads them too). `modules/k8s/platform/vpn/wireguard.nix` (850 lines) is now `default.nix` (the ConfigMap, the Deployment, the Services, single sign-on's clients), `wireguard.nix` (the server config, the init container, the client configs), `firewall.nix` (the server's iptables), `caddy.nix` (the VPN-only sites, certificates, the renewal watcher, the site filter) and `sso.nix` (Dex, Caddy's `auth.<domain>` site, the in-cluster route). A conformance test and parity tests (a lab rendered natively and on Kubernetes has the same peers, rules, client configs and VPN-only sites) guard it; nothing deployed changes. See [Core services behind one interface](https://nixlab.sh/docs/architecture.html#core-services-behind-one-interface).
- **The gateway behind one interface (core v2), the last core service:** which routes the lab serves, to whom, with which certificates and which names are public is computed once, in `modules/core/gateway/`, and both runtimes read it: the routes as data (host, app, logical upstream, exposure, VPN groups, response headers, the login on Kubernetes), who each lets in (what `exposure = "lan"` admits, the LAN and the VPN, was written separately for the middlewares and Cilium's lan Gateway as `exposure.sourceRanges` and for the native Caddy's matchers; now one list, each runtime adding its own callers: the pod network, or the gateway's machine), the TLS mode (Let's Encrypt over Cloudflare, or the internal CA) and the redirect, the public names and DDNS records (assembled twice before, by the cluster's CronJob and the native unit), the edge domains. The route list is now assembled only there: the lab's DNS and the VPN's sites read it instead of their own copies. A conformance test and parity tests (a lab with lan, public, VPN-only and edge-domain apps, rendered natively and on Kubernetes, serves the same hosts at the same levels to the same sources, with the same public records and TLS mode, and each side's HTTPRoutes or Caddy sites are exactly the shared routes) guard it; nothing deployed changes. With it every core service sits behind one interface. See [Core services behind one interface](https://nixlab.sh/docs/architecture.html#core-services-behind-one-interface).

- **Leaner flake inputs (one nixpkgs instead of five):** the unused `colmena` flake input is gone (`nix develop` still ships Colmena, from nixpkgs), impermanence now follows nixlab's nixpkgs, and the inputs only used by impermanence's and comin's own tests and formatter (home-manager, treefmt-nix) are no longer fetched. A lab's `nix flake update nixlab` downloads and locks less; nothing deployed changes.
- **The Gateway API's CRDs come from `pins/`, not a download at render time:** every render and node evaluation downloaded the release's `standard-install.yaml` and filtered it with yq (import-from-derivation). The release is now pinned in `pins/gateway-api.nix` and its CRDs are committed in `pins/gateway-api-crds.yaml`, read as is. `nix run .#update` keeps them in step: a `gateway-api:crds` unit for a newer release (never merged by itself), and `fixup` regenerates both after a hand edit. The `pins` check fails unless the file is exactly that release's CRDs. The rendered CRDs are byte-identical; nothing deployed changes.
- **The charts' own images run by digest, not by tag alone:** cert-manager, MetalLB, Longhorn, the Prometheus stack, ExternalDNS, VolSync, the snapshot controller, Argo CD, Flux, Pi-hole's chart and Traefik's rendered their default images by tag only, so a moved tag could change what runs. Every render now gives each of those images its digest from `pins/chart-images.nix` (a transform over every app's objects: workloads' containers and init containers, and Prometheus' and Alertmanager's image), your own charts included when they use the same images. The file is generated: `nix run .#update -- chart-images` reads the images from the VM tests' renders (which have every chart in `pins/charts/`) and their digests from the registries; `fixup` (Renovate's chart updates) and a chart's update pin a changed chart's images, and a `chart-images` update unit follows a tag that points to a new build. The new `chart-images` check fails, naming the images, when one renders without a digest. Images a component starts by itself from its arguments (Longhorn's engine and instance manager, cert-manager's ACME solver) keep their tag. The images themselves don't change, only how they're referenced.

## v0.34.0: VPN-only apps, single sign-on for catalog apps, Nextcloud in the catalog

*Released 2026-11-30.*

### New

#### Single sign-on for catalog apps; client secrets for every SSO client (#220)
With `sso.enable`, catalog apps that support it sign VPN users in through Dex, set up by nixlab: Forgejo ("Sign in with VPN": a VPN user gets an account at their first sign-in, even with `signups = false`) and Vaultwarden (Vaultwarden 1.35's SSO; the master password is still asked for). nixlab registers the app's client (id: its name, redirect URIs at its host), generates its secret and gives the app the issuer, client id and secret (a file, read through a systemd credential). On Kubernetes only; `apps.<name>.sso = false` leaves an app out. The catalog page has an SSO column. See [Single Sign-On](https://nixlab.sh/docs/sso.html#catalog-apps).
- **Client secrets work for every client** (the v0.32.0 known issue): a client in `sso.clients` is either `public = true` or gets a generated secret, in the Secret `sso-<id>` (key `client-secret`) in its `namespace` (default: its id), and in Dex's environment. Your app reads it like any Secret (e.g. `secretEnv` on `nixlab.webApp`). Nextcloud's goes the same way.
- **Apps trust Dex with the internal CA:** a catalog app with SSO, without Cloudflare, gets its image's CA bundle plus nixlab's CA (`SSL_CERT_FILE`), as Nextcloud already did; inside the cluster `auth.<domain>` was already rewritten to the VPN pod.
- **`nixlab.webApp` takes `initContainers`.**

#### Nextcloud in the App Catalog (#222)
`apps.nextcloud.enable = true`: files, calendar and contacts at `nextcloud.<domain>`, from nixpkgs' Nextcloud module (Nextcloud 33), with its PostgreSQL and Redis inside the app; on Kubernetes or natively. Only VPN users reach it by default (`exposure = "vpn"`). With `sso.enable`, "Log in with VPN" (user_oidc, set up at every start); accounts made at the first login are named by a hash of the provider and the user (`unique-uid`), so no VPN user takes over `admin` by name. The admin password is generated, in `/var/lib/nextcloud/admin-password`. Its database is dumped hourly and backed up as the dumps (not the live files), and restored from them by itself when it comes back empty or isn't the dumps' own (into a new cluster); on request too. See [Nextcloud](https://nixlab.sh/docs/nextcloud.html).
- **Catalog entries** can size their state from the app's settings (`native.state = app: { ... }`), keep state out of backups (`native.noBackup`), and get `app.proxies` (the gateway's and VPN's addresses, for an app's trusted proxies) and `app.sso.caFile` (the internal CA's bundle, for apps that don't read `SSL_CERT_FILE`). `nixlab.app` takes `noBackup`, `nixlab.webApp` `storageNoBackup`.
- **The translation runs `ExecCondition`** as systemd does: 1-254 skips the unit, 255 fails it (Nextcloud's cron checks that it's installed).
- **`nixlab reinstall --new-cluster`** takes a fresh dump of every `nixlab.database` before the old cluster goes (it did only Nextcloud's).
- New VM test `vm-catalog-2`: Nextcloud comes up natively behind Caddy, installed, and again after a restart.

### Breaking

#### The built-in Nextcloud is gone: Nextcloud is a catalog app (#222)
nixlab's own Nextcloud (`nextcloud.enable`, on by default; the Helm chart with its own PostgreSQL and Valkey) is removed, with everything that was there only for it: the header login through the VPN's Caddy (`wireguardUsers.<name>.nextcloudUser`, `nextcloud_sso_secret`), its Pi-hole record and DDNS record at the VPN address, its ExternalDNS and edge exclusions, its database dump CronJob and `nixlab restore-nextcloud-db`, its Secrets (`nextcloud_admin_password`, `nextcloud_db_password`, `nextcloud_redis_password`, ...), and its alert (`BackupNotRecent` no longer watches `nextcloud-db-dump`). Nextcloud now comes from the [App Catalog](https://nixlab.sh/docs/catalog.html) (`apps.nextcloud.enable`, above), VPN-only through the generic `exposure = "vpn"`, with single sign-on through the catalog's.
- **`nextcloud = { ... }` and `nextcloudUser` are refused**, saying what replaces them: `nextcloudUser` becomes **`wireguardUsers.<name>.ssoUser`**, the single sign-on identity for every SSO app (default the VPN user's name; several devices may share one; not `admin` or `nixlab`). A VPN user may now be named `admin`.
- **The VPN pod's certificate** for single sign-on is `sso-tls` (was `nextcloud-tls`), only for `auth.<domain>`; without single sign-on or a VPN-only app, the VPN pod runs no Caddy.
- **How to move:** the catalog's Nextcloud is a new install, with no migration tool. Back up your files (and calendars and contacts) with Nextcloud's own tools (the desktop client, WebDAV, `.ics`/`.vcf` exports), remove `nextcloud` from `vars.nix` and rename `nextcloudUser` to `ssoUser`, set `apps.nextcloud.enable = true`, push, then restore them into it. The old one's volumes stay in the namespace `nextcloud` until you delete them; delete `secrets/k8s/nextcloud/nextcloud-{admin,db,redis,sso}.yaml` and the old values (`nixlab secrets sync` no longer makes them).

#### Single sign-on clients: generated secrets, no `secretEnv` (#220)
- **`sso.clients.<id>.secretEnv` is removed** (it was never passed to Dex): a client that isn't `public = true` now gets a generated secret, in the Secret `sso-<id>` (key `client-secret`) in the client's `namespace` (default: its id). Remove `secretEnv`, run `nixlab secrets sync`, and point your app at that Secret. Client ids must be lowercase letters, digits and dashes, and can't be `nextcloud` or a catalog app with SSO.
- **Dex's email claim** is now `<identity>@auth.<domain>`, a valid address (Forgejo and Vaultwarden need one), instead of the bare user name.
- **Forgejo and Vaultwarden turn single sign-on on by themselves** in a lab with `sso.enable` (Kubernetes): run `nixlab secrets sync` for their client secrets, or set `apps.<name>.sso = false`.

#### exposure = "vpn": apps only VPN users reach; Vaultwarden is VPN-only by default (#219)
`exposure = "vpn"` (on `webApp`, `app`, `composeApp`, `chartApp`, `apps.<name>.exposure` and `statusPage.exposure`) serves an app only to your VPN users, as Nextcloud always was: no gateway route and no public DNS record; the VPN pod's Caddy serves its host at the VPN server address with its own certificate (one cert-manager Certificate per host in `wireguard-system`), proxying to the app's Service; Pi-hole resolves it there, ExternalDNS leaves it out and the edge proxy refuses it. `vpnGroups = [ "family" ]` (on the helpers and `apps.<name>`) lets in only those groups' users, 403 for the rest. Without Kubernetes, the master's Caddy serves it only to the VPN. `nix run .#routes` and `nixlab status` show each app's level. See [Who can reach an app](https://nixlab.sh/docs/adding-charts.html#who-can-reach-an-app-exposure).
- **Vaultwarden is VPN-only by default** (`apps.vaultwarden.exposure` was `"lan"`). A lab with Vaultwarden and the VPN off (`vpn.enable = false`; natively it's off unless you turn it on) is now refused: turn the VPN on, or set `apps.vaultwarden.exposure = "lan"`. With `apps.vaultwarden.auth = true`, set an exposure other than `"vpn"` (the login is the gateway's).
- **`exposure = "vpn"` needs the VPN** (and cert-manager on Kubernetes): it's an error naming the app, where it used to say "a later release".
- **The VPN pod's certificates** are mounted at `/certs/<Secret>/`, and its Caddy restarts when any of them is renewed.
- **Without Kubernetes, with VPN-only apps:** every VPN peer may reach the master's VPN address on ports 80 and 443 (Caddy decides who gets in), and lan apps then answer only admin peers at that address (others reach them where their group's networks allow, as before).
- **`nix run .#routes`** has a new column, REACH (the level), before APP; `--json` entries have `exposure`.

### Fixes
- **Longhorn's metrics come back after an upgrade (#223):** v0.33.0 let Prometheus past Longhorn 1.13's NetworkPolicies through a value of the Longhorn chart, but Longhorn only changes when someone syncs it by hand (Argo CD) or resumes it (Flux), so on upgraded labs Longhorn's scrape stayed down (`TargetDown`, no Longhorn alerts). The permission is now a NetworkPolicy of nixlab's own in `longhorn-system`, in a small app that syncs by itself (`longhorn-monitoring`); the chart value is gone, so the policy has one source.
- **A firewall reload no longer leaves a node unprotected (#223):** k3s' network policy controller rewrites the whole filter table (it saves it, then restores all of it a moment later), undoing whatever the firewall changed in between. A reload that ran then failed (`Chain 'nixos-fw-accept' does not exist`) and, as NixOS does on a failed reload, stopped the firewall; or it "succeeded" with rules missing, or twice over, and every later reload failed. With k3s running, the firewall's chains are now also built where nothing else writes, and a start or reload whose result differs, right away or a moment later, runs again (up to 3 times, each failure saying why; a broken configuration still fails); and nixlab's own firewall lines (the NodePort guard, native apps' container ports) can run again on what an older version or a failed run left.
- **A VPN user's missing key no longer takes the VPN down for everyone (#227):** Argo CD syncs the WireGuard app and `nixlab-secrets` independently, so the VPN pod can start before the Secret has a new user's public key. The init container then wrote `PublicKey =` with nothing after it (a failing `cat` inside `sed` didn't fail the script), wg-quick refused the whole file, and wg0 was down for every user while the pod showed Running. Now each key is read and checked first (present, a WireGuard key): a user without one is left out, with a warning in the `setup-config` log, and everyone else connects; without the server's private key the pod fails, saying why.
- **The VPN no longer waits for its HTTPS certificates (#227):** the VPN pod mounted the certificates of single sign-on and VPN-only apps unconditionally, so until cert-manager had issued every one (Let's Encrypt down, a rate limit) the whole pod sat at `FailedMount`, with no VPN at all. They're optional now: WireGuard comes up regardless, the pod's Caddy serves the sites whose certificate is there, and restarts by itself when one appears.
- **A certificate renewal no longer stalls the VPN's HTTPS (#227):** the VPN pod's Caddy restarts to pick up a renewed certificate, and Caddy waits for open requests forever by default: one long download kept every VPN-only app, `auth.<domain>` and single sign-on down, listeners closed. It now waits 10 seconds at most (`grace_period`). (The native gateway reloads Caddy instead, which keeps its listeners: unaffected.)
- **The WireGuard and DDNS images can be updated again (#227):** they were pinned by digest alone, which neither Renovate nor `nix run .#update` can update. They're `lscr.io/linuxserver/wireguard:1.0.20260223-r0-ls128` and `docker.io/badouralix/curl-jq:latest` now, with the same digests.
- **`nixlab routes` (and `move-app`) work in a repo made from the template (#227):** the render mkFlake builds into the tools was dropped on the way to them, so `routes` always said it needed your lab's render. The tests had passed it by hand.
- **Tests: a failing command in a multi-line step fails it (#227):** sandbox tests only checked a step's last command (the VM tests already ran steps with `set -e`). That hid five broken test steps, now fixed: `move-app --dry-run` tried a move to where the app already ran, so it never dry-ran anything; `nixlab doctor`'s two ignored that it exits 1 for the problems it reports; `nixlab wake`'s never checked its usage message (its exit code 2 failed the pipe); and `longhorn-prune-backups` declined exits 1, by design.

### Known issues
- **Cilium's LAN gateway** (`lanGatewayIp`) still isn't VM-tested; Traefik's allow-list and the VPN path are.
- **Catalog single sign-on is Kubernetes-only:** natively (and for catalog apps run natively in a k3s lab) Nextcloud, Forgejo and Vaultwarden have their own logins only.
- **Nextcloud on Kubernetes** runs nginx, PHP-FPM, PostgreSQL and Redis in one container (the catalog's translation of its NixOS module): verified in Docker and natively in a VM test, not yet on a real cluster.

### Upgrading
In this order:

1. **Nextcloud** (if you ran nixlab's own): it's a new install. Back up your files, calendars and contacts with Nextcloud's own tools first. Then remove `nextcloud = { ... }` from your settings, rename every `wireguardUsers.<name>.nextcloudUser` to **`ssoUser`** (same values: devices sharing one stay one account), set `apps.nextcloud.enable = true`, push, and restore into it. Delete `secrets/k8s/nextcloud/` and the old volumes in the `nextcloud` namespace once you're done.
2. **Vaultwarden** is VPN-only now: keep the VPN on, or set `apps.vaultwarden.exposure = "lan"`.
3. **Your own SSO clients:** remove `secretEnv` from `sso.clients`; each confidential client gets a generated secret in the Secret `sso-<id>` (key `client-secret`). Point your app at it.
4. **With `sso.enable`:** run `nix run .#secrets -- sync` for the new client secrets (Forgejo, Vaultwarden, Nextcloud and your own clients), or set `apps.<name>.sso = false` for an app that shouldn't use it.
5. **Check before pushing:** `nix flake check` (or a render) stops with a message on anything this release refuses.

## v0.33.0: apps private by default, the cluster's own key, nixlab start, settings in TOML or YAML

*Released 2026-11-30.*

### New

#### Your first lab without the docs: nixlab start (new)
One command on Linux or macOS, with or without Nix:

```sh
curl -fsSLO https://raw.githubusercontent.com/thatbagu/nixlab/main/tools/nixlab.sh
sh nixlab.sh start
```

It creates your lab's repo, writes nixlab's installer to a USB stick (the disk you confirm by typing its name), finds your machine on the network once it boots from it, pairs with it using the code on its screen, installs it, and ends with your apps' addresses and what to set on your router. One machine for now; add more with `nixlab add-node`.
- **A ready-made installer** for everyone, x86_64 and aarch64, attached to each release: no key inside; it shows a 6-digit pairing code and takes your key with it, then keys only.
- **`nixlab discover`** finds machines running it (mDNS); **`nixlab pair <address>`** gives one your key and proposes the disk to install on (the largest internal one, never USB).
- New: tested in CI (vm-pairing, a scripted run of the whole wizard, the macOS-side steps on a macOS runner), not yet on many real machines, and not yet on a real Mac. The manual way in Getting Started is unchanged.

#### Forgejo in the App Catalog (#204)
`apps.forgejo.enable = true`: git hosting at `forgejo.<domain>`. It keeps pull mirrors of the repositories you list in `apps.forgejo.mirrors` (none by default), e.g. a copy of a repo you depend on. On Kubernetes too, through the multi-service translator (Forgejo, its secrets step and the mirror job in one container).

#### A login page for any catalog app (#204)
`apps.<name>.auth = true` puts the lab's login page (vars.nix `auth`) in front of a catalog app, as for your own apps. Kubernetes only.

#### Settings in TOML or YAML
Your settings can be `vars.nix`, `vars.toml` or `vars.yaml`: the same settings, names and checks, so a lab built from the catalog needs no Nix. `nixlab init --format toml|yaml` (or `sh nixlab.sh new <dir> --format ...`) moves a `vars.nix` there, checking it reads back the same. `init`, `add-node` and `replace-node` edit the settings in their own format, and `add-wg-user` prints its entry in it. A repo with more than one settings file is refused (one with both `vars.nix` and `vars.toml` used to read `vars.nix`: remove the other). Why you might keep `vars.nix` anyway: [vars.nix, vars.toml or vars.yaml](https://nixlab.sh/docs/configuration.html).

#### Switch the gateway on a running cluster (#199)
Change `ingress.implementation` (Traefik ↔ Cilium's gateway) and deploy: the Gateway, with its certificates, moves to the new class, the old implementation's app goes, and the routes answer again at the same address. VM-tested both ways.

### Breaking

#### Apps are private by default: exposure (#209)
Every app now has an exposure level, `exposure = "lan" | "public" | "none"`, and the default is **`"lan"`**: only your LAN, the VPN (and the pod network) reach it; anyone else gets 403. Until now every routed app answered anyone who reached the gateway, so with port 443 forwarded (the edge proxy, a public site, the tunnel) every app was on the internet. An app that must be public says so: `exposure = "public"` on `webApp`, `app`, `composeApp`, `chartApp`, or `apps.<name>.exposure` for catalog apps. A host under one of `edge.domains` is public by default. `"none"` keeps the app without a route; `"vpn"` comes in a later release. nixlab's own pages: Pi-hole's and Grafana's are lan, the status page follows the new `statusPage.exposure` (`"lan"`), and the login page is public only if an app behind it is.
- **Traefik:** an allow-list middleware on each lan route (Traefik's CRD provider is now on whenever there's one).
- **Cilium's gateway:** lan apps move to a second gateway at a new address, `lanGatewayIp` (required once there's a lan route, Pi-hole's page included), open only to the LAN, the pod network and the VPN.
- **Refused:** lan apps with the tunnel (everything through it comes from the master's address: make those apps public), and with k3s' own load balancer on several nodes (it hides the clients' addresses: turn MetalLB on).
- **On one machine with k3s** (`profile = "single"`), Traefik now takes the node's ports 80 and 443 itself instead of through k3s' load balancer, which hid every client's address.
- **Public DNS:** public apps now get a DDNS record at your public IP (with Cloudflare); lan apps get none. nixlab published no app record before (Cloudflare's ExternalDNS only takes objects annotated `nixlab/public: "true"`, unchanged), so a public app no longer needs a hand-made `cloudflare.ddns.records` entry; one you keep wins over nixlab's.
#### Vaultwarden sign-ups are off by default (#206)
`apps.vaultwarden.signups` now defaults to false, like Forgejo's: anyone who found the page could make an account. For your first account, set it true, push, sign up, then remove it. A lab that relied on open sign-ups sets `apps.vaultwarden.signups = true`.

#### A misspelled app setting is an error (#206)
`apps.<name>` accepts only its typed settings (`enable`, `host`, `node`, `runtime`, `nixos`, `auth`, ...) and the ones its catalog entry documents: anything else (`apps.vaultwarden.singups`) is refused with the known settings listed, instead of silently ignored.

#### Nextcloud only for VPN users with `nextcloudUser`, with single sign-on (#206)
With `sso.enable`, Nextcloud now answers only VPN users with `nextcloudUser` (others get a 403), as without single sign-on; before, every VPN user got an account on first visit. A VPN user without `nextcloudUser` named like a Nextcloud account (`admin`, or another user's `nextcloudUser`) is refused: rename them or give them `nextcloudUser`.

#### The Signal and Telegram proxies are catalog apps, off by default (#197)
`signalProxy.enable` and `telegramProxy.enable` become `apps.signal-proxy.enable` and `apps.telegram-proxy.enable`, in the App Catalog. The Signal proxy is no longer on by default with Cloudflare. Both run on Kubernetes only. The old settings fail with a message saying where they went.

#### Native apps refuse the settings they can't apply (#212)
`nixlab.app` and `nixlab.composeApp` with `runtime = "native"` silently dropped most `webApp` settings: `vpnEgress` (the app's traffic went out directly, with no VPN and no kill switch), `resources`, `runAsUser`, `responseHeaders`, `args`, `hostAliases`, `routeRules`, `sidecars`, `extraResources`, `extraVolumes`/`extraMounts`, `replicas`, `serviceAccountToken`, and misspelt settings; composeApp also dropped `devices`. Now `resources` (Podman's `--memory`, `--memory-reservation`, `--cpus`), `runAsUser` (`--user`, and the data is that user's), `hostAliases`, `args`, `responseHeaders` (on the gateway, Kubernetes' or Caddy) and composeApp's `devices` work natively; every other one is an error naming the app and the setting, with what to do instead. With a NixOS module (`nixos`), the container settings (`command`, `args`, `devices`, `resources`, `runAsUser`, `hostAliases`) are refused: set their equivalent in the module. Also refused on both runtimes: `storage` on `nixlab.app` (its volumes are `state`; it was overwritten), and `image`, `command`, `args` or `storage` on `nixlab.composeApp` (they come from the Compose file). The full table: [`nixlab.app`](https://nixlab.sh/docs/app-modules.html#nixlabapp).

#### Compose keys nixlab can't carry over are refused (#212)
`nixlab.composeApp` read only `image`, `ports`, `volumes`, `environment`, `entrypoint` and `command`, and silently dropped everything else, `privileged`, `network_mode`, `secrets` and `user` included. Now `user` (numeric), `working_dir`, `cap_add`/`cap_drop`, `extra_hosts`, `tmpfs` (in memory) and the routed service's `devices` carry over on both runtimes; `depends_on`, `healthcheck`, `restart`, `container_name`, `labels`, `logging`, `expose`, `links` and `networks` are ignored as documented; any other key is an error that names it.

#### env and secretEnv reach a NixOS-module app, or are refused (#212)
A native app with `nixos` ignored `env` and `secretEnv` (its sops secrets were made but given to no unit). They now go to its systemd service: the one named like the app, else the one with its `state`. If its module has neither, the node's configuration fails with a message (name the app like its service, or set the environment in the module).

#### The catalog's proxies refuse `host`, `node` and `auth` (#212)
`apps.signal-proxy` and `apps.telegram-proxy` are placed and routed by the platform at fixed names, so `apps.<name>.host`, `.node` and `.auth` on them were silently ignored. Setting them is now an error that says to remove them. Their render is unchanged.

#### Renovate fails without its token (#212)
The template's `renovate.yml` passed every day with only a warning when the `RENOVATE_TOKEN` secret was missing, while nothing updated the repository. It now fails with a message: add the token, or delete the workflow if you update another way ([Updates](https://nixlab.sh/docs/updates.html)).

### Fixes
- **The cluster gets its own age key, not the nodes' (#213):** the master put the nodes' age key into the cluster (the Secret `sops-age` in `argocd` or `flux-system`) so Argo CD or Flux could decrypt `secrets/k8s/`. That key also opens `secrets.yaml`: the disk passphrase, the k3s token, the cluster SSH key, password hashes and every VPN user's private key. Anyone allowed to read Secrets there, or who took over the repo server, could decrypt it from the repo. The cluster now gets a key of its own, `cluster_age_key` in `secrets.yaml`, a recipient of `secrets/k8s/` only; without GitOps the master decrypts with it too. `nixlab init` creates it; existing labs keep the old behaviour, with a warning, until they run `nixlab secrets split-key` ([The cluster's key](https://nixlab.sh/docs/secrets.html#the-clusters-key)).
- **NodePorts are kept to the LAN (#207):** `lan.restrictClusterPorts` only filtered NodePorts in the input rules, but they're forwarded to pods before those see them, so every LoadBalancer Service's NodePort (Pi-hole's DNS, WireGuard, the gateway or edge proxy, its `edge.tcp` ports) answered on every node, from anywhere. A forward rule now drops NodePort connections from outside `lan.subnet` and the pod network, and with MetalLB or Cilium (whose eBPF the rule can't see) nixlab's LoadBalancer Services have no NodePorts at all. Existing Services keep theirs until recreated (`kubectl delete service <name>`).
- **Native apps on another node than the gateway are reachable (#207):** a NixOS-module app's port was only opened without Kubernetes, so a gateway pod on another node (masqueraded as that node) couldn't reach it. It now takes the nodes' fixed addresses.
- **Cilium needs `metallbPool` (#207):** without one (or with `profile = "single"`), Cilium's address pool was empty and no service got an address, silently. Both are configuration errors now; on one machine, use flannel (the default).
- **The VPN without Kubernetes enforces the groups as on Kubernetes (#207):** a demoted or removed user kept their forwarding rules until a reboot (they were removed with the new config's list); they're now a chain of their own, refilled whenever the VPN restarts. Every peer reached the master's apps (80/443): now only admins and groups whose networks include its address. VPN clients' DNS is Pi-hole on the master, at the VPN address (it pointed at `piholeIp`, which nothing answered natively), and restricted peers may reach it. An unknown `group` is a configuration error (natively it meant no access); `admin` ignores `allowedNetworks` on both.
- **Changed Secrets roll the pods using them (#207):** pods only read Secrets at start, so a new password waited for their next restart. Workloads using nixlab's Secrets carry a hash of the encrypted files in their pod template (`nixlab.dev/secrets-hash`).
- **`nixlab secrets set` asks before replacing a database's password (#207):** Postgres keeps the password it was created with, so `set nextcloud_db_password --generate` locked Nextcloud out. It now says how to change it in the database (`ALTER USER`) and asks; in a script it needs `--force`.
- **No `vpn.<domain>` DDNS record without the VPN (#207)**, on Kubernetes (the native timer already left it out).
- **The edge proxy refuses the single sign-on host too (#207):** like Nextcloud's, it's VPN-only.
- **Pi-hole's stale records, documented (#207):** Pi-hole has no registry for external-dns to tell its records from yours, so a removed app's name stays; the docs say how to delete it.
- **The login lets in only `auth.allowedEmails` (#206):** oauth2-proxy was also given the email domain `*`, which lets every account in whatever the emails file says: any GitHub or Google account passed `auth = true`. Only the emails file is left.
- **The login trusts only Traefik's forwarded headers (#206):** the forward-auth middleware passed the client's own `X-Forwarded-*` headers to oauth2-proxy (`trustForwardHeader`); now Traefik sets them from the request. The session cookie stays for the whole domain, which the login across app hosts needs; the docs now say what that means.
- **Pods don't get a Kubernetes API token (#206):** `webApp`, `database` and the Signal and Telegram proxies set `automountServiceAccountToken = false` (`webApp`'s `serviceAccountToken = true` for an app that needs it), and the database and the proxies' containers can't escalate privileges.
- **The Signal proxy's image is pinned (#206):** `nginx:stable-alpine` becomes a version with its digest, which Renovate updates.
- **cert-manager is scraped again (#205):** the scrape config asked for a port named `tcp-prometheus-servicemonitor`, but cert-manager's Service calls it `http-metrics`, so `CertificateExpiringSoon` and `CertificateNotReady` could never fire. A test now reads the port name from the rendered chart.
- **Longhorn is scraped again (#205):** Longhorn 1.13's NetworkPolicies let only its own pods reach longhorn-manager, so Prometheus was refused and the Longhorn alerts couldn't fire. The chart's `networkPolicies.metricsScrapeSources` now lets the monitoring namespace's Prometheus in.
- **An alert when a scrape job finds nothing (#205):** `ScrapeJobMissing` (light flavor) fires when one of nixlab's scrape jobs has no target at all, which `TargetDown` can't see.
- **Alerting watches itself (#205):** the light flavor scrapes Alertmanager and alerts on failed notifications, rule evaluation failures and configuration reloads that fail.
- **More Argo CD states alert (#205):** `ArgoAppSyncUnknown` (a comparison error, for 30 minutes) and `ArgoAppProgressingTooLong` (an hour).
- **Continuous deploys report failed builds (#205):** a commit that failed to build never reached comin's post-deploy hook, so `NixlabUpgradeFailed` stayed silent; its post-build hook now records the failure.
- **Failed systemd units alert (#205):** node-exporter on Kubernetes reads systemd (over the host's D-Bus), and `NodeSystemdUnitFailed` (light flavor and without Kubernetes; the full flavor has the chart's `NodeSystemdServiceFailed`) fires after 15 minutes: failed restic backups and DDNS runs included.
- **DDNS (#205):** a run fails when any record failed (not only the last one), a failed lookup no longer creates a duplicate record, and a record whose `proxied` setting changed is updated even when its IP didn't.
- **Cilium's gateway works (#199):** NixOS' reverse-path filter dropped the traffic of Cilium's proxy to the pods, so the gateway answered 503. It's off with Cilium (Cilium does its own source checks); flannel's is unchanged. Switching back to Traefik also frees the address Cilium's Service held.
- **`nixlab restore` replaces instead of merging (#208):** it said a volume's contents were replaced, but files written since the backup survived the restore. VolSync now deletes them (`enableFileDeletion`).
- **Restores pause Flux too (#208):** `nixlab restore`, `restore-nextcloud-db` (and `restore-all`) paused only Argo CD for the apps they stop, so with Flux the next re-apply could start an app in the middle of its restore. They now suspend the app's Kustomization, and resume it after (also when the restore fails). An engine already paused stays paused.
- **`nixlab restore` finds a chart's StatefulSet (#208):** a volume from `volumeClaimTemplates` (the documented `chartApp` case, `backupClaims = [ "data-gitea-0" ]`) wasn't matched to its StatefulSet, so the restore waited 10 minutes for its pod and gave up. It now also stops the workloads owning the pods that mount the volume (a ReplicaSet's Deployment, a StatefulSet).
- **`nixlab.database` is backed up as dumps (#208):** per-app backups copied the live PGDATA volume, inconsistent on local storage. Like Nextcloud's, it now gets a nightly `pg_dump` (`backups.dumpSchedule`) onto `<name>-dumps`, which is what's backed up, and `nixlab restore-db <namespace>/<name>` restores one (`restore-all` restores them all). A failed dump alerts (`KubeJobFailed`). The live volume's repository (`volsync/<namespace>-<name>-data`) stays in S3 with its old backups, and gets no new ones.
- **VolSync's restic caches leave Longhorn's backups (#208):** each 1Gi cache was in Longhorn's nightly backups (every volume without recurring-job labels is). They now use the class `longhorn-nobackup`, whose volumes join no backup group. Existing caches keep their class until you delete them (VolSync makes a new one at the next backup; [Per-app backups](https://nixlab.sh/docs/backups.html#per-app-backups)). Prometheus' volume stays in Longhorn's backups on purpose.
- **Native apps' backups (#208):** their schedule was read in local time and anything but `M H * * *` silently became "daily"; it's now in UTC like Kubernetes', with `M H * * D` and `*/N` steps too, and a schedule a timer can't express is refused. `retain.within` now applies. And the app stops for its backup (a minute or so), so its files, a database's included, are copied at rest. Apps with `stateOn = "nas"` aren't backed up by restic (the NAS's snapshots keep them): now documented.
- **The backup docs no longer promise one repository layout in both runtimes (#208):** Kubernetes has a repository per volume (`<namespace>-<claim>`), native apps one per app (`<namespace>-<name>`); unchanged, as changing it would orphan existing backups.
- **`nixlab move-app` (#208):** a NixOS-module app with DynamicUser now lands where its node keeps it (`/var/lib/private/<dir>`); an app moving to native stops on Kubernetes first (its GitOps engine paused until you push), so nothing it writes after the copy is lost; a catalog image takes over files copied in with another owner; catalog apps move too (it says what to set in `vars.nix`); Compose apps are refused with a message instead of moving nothing.

- **`nix run .#routes` tells the truth about backups (#212):** it said "backed up" for every app with volumes even with per-app backups off (it read the volumes apps declare, not the ones backups cover), and for every native app with its data on its node, backups on or not. It now reads what per-app backups cover, native apps' backups included, and counts a chart's StatefulSet volumes (`volumeClaimTemplates`, as in `backupClaims = [ "data-gitea-0" ]`), which showed as "-".
- **`nixlab status` shows what it promised (#212):** each node's NixOS generation (its number, the running system and `nixos-version`) and the last success of the backup jobs (Longhorn's `backup-daily`, the database dumps, the off-site copy). A kubectl query that fails is reported as an error with a non-zero exit, instead of "none" or "all healthy".
- **Renders that fail open an issue (#212):** the template's `k8s-render.yml` now also runs on changes to `charts/` (your Helm charts, which Renovate updates) and `vars.toml`/`vars.yaml`/`vars.yml`, and a failed render opens one issue labelled `render-failure` (later failures comment on it) instead of leaving the cluster on the old manifests without a word.
- **Catalog images (#212):** `systemctl show` answers the property asked (`MainPID`, `ActiveState`, `SubState`, `Result`, ...; it printed the same marker for any), and an `Environment=` value with quotes (`"A=b c"`) keeps its spaces, as systemd reads it. The [catalog page](https://nixlab.sh/docs/catalog.html) now lists the unit settings a container doesn't enforce on Kubernetes (`ProtectSystem`, `PrivateDevices`, `SystemCallFilter`, `CapabilityBoundingSet`, ...) and what holds instead, and a test keeps that list complete. The images rebuild once (their tag follows the translator).
- **The template's monitoring comment (#212)** describes the default flavor, `"light"` (Prometheus and Alertmanager, ~0.5 GB), and what `"full"` adds (Grafana, ~1.5 GB).

### Under the hood
- **Longhorn updates come one minor version at a time** (Renovate): each minor is its own pull request and none merges by itself. Longhorn only supports upgrading one minor at a time; v0.32.0 moved it from 1.11 to 1.13 in one step (fine for a fresh install; a lab on 1.11 should sync Longhorn through 1.12 when it can).

### Known issues
- **node-exporter's systemd collector** reads the host's D-Bus for `NodeSystemdUnitFailed` (#205): VM-tested, not yet on real nodes.
- **Cilium's LAN gateway** (`lanGatewayIp`, #209) isn't VM-tested yet; Traefik's allow-list is.
- **Tailscale users counting as LAN** for `exposure = "lan"` is unverified.
- **`nixlab start` is new:** tested in CI (the pairing, a scripted run, its macOS-side steps), not yet on many real machines, and not yet on a real Mac.
- **Longhorn's alerts stay off on upgraded labs** until Longhorn is synced once by hand (Argo CD) or resumed once (Flux): the permission for Prometheus to scrape it is in Longhorn's own app. Fixed in the next release.
- **A firewall reload can fail on a node** while k3s rewrites its rules, leaving the firewall stopped (`switch-to-configuration` exits 4): `systemctl restart firewall` on that node fixes it. Fixed in the next release.

### Upgrading
In this order; the build stops with a message on anything it can't take, so `nix flake check` (or a render) after changing the version shows what's left:

1. **Decide which apps are public.** Every app is now `"lan"` unless it says otherwise: give each app people reach from the internet (or through the tunnel) `exposure = "public"` (`apps.<name>.exposure = "public"` for catalog apps). A host under `edge.domains` reached through the edge proxy counts: mark it too. With Cilium's gateway, set `lanGatewayIp` to a free address in your pool (not the one your router forwards). With the tunnel, lan apps are refused: make them `"public"` or `"none"`. With `metallb.enable = false` on several nodes, lan apps are refused: turn MetalLB on.
2. **Move the proxies:** `signalProxy.enable` → `apps.signal-proxy.enable`, `telegramProxy.enable` → `apps.telegram-proxy.enable`. The Signal proxy is no longer on by default with Cloudflare. If the Telegram proxy was what turned the edge proxy on, set `edge.enable = true` yourself, or your edge domains and `edge.tcp` ports go with it.
3. **Fix what's now refused:** misspelled or unknown `apps.<name>` settings, settings native apps can't apply, Compose keys nixlab can't carry over, `host`/`node`/`auth` on the proxies. Each error names the setting and what to do.
4. **Vaultwarden:** sign-ups are off by default. If you relied on them, set `apps.vaultwarden.signups = true`.
5. **Nextcloud with single sign-on:** only VPN users with `nextcloudUser` get in now; give it to everyone who should.
6. **Give the cluster its own age key:** `nix run .#secrets -- split-key`, then commit and push `.sops.yaml`, `secrets.yaml` and `secrets/k8s/`. Once the master is deployed, Argo CD or Flux uses the new key, and pods using nixlab's Secrets restart once (the files were re-encrypted). Until you do, the nodes warn when they're built. The old key was in the cluster: if you have reason to think someone read it, `nixlab rekey` and rotate what `secrets.yaml` holds.
7. **Cilium on one machine** (`profile = "single"`, or no `metallbPool`) is now an error: use flannel, the default.
8. **Renovate:** the template's workflow fails without `RENOVATE_TOKEN` now. Add the token, or delete the workflow if you update another way.
9. **Longhorn on 1.11** (if you skipped v0.32.0's sync): go through 1.12 first; Longhorn upgrades one minor at a time.

## v0.32.0: the App Catalog, switching GitOps engines live, several machines without Kubernetes

*Released 2026-11-29.*

### New

#### The App Catalog (#160, #162, #163)
Popular self-hosted apps, each turned on with one line: `apps.jellyfin.enable = true;`. The first apps: Jellyfin, Vaultwarden and Uptime Kuma (the list: [App Catalog](https://nixlab.sh/docs/catalog.html)).
- **One definition, both runtimes:** each app is its NixOS module from nixpkgs. Natively it runs as that service; on Kubernetes nixlab turns the same module into a container image, built on your nodes (no registry), so switching runtimes runs the same package, version and settings.
- **Where it runs:** on Kubernetes when the lab runs k3s, natively otherwise; `apps.<name>.runtime` overrides it per app. An app that only runs natively runs next to k3s; one that only runs on Kubernetes needs k3s, and says so.
- **Your settings:** `apps.<name>.nixos` is NixOS configuration applied over the catalog's, in either runtime.
- `nixlab status` lists each catalog app, how it runs and where.

#### Change the platform's apps and the nodes (#161)
- **`overrides.<app>.values`** (or `.releases.<release>`): Helm values over nixlab's, for the platform's own apps (Traefik, cert-manager, Longhorn, ...).
- **`overrides.nixos`:** NixOS configuration for every node, over nixlab's.
A misspelled app name is reported.

#### Switch the GitOps engine on a running cluster (#169)
Change `gitops.engine` (Argo CD ↔ Flux), or turn GitOps off: the master removes the engine no longer in use, leaving everything it deployed for the new one, which takes it over as it is. Argo CD's Applications lose the finalizer that would delete their resources, and Flux's Kustomizations stop pruning, before either goes. VM-tested both ways on a running cluster: the apps keep their Deployments, volumes and data.

#### A static public IP, or no DDNS (#172)
- **`cloudflare.publicIp = "203.0.113.7"`:** the public records (`vpn.<domain>`, the proxies', your `cloudflare.ddns.records`) point there, with no IP lookups; checked hourly.
- **`cloudflare.ddns.enable = false`:** no DDNS job; you keep the records.
Without Kubernetes, DDNS now uses the same script as the cluster, so records pinned to their own address (`ip = ...`) work there too (they were ignored).

#### Several machines without Kubernetes, tested (#167)
A lab with `kubernetes.enable = false` on two machines is now VM-tested: an app on each behind the master's gateway, the worker's ports closed to the LAN, both machines monitored, and the master's apps carrying on when the worker goes down.

#### New labs use the newest release, and Renovate brings the next ones
`nix flake init -t github:thatbagu/nixlab/<version>` and `sh nixlab.sh new` start a repo pinned to the newest release (`github:thatbagu/nixlab/vX.Y.Z`) instead of nixlab's `main`. Renovate's preset now opens a pull request for each new nixlab release, with `flake.lock` updated to match: patch releases merge by themselves once CI passes, minor releases wait for you.

### Security

#### Node exporters reachable from the whole LAN (#167)
With `monitoring.enable`, every node accepted node-exporter (9100) and the SMART exporter (9633) from the entire LAN subnet, so any device on the network could read each node's system details. Now only the lab's own nodes reach them (with Kubernetes, the nodes' addresses, or the LAN as before when a node has no fixed address), and without Kubernetes only the master.

### Fixes
- **Apps turned off under Argo CD kept running (#187):** an app no longer rendered (turned off in `vars.nix`, a removed app file) lost its Argo CD Application, but its workloads stayed in the cluster for good. Now they go with it. Volumes, CRDs, namespaces and the Gateway stay, and turning Longhorn off still leaves Longhorn in place, so storage is never removed from under volumes.
- **Cilium's gateway had no GatewayClass (#187):** `ingress.implementation = "cilium"` rendered none, so nothing served the Gateway, on a fresh install as well. Cilium's gateway isn't VM-tested end to end yet, and in testing it still answered 503 to apps: keep Traefik (the default) until a later release, which also brings switching the gateway on a running cluster.
- **Changes to Cilium's settings needed a reboot (#187):** Cilium reads them only at start, and nothing restarted it on a change. Now its operator and agents restart when their config changes.
- **Argo CD in a lab without Secrets (#169):** its repo server needed the age key, which the master places only when there are Secrets, so it never started and Argo CD never synced.
- **nixlab's update tool found none of its pinned images (#191),** since its folders moved: image digests and tags weren't updated.
- **Without Kubernetes, the other machines' disk alerts (#191):** the master could no longer reach their SMART exporters after the exporters were closed to the LAN (#167). Fixed before release.
- **Renovate's chart updates came with a stale hash (#183):** nixlab's own tools refused to run in its repository after its folders moved, so Renovate couldn't recompute chart hashes.

### Under the hood
- **One shared library (#164):** `lib/` holds the functions every part of nixlab uses (nodes, settings priorities, the catalog, the app helpers), given to every module as `nixlab`; the code moved from `system/` to `modules/nixos`, `modules/k8s` and `modules/vars`. Your `flake.nix` and `apps/` don't change.

### Known issues
- **Your own SSO clients can't have a client secret yet** (`sso.clients.*.secretEnv` isn't passed to Dex): apps that sign in without one (a public client) work. See [Single Sign-On](https://nixlab.sh/docs/sso.html#limits).
- **Cilium's gateway** (`ingress.implementation = "cilium"`) isn't verified end to end: keep Traefik, the default.

### Upgrading
If your `flake.nix` says `github:thatbagu/nixlab` with no version, it follows nixlab's `main`. Pin it to a release to get tested releases and their pull requests: `inputs.nixlab.url = "github:thatbagu/nixlab/v0.31.1";`, then `nix flake update nixlab`.

Nothing else to change: every new feature is off until you turn it on. One behaviour change: with Argo CD, an app you turn off is now removed from the cluster (its data stays). Before, it kept running; anything you turned off earlier is still running, and you can delete it by hand. Fixing nodes reached by IP: if your nodes have fixed addresses (`nodes.<name>.address`) and something other than nixlab's Prometheus scraped their exporters from another machine on the LAN, it no longer can.

## v0.31.1: only the edge proxy reaches the gateway

*Released 2026-11-28.*

### Security

#### Only the edge proxy reaches the gateway (#152)
With the edge proxy on (`edge.enable`), Traefik takes each client's address from the PROXY protocol, and it trusted that from the whole pod network. Any pod in the cluster could connect to Traefik directly and claim any client address, getting past IP-based access rules and into the logs as someone else.

A NetworkPolicy now lets only the edge proxy (HAProxy) reach Traefik's listeners. Traefik's health checks and metrics stay reachable. The policy is enforced by k3s's network policy controller with flannel, the default, and by Cilium with `network.stack = "cilium"`. CI checks both directions: HTTPS still flows through the edge, and a pod going around it is refused.

### Upgrading
Nothing to change. Labs without `edge.enable` aren't affected.

## v0.31.0: a homelab without Kubernetes, continuous deploys, Compose apps, per-app login

*Released 2026-11-28.*

### New

#### A homelab without Kubernetes (#96, #97, #106)
`kubernetes.enable = false` runs the whole platform as plain NixOS services on one machine, with no k3s:
- Caddy as the gateway, with HTTPS from Let's Encrypt (Cloudflare DNS) or an internal certificate authority;
- Pi-hole for LAN DNS and ad blocking, with blocklists;
- a WireGuard VPN, with per-group access limits;
- Prometheus and Alertmanager, with the same alert rules as on Kubernetes;
- a status page, dynamic DNS, and per-app backups.

Every app runs natively (`runtime = "native"`). `nixlab init` now asks whether you want one machine kept simple (no Kubernetes), one machine with Kubernetes, or a cluster. See "Without Kubernetes" in the docs.

#### Continuous deploys of the nodes (#91, #98, #99, #107)
`autoUpgrade.mode = "continuous"` deploys each commit to `main` to your nodes within about a minute (with [comin](https://github.com/nlewo/comin)), instead of overnight.
- **Staggered:** masters go first, then each next node `autoUpgrade.staggerSeconds` (default 60) later.
- **A failed deploy** leaves the node on its last good generation.
- **`nixlab status`** shows each node's last deployed commit and whether it worked.
- **`binaryCache = { url; publicKey; }`:** nodes download their upgrades from your binary cache (e.g. Cachix, filled by the template's CI) instead of building them.

#### Apps
- **`nixlab.composeApp` (#93, #104):** a Docker Compose file as one app, on Kubernetes or natively under Podman, routed and backed up like any other.
- **`auth = true` (#100):** a login page (oauth2-proxy with the lab's SSO) in front of any app, not only over the VPN.
- **`stateOn = "nas"` (#92):** a native app's data on the nixlab NAS, so moving the app to another node is a restart.
- **`devices` (#94):** pass a device (e.g. `/dev/ttyUSB0`) through to an app. On Kubernetes, the app is pinned to the node that has it.
- **`healthcheck`, status page and `nixlab routes` (#94):** a generated status page with uptime monitors for your apps, and `nixlab routes` lists every route (host → app, runtime, node).

#### Machines and tools
- **`nixlab replace-node` (#101):** a new machine in place of a node: drains it, installs the new one under the same role and cleans up.
- **Network boot (#105):** `nixlab netboot` is now tested end to end. An empty machine boots nixlab's installer over the LAN, ready for `nixlab install`, and the installer image builds much faster.
- **Remote access through a VPS (#97):** `tunnel` (in `vars.nix`) reaches your lab through a small VPS you name (rathole), for connections behind CGNAT, with no open port at home. nixlab configures the VPS too (`nixosModules.tunnel-server`).
- **`nix run .#vm` (#94):** your own lab as a local VM, with its real config and test secrets, to try changes before pushing.
- **Leak guard (#94):** the template's pre-commit hook, and `nixlab doctor`, refuse private keys, `.env` files and unencrypted Secret files.

### Security

**SSO, on the VPN (#119), affecting earlier releases too:** any VPN user could log in through the SSO as someone else (another user's ID, email and groups, e.g. into their Nextcloud). Caddy stripped only one of the identity headers Dex reads. Now it strips all of them. **Upgrade if you use `sso.enable`.**

**NAS shares (#119):** users listed in `readOnlyUsers` could write. Shares are now read-only except for their `users`.

Found by a code review of this release's new network-facing code before it shipped (#117):
- **Native container apps:** their port was reachable from the whole LAN, past the gateway's HTTPS and any login (Podman's port forwarding skips the firewall's input rules). Now only the lab's own machines reach it, and a VM test checks this from a second machine on the LAN.
- **`auth = true` on a native app:** silently dropped. It's now refused with what to do instead, until the native gateway can put a login in front.
- **VPN without Kubernetes:** a removed user kept access until a reboot. Changing the peers now restarts WireGuard.
- **The tunnel's VPS:** the token was readable by every local user. It's now root only.

### Fixes

#### Clear messages for common `vars.nix` mistakes (#116)
Typos inside a section or a node (`monitoring.enabel`) get a "did you mean" warning instead of being silently ignored. The template's placeholder SSH key is flagged, and `nixlab install` refuses it, since you couldn't log in afterwards. So is the example domain with Cloudflare on. A disk without `/dev/`, a time zone that isn't `Region/City`, and a missing `hosts/<name>/hardware-configuration.nix` each get a message saying how to fix it. Type errors now name `vars.nix`.

#### More from the review (#117)
- DDNS records pinned with `ip = ...` (the tunnel setup) are no longer moved to your public IP.
- Compose apps with `stateOn = "nas"` keep their volumes on the NAS (before, they silently stayed on the node).
- Without Kubernetes, disk health (SMART) is monitored and alerts.
- With continuous deploys, no more false "upgrade not running" alerts after quiet days.
- Per-app login with Cilium's gateway, or OIDC without an issuer, is refused at render time instead of failing later.

#### `nixlab-backup-now` waits for the backup it started (#113)
If a volume's backup was already running (e.g. the first one, right after the volume appeared), `backup-now` could report done before your data reached S3. `reinstall` and the migration runbook use it right before wiping a machine. It now waits for a running backup to finish before starting its own, and fails loudly if VolSync reports a backup that didn't run after the request.

#### The command-line tools (#118)
- **`nixlab rekey`:** following its printed steps, `--finish` could remove the old key while your Kubernetes Secrets in git were still encrypted for it alone, breaking every app that uses them. The steps now include `secrets/k8s/`, and `--finish` checks that the new key opens every Secret first. **If you rekeyed with an earlier version:** check that your current key opens every file: `for f in secrets/k8s/*/*.yaml; do sops -d "$f" >/dev/null || echo "$f"; done`. Re-encrypt any it lists with the key that still opens them (`SOPS_AGE_KEY_FILE=<that key> sops updatekeys -y <file>`).
- **`nixlab move-app`:** apps with two or more volumes no longer fail halfway.
- **`nixlab replace-node`:** keeps the old node's settings (an encrypted node's replacement is encrypted too), and checks everything before changing anything.
- **`nixlab reinstall`:** stops when the node doesn't come back instead of carrying on. `--new-cluster` is only accepted for the only master, where it belongs. A reinstalled master of a multi-master cluster can rejoin.
- **`nixlab secrets set`:** a private key piped in keeps its final newline (OpenSSH refused it without).
- **The leak guard:** also checks staged files that were deleted from disk, and files with non-ASCII names.

#### Nodes, VPN and NAS (#119)
- **Tailscale, the NAS and the UPS** now work when a node's key in `nodes` differs from its hostname, as in the template (`nodes.master = { hostname = "mymaster"; }`). Before, they were set up nowhere. They can be named by either.
- **Rollback:** nodes keep two weeks of system generations. The weekly cleanup deleted every old one, so the documented rollback to the previous generation wasn't possible.
- **The VPN on Kubernetes** recovers from a container restart instead of crash-looping until its pod is deleted.
- **k3s** cleans up a previous cluster's pod network after its state is wiped.
- **Argo CD:** a namespace holding both an app's Secret and a backed-up volume's no longer shows as a shared resource, OutOfSync.
- **NAS:** a pool from another machine (moved disks) gets a clear "import it" message instead of advice to wipe its disks. A native app on the NAS without state paths no longer breaks the NAS setup.

#### Pi-hole blocks ads from the first boot (#115)
Without Kubernetes, Pi-hole could boot with ad blocking silently off: it missed the signal to load its blocklists while still starting up. The loader now checks that a listed domain is blocked and reloads Pi-hole until it is.

#### A fresh cluster comes up about 11 minutes sooner (#95)
Argo CD retried failed syncs with a backoff of up to 5 minutes, so the last apps of a new cluster waited idle. It now retries every minute at most.

#### Renovate (#105, #109)
- **Flake inputs:** Renovate now refreshes `flake.lock` in a weekly pull request (nixpkgs: NixOS, k3s, the kernel). Before, branch-following inputs were never updated.
- **Commit author:** commits are authored by `renovate[bot]`, not Renovate's default author, which is a real GitHub account.
- **No token:** the workflow skips with a warning instead of failing every day.

### Upgrading
Nothing to change in `vars.nix`: every new feature is off until you turn it on.

Repos created from the template before this release keep their own copies of the template's files. Worth copying from `template/` if you want them:
- `.github/workflows/renovate.yml`: the commit author fix and the skip without a token;
- `.github/workflows/ci.yml`: pushing node builds to your binary cache (for `binaryCache`);
- `.githooks/pre-commit`: the leak guard (`git config core.hooksPath .githooks`).

## v0.30.0: native apps; secrets migrate keeps multi-line values intact

*Released 2026-11-25.*

### New

#### Apps that run natively on a node (#87, #88)
An app (`nixlab.app`) can now run directly on a node instead of in Kubernetes, from its image under Podman or from its NixOS module. It keeps what a Kubernetes app gets: HTTPS through the gateway, persistent data, its Secrets, and per-app backups into the same repositories as Kubernetes apps. `nixlab move-app <app> native|kubernetes` moves an app between the two, with its data. See "On Kubernetes or natively on a node" in Adding Apps.

### Fixes

#### `nixlab secrets migrate` keeps multi-line values intact (#89)
v0.29.0's `migrate`, and `sync` when copying a value between Secrets, dropped a value's trailing newline. A private key without its final newline doesn't load: on a live cluster, an OpenSSH host key stopped loading and would have broken its SSH server at the next restart. Values are now copied byte for byte.

**If you already migrated with v0.29.0** and have multi-line values (SSH or TLS keys): check them. `nixlab secrets get <value>` shows what's stored. Set the right one with `nixlab secrets set <value>`, or with `sops set` on its file in `secrets/k8s/`.

#### Native apps no longer break multi-machine setups' tests (#89)
Since native apps, the multi-machine VM tests failed with "infinite recursion": native apps derived their NixOS modules from module arguments. The node's module list now carries them.

#### `nixlab move-app` (#89)
`move-app` is a `nixlab` command, like the rest.

### Upgrading
Nothing to change in `vars.nix`.

## v0.29.0: nixlab <command>, secrets per file (migration needed), lifecycle tools, Cilium

*Released 2026-11-24.*

### Upgrading: one step required
**Kubernetes Secrets moved out of `secrets.yaml`** into one encrypted file each, under `secrets/k8s/` (#82). After upgrading, in your repository:

```sh
nixlab secrets migrate
git add secrets/k8s .sops.yaml secrets.yaml && git commit -m "secrets: one file per Kubernetes Secret" && git push
```

Until then, the `nixlab-secrets` app can't render, and changes to secrets don't apply. Existing Secrets and running apps aren't affected meanwhile.
- **If you pass your own `secretsFile` to `mkNixlab`:** also pass `secretsDir = ./secrets/k8s;`.
- **Your own render workflow:** make sure it also runs on changes under `secrets/`.
- **Use v0.29.1 or later to migrate:** v0.29.0's `migrate` drops the trailing newline of multi-line values, such as SSH or TLS private keys, which then don't load.

### New

- **One command: `nixlab <command>`** (#85), on your workstation and on the nodes, with `nixlab help` and a generated Command line page. The older forms (`nix run .#X`, `nixlab-X`) keep working.
- **Secrets, one file per Kubernetes Secret** (#82). `nixlab secrets list | sync | set | get | edit | migrate`. Apps can declare their own Secrets.
- **Lifecycle tools** (#81): `nixlab add-node`, `upgrade`, `status`, `doctor`. Settings can also live in `vars.toml`, apps can come from Helm charts (`chartApp`), and there's a migration runbook.
- **Cilium** as the network stack and gateway (#84), opt-in.
- **`nixlab.database`** (#83): PostgreSQL for an app, with a generated password.
- **Renovate** for updates (#79). `nixlab update` stays for updating yourself.
- **Typed settings** (#75, #86): `vars.nix` is checked against types, with a readable settings reference.
- **Community docs** (#80): showcase, costs, issue templates, contributing.

_These notes were corrected: the release was first published listing only #85._

## v0.28.0: Flux as an alternative to Argo CD

*Released 2026-11-24.*

### New

#### Flux as an alternative to Argo CD (#71)
`gitops.engine = "flux"` deploys the same render with Flux instead of Argo CD. The default stays `"argocd"`, and an Argo CD setup's render is unchanged.

- **Sync waves:** each app waits for the wave before it (`dependsOn`).
- **Longhorn:** suspended, Flux's version of a manual sync; the bootstrap applies it once.
- **Bootstrap:** a `flux-bootstrap` unit on the master, plus the `flux` CLI.
- **Monitoring:** the Flux controllers are scraped, with a new `FluxNotReady` alert. Each engine only gets its own GitOps alerts.
- **Tests:** the `vm-flux-bootstrap` VM test syncs every layer of a fresh cluster through Flux.

#### Fix
`nix run .#update -- vm-images` no longer exits silently when an image pattern matches nothing.

### Upgrading
Nothing to change in `vars.nix`. With Argo CD (the default), nothing changes.

_These notes were corrected: the release was first published with the notes meant for the next one._

## v0.27.0: nixlab-longhorn-prune-backups

*Released 2026-11-24.*

### New

#### `nixlab-longhorn-prune-backups`: clear out backups of volumes that no longer exist (#78)
Longhorn never deletes the backups of a deleted volume: a removed app, or every volume of a cluster rebuilt with `--new-cluster`. On a live cluster, a few rebuilds left 34 such backup sets next to the 11 of its live volumes.

On a master with Longhorn backups, `sudo nixlab-longhorn-prune-backups`:
- lists the leftovers, with each one's last backup
- deletes them once you confirm
- keeps ones newer than 7 days (`--older-than <days>`), so a rebuild's old backups survive while you check the new cluster.

`reinstall --new-cluster` points to it when it's done.

### Upgrading
Nothing to change in `vars.nix`.

## v0.26.2: KubeJobFailed clears after a later success; backup schedule time zones documented

*Released 2026-11-23.*

### Fixes

#### `KubeJobFailed` no longer fires forever after one hiccup (#76)
Kubernetes keeps a CronJob's last failed run. A single DDNS run that failed during maintenance kept `KubeJobFailed` firing, and repeating to the notification channel, for two days, while every later run succeeded. A scheduled job's failed run now stops counting once a later run of the same CronJob succeeds. Other failures still alert. In the full monitoring flavor, nixlab's rule replaces the chart's.

#### Docs: which clock the backup schedules use (#77)
Longhorn's volume backups (`backups.schedule`) and the Nextcloud database dump (`dumpSchedule`) run in the **nodes' time zone** (`timezone`), not UTC as the docs said. Per-app backups (`backups.apps.schedule`) do run in UTC.

### Verified on a live cluster
An unattended night, checked the next morning:
- **Upgrades:** all three nodes upgraded on schedule, one after another.
- **Backups:** every Longhorn and per-app backup succeeded.
- **Longhorn restore:** a fresh Longhorn backup restored into a new volume and matched the live data.

### Upgrading
Nothing to change in `vars.nix`. If you set `backups.schedule` thinking it was UTC, it's in your nodes' time zone.

## v0.26.1: pod traffic on the node's own interface; deploys don't hang on the founder guard

*Released 2026-11-22.*

### Fixes

#### Pod traffic between nodes on the right interface (#72)
flannel, which carries pod traffic between nodes, picked the interface with the default route, even when k3s was given the node's address. On a node with a second network (Wi-Fi next to Ethernet, a VPN holding the default route, a VM's NAT), pods on different nodes couldn't reach each other. A node with `nodes.<name>.address` now carries pod traffic on the interface that holds that address. Found by the new two-machine VM test (#73).

#### Smaller fixes (#72)
- **The founding-master guard (v0.26.0) no longer hangs deploys.** When it refused to start a second cluster, k3s kept restarting and `nixos-rebuild` never returned. The deploy now finishes, with the message in the journal.
- **No stale pod network after a role switch.** After a reinstall or switching a node's role in place, the old cluster's pod network leftovers gave the first pods addresses nothing routes. They're cleared when k3s starts without its state.

### Verified on a live cluster
- **Renewed certificates:** after a forced renewal, the VPN proxy served the new certificate within a minute by itself, and VPN auto-login kept working.
- **Upgrade alerts:** a failed nightly upgrade reached ntfy as `NixlabUpgradeFailed` about a minute later, and cleared once fixed.
- **Restore drill:** every per-app backup restored from R2 onto another machine and matched the live data: WireGuard's files, Pi-hole's database and lists, a valid Nextcloud database dump, Nextcloud's files and config.

### Upgrading
Nothing to change in `vars.nix`.

## v0.26.0: renewed certificates picked up; single sign-on and HA conversion fixed

*Released 2026-11-21.*

### Highlights

Found by trying, on a live 3-node cluster, the setups that had only run in VMs: high availability, single sign-on, and the single-node profile.

#### The VPN proxy picks up renewed certificates (#67)
**This affects every setup.** Caddy, the VPN proxy in front of Nextcloud, reads its certificate only at start, and its admin API is off. After cert-manager renewed the certificate, Caddy kept serving the old one (seen live). So at the old one's expiry, VPN access to Nextcloud would have broken. Caddy now restarts when its certificate changes.

#### Single sign-on works with Nextcloud, on and off (#67)
- **Nextcloud couldn't reach Dex at all.** Inside the cluster, `auth.<domain>` is a cluster address, and Nextcloud refuses those, so every OIDC login ended in a 404. That's now allowed while SSO is on.
- **The provider setup no longer gives up.** It ran once, before Dex's certificate existed, and never again. It now waits for Dex.
- **Turning SSO off no longer locks everyone out.** It used to leave Nextcloud sending everyone to a Dex that was gone. It's now cleaned up.

Verified live: two existing users were signed in through Dex into their own accounts, then back to the VPN header login when SSO was turned off.

#### Turning workers into masters (#66)
- **Converting workers no longer splits the cluster.** A worker whose hostname sorted before the existing master's started a second, empty cluster. New `nodes.<name>.clusterInit = true` marks the master that has the cluster. A founding master now refuses to start a new cluster while another master answers.
- **Masters should have fixed addresses.** Nodes join a master by name when it has none, and the LAN's DNS can be Pi-hole, inside the cluster, so a converted node couldn't join. A master without `address` now gets a warning on every build and deploy.
- **Faster failover:** pods leave a dead node after 60 s instead of Kubernetes' 300 s (`k3s.deadNodeTolerationSeconds`).
- **The conversion docs are fixed.** They couldn't work as written; they also now say to restart Longhorn on a converted node.

Verified live: three masters, the founder killed, the API carried on, then back to one master.

#### Tests (#63)
- **`vm-bootstrap`:** a fresh cluster with every layer bootstraps through Argo CD from git, by itself.
- **`vm-upgrade`:** the previous release's render, then this one over it, applied to a cluster, to catch what only breaks on upgrade.

#### Docs (#68, #69)
- The navigation is grouped into sections: Get started, Configure, Nodes and hardware, Network and access, Run it, Develop nixlab.
- On a single node, Pi-hole's admin page is at `http://pihole.home/admin/`.

### Upgrading
Nothing to change in `vars.nix`.
- **With several masters:** give each its `address`, and mark the one that founded the cluster with `clusterInit = true`.
- **To turn workers into masters:** follow the updated steps in Configuration → High availability.

## v0.25.0: as-of restores find same-day backups; nix run .#rekey

*Released 2026-11-21.*

### Highlights

#### Restores "as of" a backup find it, even later the same day (#65)
restic's `forget` kept only the newest backup of each day. A `--new-cluster` rebuild backs everything up, then the new cluster takes its first backup of its fresh volumes the same day, and that backup's `forget` deleted the rebuild's. `restore-all --as-of` then silently restored an older snapshot. On a live cluster, Pi-hole and WireGuard came back as they were a day earlier. Per-app backups now also keep **every backup of the last 7 days** (`retain.within`). With one backup a day, that costs nothing extra.

#### `nix run .#rekey`: replace the age key safely (#62)
The documented manual steps could leave nodes unable to decrypt `secrets.yaml`. `rekey` adds the new key next to the old one everywhere (your workstation, every node, the cluster's copy) and re-encrypts `secrets.yaml` for it. After you push, `rekey --finish` removes the old key everywhere.

#### Docs (#64)
- A **troubleshooting** page: symptom → which tool to run.
- What nixlab's **version numbers** mean for you.

### Upgrading
Nothing to change in `vars.nix`. If you set `backups.apps.retain` yourself, consider adding `within = "7d";`.

## v0.24.2: backups keep working after a restore

*Released 2026-11-21.*

### Fix
**Backups keep working after a restore.** A restore could leave its restic lock in the repository. Every later backup then saved its snapshot but failed at `forget` ("repository is already locked"), and the volume's backup stayed Failed. `nixlab-restore` and `nixlab-restore-all` now make the next backup unlock the repository first, using VolSync's own mechanism (#61).

Found after an unattended `--new-cluster` rebuild of a live cluster, where Nextcloud's backup failed on every run.

### Upgrading
Nothing to change in `vars.nix`. If a volume's backup fails with "repository is already locked" since an earlier restore, run `sudo nixlab-backup-now <namespace>/<claim>` once after setting its ReplicationSource's `spec.restic.unlock` to any new value.

## v0.24.1: a fresh cluster's first Longhorn sync creates its namespace

*Released 2026-11-21.*

### Fix
**A fresh cluster bootstraps by itself.** The bootstrap started Longhorn's first sync without the app's sync options or retry, so the sync failed with `namespaces "longhorn-system" not found`. The failure was final, and every later sync wave waited on Longhorn. The sync now creates the namespace and keeps retrying (#60).

Found by the fully unattended `nix run .#reinstall -- <master> --new-cluster` on a live 3-node encrypted cluster. With this fix applied by hand, that run finished by itself: all 28 apps came back, every volume and Nextcloud's database were restored, and the data was identical before and after.

### Upgrading
Nothing to change in `vars.nix`. This matters only when a cluster is created; running clusters aren't affected.

## v0.24.0: the getting-started guide works as written; safe power cuts after upgrades; upgrade alerts

*Released 2026-11-20.*

### Highlights

Found by a readiness pass on a live 3-node cluster: a newcomer's walk through the getting-started guide, a security scan, VPN access tests with real peer keys, and power cuts during upgrades.

#### The getting-started guide works as written (#52)
- **`nix flake check` no longer fails on the template's example.** The example names its node `master` with hostname `mymaster`, and four modules confused the two (`attribute 'mymaster' missing`).
- **Tools take a node's hostname too.** `install`, `reinstall`, `unlock` and `wake` accept `mymaster` as well as `master`, as the guide writes it.
- **`nix run .#init` adds what's missing.** It runs before `vars.nix` is filled in, so a node set to `encrypt = true` afterwards had no disk passphrase, and install stopped. Run `init` again: it adds the missing secrets and leaves the rest alone.

#### Power cuts right after an upgrade (#58)
On real hardware, a power cut even **3 seconds after a finished upgrade booted the previous system**: the new boot menu was still in the FAT boot partition's write cache. GRUB's install now flushes it, and the same cut boots the new system.

#### Alerts for nixlab's own failures (#56)
With monitoring on, `NixlabUpgradeFailed` fires when a node's nightly upgrade fails, and `NixlabUpgradeNotRunning` when one hasn't run for 3 days. Before, a node silently stayed on an old version.

#### Security (#51)
- **`lan.restrictClusterPorts`** (opt-in): the ports the nodes use among themselves (API, kubelet, flannel's unauthenticated VXLAN, MetalLB, NodePorts) answer only `lan.subnet`. Recommended once `lan.subnet` is right.
- **The docs say plainly** that `sudo` needs no password, so your SSH key is root on every node.

The scan found nothing else open: the kubelet and the API reject anonymous requests, and SSH is keys-only.

#### Smaller fixes
- **Nextcloud knows its own address** for links made outside a request, like emails from background jobs and federated cloud IDs. Before, those read `localhost` (#53).
- **Leftover pods get cleaned up.** After a node restart, the pods that ran on it stayed listed (`Error`, `Completed`) next to their replacements. Masters now delete those hourly; Job pods stay (#54).
- **CI** retries image-download flakes and caches the VM tests' images (#57).

Also verified live: VPN groups are enforced as documented (admin gets everything; family gets only DNS and Nextcloud), VPN auto-login creates the Nextcloud account on first visit, certificates renew, and DDNS follows the public IP.

### Upgrading
Nothing to change in `vars.nix`. Once your `lan.subnet` is right, consider `lan.restrictClusterPorts = true;`.

## v0.23.1: reinstall encrypted nodes; fresh clusters bootstrap by themselves

*Released 2026-11-20.*

### Fixes
Found by running the fully automated `nix run .#reinstall -- <master> --new-cluster` on a live cluster whose nodes are all encrypted (#50).

- **Reinstalling an encrypted node works.** Its `/persist` is inside LUKS, which GRUB can't read, so the installer didn't boot: the node fell back to NixOS, and nothing was erased. `reinstall` now detects this and boots the installer through iPXE: a tiny iPXE on the node's plain boot partition, booted once (falling back to NixOS), fetches it over HTTP from another node.
- **Longhorn's first sync on a fresh cluster no longer fails** with "app project default not found". The bootstrap waits for Argo CD's default project first.
- **The gateway no longer stalls a fresh cluster.** Traefik rejects a Gateway outright while its certificates don't exist yet, which v0.22 didn't account for. A Gateway rejected only for missing certificates now counts as healthy; any other rejection is still Degraded.

Result: an encrypted master rebuilt from scratch over the network, the workers joining, and every volume and Nextcloud's database restored, with data identical before and after.

### Upgrading
Nothing to change in `vars.nix`.

## v0.23.0: unlock encrypted nodes remotely

*Released 2026-11-20.*

### Highlights

#### `nix run .#unlock -- <node>`: unlock an encrypted node remotely
When a node's TPM doesn't unlock its disk (say, after a firmware update), the node waits in its boot stage. `unlock` reaches it over SSH, gives it the recovery passphrase from `secrets.yaml`, waits for it to boot, and **enrolls its TPM again**, so the next boot unlocks itself. It replaces the manual `ssh -p 2222` and `systemd-cryptenroll` steps (#45).

#### The boot stage keeps the node's usual address
The boot stage's DHCP identified itself differently from the booted system's (DUID vs. MAC), so the router handed it another address each time. On a test node that was `.130`, then `.132`, never its usual `.129`, and remote unlock couldn't find it. It now asks by MAC and gets the node's usual address (#45).

Both were tested on real hardware (Beelink EQ12, Intel N100) with the TPM slot removed on purpose: the boot stage came up on the usual address, `unlock` unlocked the node and re-enrolled the TPM, and the next reboot unlocked unattended.

#### Monitoring: room for Prometheus
The light flavor's Prometheus used ~660Mi of its 768Mi limit on a 3-node cluster, and it grows while replaying its WAL after a restart. The limit is now 1536Mi (request 512Mi) (#48).

#### Docs: network boot on Intel N100 mini PCs
The firmware lists no PXE entry even with the network stack on, and pixiecore's chain-loaded iPXE hangs. **iPXE with an embedded script** (DHCP, then the installer over plain HTTP from another node) boots the installer fine (#49).

### Upgrading
Nothing to change in `vars.nix`. An encrypted node gets the new boot stage with its next upgrade.

## v0.22.1: the parent Application follows upgrades

*Released 2026-11-20.*

### Fix

#### The parent Application follows nixlab upgrades
The bootstrap applied the parent Application (`apps`) only once, on a fresh cluster, and nothing else manages it. So its settings never reached clusters bootstrapped earlier, e.g. v0.22.0's sync retries. The bootstrap service now re-applies it at boot. It's idempotent and touches only that object (#47).

### Upgrading
Nothing to change. Deploying this version to your master applies it.

## v0.22.0: rebuild from scratch, fresh clusters bootstrap by themselves

*Released 2026-11-20.*

### Highlights

Found by rebuilding a live cluster's only master from scratch (encrypted) and restoring it from backups. The data came back intact, but a fresh cluster needed manual help at seven points. It doesn't anymore (#46).

#### Rebuild the cluster from scratch: `nix run .#reinstall -- <master> --new-cluster`
Reinstalls the only master, which starts a new, empty cluster, and brings everything back:
1. Backs up every volume (and a fresh dump of Nextcloud's database) right before.
2. Reinstalls the master remotely, encrypted if `encrypt = true`.
3. Lets the workers forget the old cluster's certificates and join the new one.
4. Waits for Argo CD to bring the apps back from git.
5. Restores every volume as it was before the reinstall.

Without per-app backups, it tells you the apps come back empty.

#### A fresh cluster bootstraps by itself
- **Longhorn** is manual-sync, and its Application blocked every later sync wave. The bootstrap now syncs it once.
- **Longhorn's pre-upgrade hook** waited forever for a service account only the sync creates. It's off, as Longhorn recommends for Argo CD.
- **The gateway** stayed Degraded until cert-manager, in a later wave, issued its certificates: a deadlock. A Gateway is now healthy once its controller accepted it.
- **Every app keeps retrying** a failed sync (backoff up to 5 minutes) instead of giving up after 5 attempts.
- **nixlab-secrets** no longer puts Roles into namespaces that another app owns. Those namespaces don't exist yet on a fresh cluster, which was a regression from v0.19.0. There's a scoped ClusterRole instead, and the Job creates the namespace if needed. Kubernetes can't limit "create" to a name, so in that case the Job may create Secrets in any namespace; get, patch and update stay limited by name.

#### Restores that can't go wrong quietly
- **`sudo nixlab-restore-all --as-of <time>`** restores every volume as it was at that time. A new cluster's first backups are of its **empty** volumes, so "latest" would restore nothing.
- **`sudo nixlab-restore-nextcloud-db [<dump>]`** restores Nextcloud's database from a dump and **sets up the database user again**: a dump doesn't contain it, so Nextcloud couldn't log in. Then it tells sync clients the server went back in time. It replaces the manual `kubectl run` + `pg_restore` steps in the docs.
- `nixlab-restore` no longer prints the `--as-of` time twice.

### Upgrading
Nothing to change in `vars.nix`. Longhorn is manual-sync, so press **Sync** on the `longhorn` app once to drop its pre-upgrade hook.

## v0.21.0: reinstall a running node remotely

*Released 2026-11-19.*

### Highlights

#### `nix run .#reinstall -- <node>`
Reinstalls a running node from scratch, over SSH, with nobody at the machine. For example, to turn on [encryption](https://nixlab.sh/docs/encryption.html) or to start clean. `install` can't do this itself: running nixlab nodes have kexec disabled on purpose, and kexec hangs some hardware anyway (Intel N100 mini PCs).

The node reboots into a NixOS installer put on its own disk, booted once through GRUB: a real reboot, which falls back to NixOS if the entry fails. The installer reboots back into NixOS by itself on a panic, on a hang (hardware watchdog), or if it isn't claimed within 15 minutes. Then `install` runs, the node rejoins the cluster, and Longhorn forgets its old disk so replicas rebuild onto the new one. It refuses the only master, since that would start a new cluster.

Ran on real hardware: an encrypted reinstall of a worker in a live 3-node cluster, with unattended TPM unlock (#43).

#### `nixlab-longhorn-reset-node <node>` (on masters)
After a reinstall, Longhorn still expects the node's old disk ("record diskUUID doesn't match the one on the disk") and schedules no replicas there. This forgets the stale disk record and its replicas, so Longhorn adds a fresh disk. It refuses if any volume would lose its last healthy replica. `reinstall` runs it for you.

### Upgrading
Nothing to change in `vars.nix`. Deploy this version to your masters before using `reinstall`, since it needs the new helper there (it checks before erasing anything).

## v0.20.0: recovering from dead nodes, alerts for per-app backups

*Released 2026-11-18.*

### Highlights

#### Apps recover from a dead node by themselves
When a node hangs or loses power, rather than shutting down, its Longhorn volumes stay attached to it. On a live cluster, Pi-hole (the LAN's DNS) and Nextcloud's database couldn't start on another node until their pods were force-deleted by hand. Longhorn's [pod deletion policy when a node is down](https://longhorn.io/docs/latest/references/settings/#pod-deletion-policy-when-node-is-down) is now `delete-both-statefulset-and-deployment-pod`: once Kubernetes marks the node down, Longhorn deletes those pods so they start elsewhere with their volume (#42).

#### Alerts for per-app backups
Nothing alerted when a [per-app backup](https://nixlab.sh/docs/backups.html#per-app-backups) (VolSync) failed. With monitoring and `backups.apps` on, Prometheus now scrapes VolSync's metrics (both flavors), and **`AppBackupOutOfSync`** fires when a volume's last scheduled backup failed or didn't finish before the next one was due, for an hour (#42).

#### Docs
- **Monitoring flavors:** the default `light` flavor has **no Grafana**; Grafana comes with `monitoring.flavor = "full"`. The docs used to describe the full stack as the default. They now have a flavor table and light's service names.
- **Network boot (PXE):** the official guides (NixOS manual and wiki, pixiecore, iPXE, nixos-images, nixos-anywhere), and what was found on Beelink EQ12 mini PCs.

### Upgrading
Nothing to change in `vars.nix`. Longhorn is manual-sync, so press **Sync** on the `longhorn` app once to apply the new setting.

## v0.19.1: monitoring app reaches Synced

*Released 2026-11-18.*

### Fix

#### Monitoring: the app reaches Synced
After v0.19.0 dropped Alertmanager's `minReadySeconds: 0`, the monitoring app (light flavor) still showed OutOfSync. The API server fills in `apiVersion`, `kind`, `volumeMode` and `status` on a StatefulSet's claim templates, and with server-side apply Argo CD reports that as drift forever. Claim templates can't change after creation, so Argo CD now ignores `/spec/volumeClaimTemplates` on the app's StatefulSets (#40).

### Upgrading
Nothing to change. The monitoring app turns Synced after its next sync.

## v0.19.0: fixes from a live cluster upgrade

*Released 2026-11-18.*

### Highlights

Fixes found by moving a live 3-node cluster from v0.8 to v0.18. If you run monitoring on more than one node, or have Nextcloud backups on, update.

#### Backups: Nextcloud's database dumps now reach the backup target
Longhorn's nightly backup skipped volumes that were detached when it ran. Nextcloud's dumps volume is attached only while the dump job runs, so **its dumps were never backed up** (only the copy made at setup). Longhorn now backs up detached volumes too (#36).

If you've had `backups.enable` on, the dumps volume gets its first nightly backup after this update. Per-app backups (`backups.apps`) already covered it.

#### Monitoring: every node is scraped, not just Prometheus's own
Prometheus reaches node-exporter (9100) and the SMART exporter (9633) at each node's address. Traffic to the other nodes arrived from a node's LAN address, and their firewalls dropped it. On a multi-node cluster, only the node running Prometheus had metrics, and the rest fired `TargetDown`. With monitoring on, both ports are now open to `lan.subnet` only (#38).

#### Argo CD: no more apps stuck OutOfSync
- **Shared namespaces:** nixlab-secrets no longer declares a Namespace that one of your apps already declares (e.g. with Pod Security labels). That caused a `SharedResourceWarning` and kept both apps OutOfSync (#39).
- **Alertmanager:** the chart's `minReadySeconds: 0` is dropped. The API server removes it, so the monitoring app never synced (#39).

#### Install
- **Reinstalling a running node:** `nix run .#install` now checks first whether the machine has kexec disabled, which a running nixlab node always does (`security.protectKernelImage`). If so, it stops and points to the installer USB, instead of failing halfway (#37).
- **Hardware where kexec hangs:** Adding Nodes documents this. Nothing is erased, but the machine needs a power cycle. Seen on Intel N100 mini PCs with I226-V NICs (#37).
- **`lib.mkTools`:** a repo that uses `mkNixlab` directly can get `install`, `add-wg-user` and the other helpers, with its own layout (#37):

  ```nix
  nixlab.lib.mkTools {
    vars = import ./homelab/vars.nix;
    paths = { vars = "homelab/vars.nix"; secrets = "secrets/secrets.yaml"; hosts = "homelab/hosts"; };
  }
  ```

#### Docs
The required secrets table lists `backup_restic_password`, `disk_encryption_passphrase` and `monitoring_ntfy_url`.

### Upgrading
Nothing to change in `vars.nix`. Longhorn is manual-sync, so press **Sync** on the `longhorn` app once to pick up the detached-volume setting.

## v0.18.0: per-app backups, one-app restores

*Released 2026-11-14.*

### Highlights

#### Per-app backups, restored one app at a time
Longhorn's backups restore a whole volume. **Per-app backups** ([VolSync](https://volsync.readthedocs.io) with [restic](https://restic.net)) back each app's volumes up on their own, and restore **one app** to any backup without touching the others. They need no Longhorn, so they're also how a single node gets backups. See [Backups & Restore → Per-app backups](https://nixlab.sh/docs/backups.html#per-app-backups).

```nix
backups = {
  target = "s3://homelab-backup@auto/longhorn";
  s3Endpoint = "https://<account-id>.r2.cloudflarestorage.com";
  apps.enable = true;   # schedule, retain (daily/weekly/monthly), extra volumes
};
```

- **What's covered:** every `nixlab.webApp` volume automatically, nixlab's own (Nextcloud's files and its database dumps, Pi-hole, the VPN), and any you list.
- **Storage:** one encrypted, deduplicated restic repository per volume under `<target>/volsync/`.
- **Restore one app:** `sudo nixlab-restore nextcloud/nextcloud-nextcloud [--as-of 2026-11-10T08:00:00Z]`. It stops the app (pausing Argo CD for it), restores, then starts it again.
- **Back up right away:** `sudo nixlab-backup-now <namespace>/<volume>`.
- **Opt-in:** existing setups don't change. Turning it on needs `backup_restic_password` in `secrets.yaml`; `nix run .#init` creates it for new setups.
- **Also installs** Kubernetes' volume snapshot API (snapshot-controller), which k3s doesn't ship.

Tested in a new VM test against an S3 server: a file is backed up, changed, and restored, with the app running again.

## v0.17.0: the whole platform on one machine (profile = "single")

*Released 2026-11-14.*

### Highlights

#### The whole platform on one machine
`profile = "single"` runs nixlab on a single mini PC, old laptop or Raspberry Pi 4/5. See [Single Node](https://nixlab.sh/docs/single-node.html).

| | On a cluster | On one machine |
|---|---|---|
| Storage | Longhorn (3 copies across nodes) | k3s' local storage |
| Service addresses | MetalLB: a LAN address per service | **all on the node's address** |
| Deploying the apps | Argo CD from git | k3s applies them (the nightly upgrade updates them) |
| k3s' state | etcd | SQLite |

Everything else stays: the gateway with HTTPS, Pi-hole, the VPN and single sign-on, Nextcloud, monitoring, the NAS, the UPS.

**Measured** in the new VM test: about **1.3 GB of RAM** for the platform with the OS. 4 GB is comfortable for your apps.

```nix
profile = "single";
nodes.home = { hostname = "home"; master = true; disk = "/dev/nvme0n1"; address = "192.168.1.20"; };
```

#### Also
- **The template:** gets `profile = "cluster"`. Argo CD, MetalLB and Longhorn now default from the profile, so their explicit `= true` lines are comments. Cluster setups render as before.
- **The system journal** is capped at 64 MB of RAM (1 GB on disk) on every node.
- **ExternalDNS** reaches Pi-hole through its in-cluster service.
- **Without Argo CD**, charts' self-test pods are no longer applied.

## v0.16.0: nixlab without installing Nix (Linux, macOS)

*Released 2026-11-12.*

### Highlights

#### nixlab without installing Nix (Linux and macOS)
Your workstation no longer needs Nix. One script runs every helper command, with nothing installed system-wide and no root:

```bash
curl -fsSLO https://raw.githubusercontent.com/thatbagu/nixlab/main/tools/nixlab.sh
sh nixlab.sh new myhomelab && cd myhomelab
sh ../nixlab.sh init
sh ../nixlab.sh install worker1 root@192.168.1.21
sh ../nixlab.sh sops secrets.yaml
```

Anywhere the docs say `nix run .#<tool> -- <args>`, use `sh nixlab.sh <tool> <args>`. If Nix is already installed, the script uses it.

- **Linux:** Nix's official static build, with its packages in `~/.cache/nixlab` (Linux user namespaces make them look like a normal install).
  - **Ubuntu 23.10+** blocks user namespaces by default. The script says so and offers the one-line fix (`sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`, until the next reboot), or installing Nix.
- **macOS:** a small Linux VM with Apple's built-in virtualization ([Lima](https://lima-vm.io), also in `~/.cache/nixlab`), running the Linux way. Your home folder is shared and your ssh-agent forwarded, so keys and files land in the usual places.
  - The first run downloads a VM image; after that, commands start in seconds.
- **Every download** is pinned and checked against its SHA-256. `sh nixlab.sh doctor` shows what the script would use.

**Tested:** clean Ubuntu 24.04 machines without Nix (create a repo, render, run a tool; the blocked case), in CI on every change.

**Not yet tested:** the macOS VM path on a real Mac (CI's macOS runners can't start VMs), and a full `install` through the script. Reports welcome.

See [Getting Started](https://nixlab.sh/docs/getting-started.html#prerequisites).

## v0.15.0: NAS (ZFS, SMB/NFS shares, snapshots)

*Released 2026-11-12.*

### Highlights

#### NAS: file shares, snapshots and a self-healing pool
One node's extra disks become a NAS for the family's laptops and phones. See [NAS](https://nixlab.sh/docs/nas.html).

- **A ZFS pool** (single disk, mirror, raidz1/raidz2) created once on the disks you list. A disk that isn't empty is refused, never erased. An existing pool is imported after a reinstall, never recreated.
- **SMB shares** with their own read/write and read-only users. Each person's password is `nas_password_<name>` in `secrets.yaml`. They show up under "Network" in Windows.
- **NFS**, optionally per share, for Linux machines.
- **Snapshots**, hourly, daily and monthly: right-click a file in Windows → Previous Versions, or browse `.zfs/snapshot`.
- **A monthly scrub** that repairs silent corruption, and with monitoring a `ZfsPoolUnhealthy` alert when the pool loses a disk.
- **LAN only**, like everything else; from outside, use the VPN or Tailscale.

Tested in a new VM test:
- a mirror on two empty disks;
- per-user SMB access, and a wrong password refused;
- a snapshot as a previous version;
- an NFS mount;
- the firewall limited to the LAN;
- the pool and its data back after a reboot.

## v0.14.0: encryption at rest, faster checks

*Released 2026-11-12.*

### Highlights

#### Encryption at rest
Set `encrypt = true` on a node, **when installing it**, to keep its whole disk encrypted: the system, `/persist` (secrets, the age key) and Longhorn's volumes. A disk taken out, thrown away or sent for repair is unreadable. See [Encryption at Rest](https://nixlab.sh/docs/encryption.html).

- **The passphrase:** `nix run .#install` encrypts the disk with your recovery passphrase (`disk_encryption_passphrase` in `secrets.yaml`), then **enrolls the machine's TPM**. Nodes keep booting unattended, through nightly upgrades and power cuts.
- **The fallback:** if the TPM can't unlock it, SSH into the node's boot stage on port 2222 with your cluster key; it asks for the passphrase.
- **Options:** `diskEncryption.tpm = false` (always unlock by hand) and `remoteUnlock = false`.
- **The limits:** it protects removed or discarded disks, not a whole stolen machine that unlocks itself. The docs explain the trade-off.

For an existing node, reinstall it to switch.

Tested in a new VM test: an install onto a machine with a TPM, then checks that the disk is LUKS, the passphrase opens it and the TPM is enrolled.

#### Faster, sturdier checks
- **`nix flake check` in your repo is now evaluation-only for each node, as intended.** It used to build every node's whole system: slow, and up to ~46 GiB of downloads on a fresh machine. Your CI's "Build every node" step still builds them, and the weekly update now builds each node explicitly.
- **nixlab's own CI:** the quick checks are split across three jobs.

## v0.13.0: UPS shutdown, Wake-on-LAN, graceful node shutdown

*Released 2026-11-12.*

### Highlights

#### UPS: a clean shutdown on a power cut, and back on by itself
Plug a UPS into one node by USB and set `ups.enable` (docs: [Power](https://nixlab.sh/docs/power.html)). nixlab runs [NUT](https://networkupstools.org) on every node. When the battery runs low:
1. the other nodes shut down first, and the UPS node waits for them;
2. the UPS node shuts down last, then tells the UPS to cut its output;
3. when power returns, machines set to "restore on AC power loss" boot, and the cluster comes back.

`shutdownAtCharge = 50` shuts down earlier than the UPS's own low-battery signal. Needs `ups_password` in `secrets.yaml`.

#### Wake-on-LAN
`nodes.<name>.wakeOnLan = { interface; mac; }` lets a powered-off node be started over the network. The masters wake those nodes whenever they boot, so after a power cut only the master needs "restore on AC power loss". `nix run .#wake -- <node>` (or `--all`) does it from your laptop.

#### Graceful shutdown, for every shutdown
Nodes now stop their pods in order before going down: up to 60 seconds, with critical pods last. This applies to every shutdown, including the nightly upgrade reboots, so databases aren't killed mid-write.

Tested in a new VM test: a simulated UPS goes on battery with its battery low, the worker powers off, then the master.

## v0.12.0: remote access over Tailscale

*Released 2026-11-11.*

### Highlights

#### Remote access over Tailscale, no open port needed
WireGuard needs a port forwarded on your router and a reachable public IP; behind carrier-grade NAT (common on mobile and some fiber) you can't get either. With `tailscale.enable`, the masters join your tailnet as **subnet routers** and advertise your LAN, so your phone or laptop reaches the homelab from anywhere, as if at home.

- Works with Tailscale's service or your own [Headscale](https://headscale.net) (`loginServer`).
- Several routers take over from each other; `routers` picks which nodes.
- The auth key (`tailscale_auth_key` in SOPS) is only used when a node first joins; its identity is kept on `/persist`.
- Nextcloud and single sign-on recognize you by your WireGuard address, so they stay WireGuard-only.

Setup (an ACL `autoApprovers` entry, a tagged auth key, split DNS to Pi-hole): [Remote Access](https://nixlab.sh/docs/remote-access.html).

Tested in a new VM test against Headscale: a client on another network reaches a LAN-only machine through the master.

## v0.11.0: incremental updates, no nixhelm, phone alerts and disk health

*Released 2026-11-11.*

### Highlights

#### Incremental updates, one at a time
The weekly update no longer lands everything in one batch that any single failure blocks. Every flake input, Helm chart and pinned image with an update is its own job, tested with the checks it affects:
- **passes** → committed to `main`, one commit per update;
- **fails**, or is a **new major chart version / new image tag** → its own pull request, rebuilt weekly until you merge or close it.

`nix run .#update -- list` shows what has an update, `apply <id>` applies one. The logic lives in nixlab, so your repo's workflow improves when you update nixlab. See [Updates](https://nixlab.sh/docs/updates.html).

#### Helm charts pinned in nixlab, no more nixhelm
The platform's charts are pinned one file each in `system/k8s/charts/<repo>/<chart>/default.nix` (nixidy's own layout) and updated individually. Your own charts go in `charts/` in your repo, and a pin there overrides nixlab's. The rendered manifests are unchanged.

**Breaking:** an app of yours using a nixhelm chart that nixlab doesn't ship needs a `charts/<repo>/<chart>/default.nix` ([Adding Apps](https://nixlab.sh/docs/adding-charts.html#a-helm-chart)).

**Updating the workflow:** copy `template/.github/workflows/update.yml` over your repo's `.github/workflows/update.yml` once.

#### Alerts on your phone (ntfy) and disk health
- `monitoring.alerts.ntfy.enable` sends alerts to the ntfy app: no account, bot or phone number. Store `https://ntfy.sh/<random topic>?template=alertmanager` as `monitoring_ntfy_url`.
- With monitoring on, every node reports its disks' SMART health. New alerts: `DiskSmartFailing`, `DiskCriticalWarning`, `DiskSectorsGrowing`, `DiskWornOut`, `DiskHot`, `DiskHealthUnknown`.

See [Monitoring & Alerts](https://nixlab.sh/docs/monitoring.html).

#### Docs
Diagrams on the docs site follow its theme and are readable in dark mode.

## v0.10.0: secrets through git, decrypted in the cluster

*Released 2026-11-11.*

### Highlights

#### Secrets through git, decrypted in the cluster
`secrets.yaml` stays the one place for every secret, and app secrets no longer need a Colmena deploy: add the secret, commit, push.

- The render carries `secrets.yaml` **as it is in your repo, encrypted**, plus a script naming only which key goes into which Secret.
- The new `nixlab-secrets` app's Job decrypts it in memory with your age key and applies the Secrets server-side, before the apps sync. Every change runs it again.
- Decrypted values never reach git, CI, the render, Argo CD, the Job's logs or an annotation (checked by the VM tests).
- The render **refuses a plaintext `secrets.yaml`**, so it can't be published by mistake.
- The master only places the age key in the cluster (`nixlab-age-key`, replacing `k8s-secrets`). Nodes still decrypt their own secrets (k3s token, password, SSH key) with sops-nix.

**Upgrading:** bump nixlab, then deploy the masters once (`colmena apply --on @master`, or wait for tonight's automatic upgrade) so the age key lands in the cluster, and push. Existing Secrets are taken over in place. Note that anyone with cluster-admin can now read the age key.

See [Managing Secrets](https://nixlab.sh/docs/secrets.html#how-the-clusters-secrets-reach-it).

#### Docs
- No more "deploy the master first" steps for new app secrets.
- The SSO diagram is readable in dark mode.

## v0.9.0: install nodes over SSH

*Released 2026-11-11.*

### Highlights

#### `nix run .#install`: install a node from your workstation
No more work at the node's keyboard beyond booting a USB stick, and the workstation needs only Nix (Linux, macOS, or Windows with WSL), not NixOS.

```
nix run .#install -- worker1 root@192.168.1.21
```

Against a machine booted into **any Linux with SSH** (the NixOS installer, an Ubuntu live USB, an existing install), [nixos-anywhere](https://github.com/nix-community/nixos-anywhere):
1. switches it into a NixOS installer if needed;
2. reads its **hardware config into `hosts/<node>/`** when your repo has none;
3. partitions the disk with disko and installs the node's configuration;
4. places your **age key** on it (root-only), so secrets decrypt from the first boot;
5. reboots it into nixlab.

It asks for the node's name before erasing the disk (`--yes` skips that). `--dry-run` shows what would run, and other options go to nixos-anywhere. From a Mac, the system is built on the target automatically.

See [Adding Nodes](https://nixlab.sh/docs/adding-nodes.html). The manual way is still documented.

### Tests
- **New `vm-install`:** from a deployer machine, the real tool installs a blank UEFI machine. It checks the hardware config, the GPT/LVM/btrfs layout, the system and bootloader, and the age key.
- **New `tool-install`:** the tool's own checks (unknown nodes, a missing age key, a wrong confirmation, and the arguments it passes).

### Upgrading from v0.8
Nothing to change. `nix run .#install` is new; existing nodes keep deploying with Colmena.

Details: #22.

## v0.8.0: high availability, no mDNS, backups tested end to end

*Released 2026-11-11.*

### Highlights

#### High availability: several masters
- **Masters:** set `master = true` on **three** (or five) nodes. The cluster then keeps running with any one of them down: the Kubernetes API, scheduling and etcd carry on on the others.
  - The first master by hostname starts the cluster; the others join it as servers.
  - Use an odd number: etcd needs a majority, so two masters are refused (they survive no more failures than one).
- **etcd's ports** open between nodes only when there's more than one master.
- **Nightly upgrades** go one node at a time, so quorum always holds.

See [Configuration: High availability](https://nixlab.sh/docs/configuration.html#high-availability), which also covers turning existing workers into masters.

#### No more mDNS: `nodes.<name>.address`
Give a node its fixed LAN address (e.g. a DHCP reservation). Then:
- Colmena deploys to it instead of `<hostname>.local`;
- nodes join the cluster through it;
- every node lists every node in `/etc/hosts`;
- **k3s uses it** (`--node-ip`) for the API, etcd and pod networking.

Nothing then depends on mDNS or your router's DNS. The `--node-ip` part also fixes clusters on machines with several network interfaces, where k3s could pick an address the other nodes can't reach.

Without addresses, nothing changes: a single-master setup keeps identical k3s flags.

### Tests
- **New `vm-ha`** (three machines, all masters, mDNS off):
  - they form one cluster;
  - every node registers with its configured address;
  - **with the first master powered off**, the API still answers and a new app deploys and starts.
- **New `vm-longhorn`:** a Longhorn volume with known data backs up to an NFS share and, **restored into a brand-new volume, matches byte for byte**.
- **Checks:** the control plane flags, join addresses, etcd ports, `/etc/hosts` and Colmena targets; refusal of a bad master count or a malformed address.
- **Docs:** `docs/testing.md` lists every VM test.

### Upgrading from v0.7
- **Nothing to change.** Optionally, add `address` to your nodes (recommended).
- **To go highly available,** follow the guide linked above. A node can't switch from worker to master in place.

Details: #20, #21.

## v0.7.3: backups: provider docs, default before upgrades

*Released 2026-11-10.*

### Changes
- **Backups now default to 02:00 UTC** (the Nextcloud dump to 01:30), instead of 03:00 and 02:30. With the template's default time zone (UTC), backups ran inside the 03:00–06:00 window in which nightly upgrades may reboot a node, so a reboot could cut an upload short. Backup schedules are UTC, upgrade times are the nodes' local time: east of UTC, check the two don't overlap. Setups that set `backups.schedule`/`dumpSchedule` keep their values. (#19)

### Docs
- **[Backups](https://nixlab.sh/docs/backups.html)**:
  - per-provider setup for Cloudflare R2 (region `auto`, keys from an R2 API token, the Standard storage class), Backblaze B2, AWS S3 and Google Cloud Storage;
  - what backups cost;
  - a restore drill that proves the whole chain;
  - a note that backups taken by hand aren't rotated. (#18)

No changes needed when upgrading from v0.7.2.

## v0.7.2: Helm charts from a binary cache

*Released 2026-11-10.*

### Highlights
#### Helm charts from a binary cache, not GitHub
GitHub release pages, where Helm charts come from, kept timing out for hours, failing CI and renders. Charts now come from the public binary cache `thatbagu0nixlab.cachix.org`.
- **Your repo (the template's workflows)**: `ci`, `k8s-render` and `update` read nixlab's cache by default. Your charts are the same store paths as nixlab's, so they're instant hits, with no account or token. Reading a cache means trusting its signing key (the same trust as running nixlab's code); delete the `cachix/cachix-action` step to opt out.
- **Your own cache (optional)**: set the `CACHIX_CACHE` variable and `CACHIX_AUTH_TOKEN` secret, and CI also pushes new **chart downloads only** to it, so a public cache never receives builds of your (possibly private) configuration.
- **The render workflow retries** a GitHub download error, for charts not cached yet.

See [Testing & CI: Binary cache](https://nixlab.sh/docs/testing.html).

### Fixes
- **Argo no longer shows the traefik app as OutOfSync**: the listeners' certificate references spell out the defaults the API server fills in.

### Upgrading from v0.7.1
- **Nothing to change in your config.**
- **Workflow files:** the template's workflows changed. To get the cache, copy `.github/workflows/` from the template: `nix flake init -t github:thatbagu/nixlab` in a scratch directory, then copy the three files over.

Details: #17.

## v0.7.1: external-dns fix

*Released 2026-11-09.*

### Fixes
- **external-dns crash-looped with the gateway** (v0.7.0): it watches `TLSRoute` at `v1alpha2`, which the Gateway API v0.5 CRDs shipped with Traefik no longer serve, and exited after a minute. Existing DNS records stayed (it never deletes), but new hostnames weren't published. It no longer reads TLSRoutes; the Signal proxy's record comes from DDNS.
- **Argo showed the traefik app as OutOfSync** although everything was applied: the Gateway and the HTTPS redirect now spell out (most of) the defaults the API server fills in.

No changes needed when upgrading from v0.7.0. Details: #16.

## v0.7.0: Traefik on the Gateway API; Nextcloud off Bitnami

*Released 2026-11-09.*

### Highlights

Two end-of-life dependencies are gone:
- **ingress-nginx,** which Kubernetes retired (no fixes since March 2026);
- **Bitnami's images,** which are frozen.

#### Traefik on the Gateway API replaces ingress-nginx
- **One Gateway API `Gateway` serves everything.** Each app's hostname gets its own HTTPS listener, with a certificate from cert-manager, automatically: `nixlab.webApp` registers its host.
- **HTTP redirects to HTTPS.**
- **The Signal proxy** uses TLS passthrough (a `TLSRoute`).
- **Plain Ingress objects still work** (class `traefik`), so your own Ingresses survive the move. nginx-specific annotations don't apply.
- **`nixlab.webApp`:**
  - new `responseHeaders` and `routeRules` options (Gateway API filters and matches);
  - `ingressAnnotations` is removed and now refused, with a message pointing to these.
- **The edge proxy** forwards to Traefik over the PROXY protocol, and now keeps re-resolving its backends through cluster DNS. Before, a start ahead of CoreDNS left a backend dead until HAProxy restarted.

See [Services: Traefik](https://nixlab.sh/docs/services.html).

#### Nextcloud off Bitnami
- **Database:** the official `postgres:17` image (`nextcloud-db`).
- **Cache:** Valkey (`nextcloud-valkey`, no volume).

### Tests
- **New `vm-gateway` VM test** (two machines, MetalLB at `nginxIp`). It covers:
  - HTTPS through Traefik, with a certificate verified against the CA;
  - the redirect;
  - the client's real address through MetalLB, HAProxy and Traefik.
- **New checks:**
  - `gateway`: listeners, routes, the Signal passthrough, Pi-hole, Grafana;
  - `no-legacy`: no variant renders an Ingress or a Bitnami image.

### Upgrading from v0.6 (breaking)
1. **Nextcloud's database moves to a new volume.** To keep your data:
   1. Before deploying, turn on maintenance mode and dump the old database:
      ```
      kubectl -n nextcloud exec deploy/nextcloud -- su -s /bin/sh www-data -c 'php occ maintenance:mode --on'
      kubectl -n nextcloud exec nextcloud-postgresql-0 -- sh -c 'PGPASSWORD=$(cat $POSTGRES_PASSWORD_FILE) pg_dump -U nextcloud -d nextcloud -Fc' > nextcloud.dump
      ```
   2. Deploy.
   3. Restore the dump, point Nextcloud at the new database and turn maintenance off:
      ```
      kubectl -n nextcloud exec -i nextcloud-db-0 -- pg_restore -U nextcloud -d nextcloud --no-owner --clean --if-exists < nextcloud.dump
      kubectl -n nextcloud exec deploy/nextcloud -- su -s /bin/sh www-data -c 'php occ config:system:set dbhost --value=nextcloud-db && php occ maintenance:mode --off'
      ```

   The old volume `data-nextcloud-postgresql-0` stays as a rollback. Delete it, and the four old Redis volumes, once you're happy.
2. **Clean up ingress-nginx's leftovers.** Argo removes the app but not these:
   ```
   kubectl delete namespace nginx-system
   kubectl delete ingressclass nginx
   kubectl delete validatingwebhookconfiguration ingress-nginx-admission
   ```
3. **Apps using `ingressAnnotations`** move to `responseHeaders` or `routeRules`.

Details: #14.

## v0.6.0: edge proxy, Telegram proxy, DDNS records, k3s tuning

*Released 2026-11-07.*

### Highlights

New opt-in options for setups that outgrow the defaults. With them, a real homelab runs on nixlab without overrides.

#### Edge proxy (`edge`)
- **What it is:** HAProxy at `nginxIp`, in front of nginx.
- **Sharing port 443:** HTTPS for your domains (`domain`, `edge.domains`) goes to nginx; anything else goes to the Telegram proxy.
- **Raw TCP:** `edge.tcp` forwards ports such as SSH to an app.
- **Real client addresses:** nginx becomes cluster-internal and gets them over the PROXY protocol, so client-IP rules keep working.
- **Nextcloud** is refused at the edge, since it's VPN-only.

See [Configuration: edge](https://nixlab.sh/docs/configuration.html#edge).

#### Telegram proxy (`telegramProxy.enable`)
- **What it is:** an MTProto proxy with fake TLS (it looks like HTTPS to www.google.com), sharing port 443 with your websites behind the edge proxy.
- **DNS:** DDNS keeps `telegram.<domain>` pointed at your public IP.
- **New secret:** `telegram_proxy_secret`.

#### More DDNS records (`cloudflare.ddns.records`)
- **Any zone:** keep extra records, in any zone your token can edit, pointed at your public IP. They can be proxied or not.
- **Checked replies:** the job now checks every reply from Cloudflare. A refused update used to pass silently.

#### k3s tuning
- **Node labels:** every node is labelled `node-role=master|worker`, and `nixlab.webApp` apps prefer workers. `nixlab.preferWorkers` gives hand-written apps the same preference.
- **`k3s.leaderElection`:** longer control-plane leader election, for masters on slow disks.
- **`k3s.stableNodePasswords`:** reinstalled workers rejoin automatically. It's opt-in; see the docs before enabling it on an existing cluster.

### Upgrading from v0.5
- **Nothing to change.** All new options are off by default.
- **What changes in the default render:**
  - `webApp` Deployments gain the worker preference, so they roll once;
  - the DDNS job's script changes (same records, now checked).
- **Node labels:** k3s adds the `node-role` label only when a node registers, so existing nodes aren't relabelled. Label them yourself if you want existing apps to prefer workers right away: `kubectl label node <name> node-role=worker`.

Details: #13.

## v0.5.0: single sign-on, optional layers, VPN fixes

*Released 2026-11-06.*

### Highlights

#### Single sign-on with zero-click VPN login (`sso.enable`, opt-in)
- **What you get:** an OIDC provider (Dex) at `https://auth.<domain>`, VPN-only. Over the VPN you're signed in automatically, with no password or prompt, in Nextcloud and in any app you register in `sso.clients` (Grafana, Argo CD, …).
- **Who you are:** the VPN pod's proxy vouches for each VPN user by their VPN address, which WireGuard's keys make unforgeable. Dex is reachable only through that proxy, and identity headers sent by clients are always stripped.
- **Nextcloud:** with SSO on, it uses the official `user_oidc` app instead of the older header-based login.
- **Proven by a new two-machine VM test:**
  - a real OIDC login over WireGuard returns the right user;
  - impersonation fails;
  - a forged header from outside the VPN gets no login.

See [Single Sign-On](https://nixlab.sh/docs/sso.html).

#### Every layer is optional, down to plain k3s
- **New switches:** `gitops`, `metallb`, `ingress`, `certManager`, `longhorn`, `pihole` and `vpn`, each `.enable` and **all on by default**.
- **Turning a layer off** removes its apps, secrets and node setup.
- **Without Argo CD,** k3s applies nixlab's manifests itself.
- **Dependencies are checked,** e.g. Nextcloud needs the VPN and backups need Longhorn, with every problem listed before anything renders or builds.
- **A new VM test** proves the bare minimum: with all layers off, k3s alone deploys an app.

See [Configuration: Platform layers](https://nixlab.sh/docs/configuration.html#platform-layers).

#### No more hardcoded assumptions
- `vpn.subnet` (default `10.0.100.0/24`) drives everything VPN-related.
- `lan.subnet` and configurable `vpn.groups`; the groups no longer reference one particular LAN's hosts.
- `nodes.<name>.system = "aarch64-linux"` for ARM nodes.
- The starter's default timezone is UTC.

### Fixes
- **The VPN could never come up on a fresh install,** for two reasons:
  1. its pod needed `/lib/modules`, which NixOS doesn't have;
  2. on a new volume, its config was written into a missing directory, while the init script still reported success.

  Existing setups only worked because those directories existed from earlier versions. The init script now also fails visibly on any error.
- **Image pinning:** Caddy and the VPN pod's init container are now pinned (they were `caddy:2-alpine` and an end-of-life `alpine:3.18`).

### Docs
- New pages: **Single Sign-On** and **Testing & CI**.
- Configuration reference for the layers, VPN settings and ARM nodes.

### Upgrading from v0.4
- **Nothing to change for the defaults.** Everything new is either on by default (the layers) or opt-in (SSO).
- **VPN pod restarts once** on upgrade, for the fixes and pinned images.
- **`friends` and `guests` VPN groups:** these no longer allow `192.168.1.100/28` / `192.168.1.110/30` by default. If you relied on that, set `vpn.groups.<group>.allowedNetworks`.
- **Turning SSO on:** add `sso_nextcloud_client_secret` to `secrets.yaml` (see the SSO page).

Details: #9, #10, #11, #12.

## v0.4.0: nixlab as a flake input, optional Nextcloud

*Released 2026-11-05.*

### nixlab is now a flake you use, not a repo you copy

Start a homelab with:

```bash
nix flake init -t github:thatbagu/nixlab
```

Your repo holds only your configuration: a one-line `flake.nix` (`nixlab.lib.mkFlake { src = ./.; }`), `vars.nix`, `hosts/`, `apps/` and `secrets.yaml`, plus workflows that render your manifests, build every node and update weekly. **Upgrading nixlab is `nix flake update nixlab`**, so there's nothing to merge.

Extend it from your `flake.nix`:
- `extraNixosModules`: NixOS settings on the nodes;
- `extraAppModules`: more apps, or overrides of nixlab's;
- `extraSecrets` **(new):** Kubernetes Secrets for your own apps from `secrets.yaml`.

See [Configuration: mkFlake options](https://nixlab.sh/docs/configuration.html#mkflake-options).

### Nextcloud and the Signal proxy are optional

- **New switches:** `nextcloud.enable` and `signalProxy.enable` in `vars.nix`, both on by default.
- **The core platform runs without them:** networking, storage, DNS, TLS, the VPN, GitOps, backups and monitoring.
- **With Nextcloud off,** there's no Nextcloud, no VPN proxy (Caddy), no Nextcloud DNS records, no database dump and no Nextcloud secrets.

### Also

- **Least privilege:** Nextcloud's secrets are decrypted only on the master, which pushes them into the cluster.
- **Tests:** they now include the starter repo itself, a "core only" setup and `extraSecrets`. All VM tests pass.

Details: #8.

## v0.3.0: monitoring, periodic updates, tests in Nix

*Released 2026-11-05.*

### Highlights

#### Monitoring & alerts (opt-in, `monitoring.enable`)
- **Two flavors:**
  - **light** (default, about 0.5 GB of RAM): plain Prometheus, Alertmanager, node-exporter and kube-state-metrics;
  - **full** (about 1.5 GB): kube-prometheus-stack with Grafana dashboards.
- **Alerts** for slow disk flushes, backups that are stale or never succeeded, degraded or full Longhorn volumes, expiring certificates and broken Argo CD apps, plus the essential node and Kubernetes alerts.
- **Notifications** to Telegram, Discord, email or a webhook, plus a **dead man's switch** (e.g. healthchecks.io) that tells you when the whole cluster is down. All tokens are in SOPS.

#### Updates
- **Weekly (CI):**
  - `nix run .#update` bumps NixOS, k3s, the Helm charts and pinned image digests, then **every test runs**;
  - if they all pass and no chart jumps a major version, the update lands on `main` and Argo CD deploys it;
  - otherwise you get a pull request saying why.
- **Nightly (nodes):** each node builds `main` and switches, master first, then the workers 15 minutes apart. A node reboots only when its kernel changed, and only between 03:00 and 06:00. Configure with `autoUpgrade` in `vars.nix`.

#### Tests and tools in Nix
- **`nix flake check` tests everything:**
  - 8 configuration variants and full node builds;
  - feature switches and validation;
  - unit tests of the alert rules;
  - the `nix run` tools, run for real in a sandbox;
  - **NixOS VM tests that boot the real master config**: k3s, SOPS secrets, the Argo CD bootstrap, an app over HTTP, and both monitoring flavors delivering alerts.
- **No hand-written shell or Python.** The tools (`tools/`) and tests (`tests/`) are Nix; tests are lists of steps.
- **CI:** 5 parallel jobs with a Nix store cache, about 11 minutes. Docs-only changes skip CI. In your own copy, CI also builds your real nodes.

### Upgrading from v0.2

- **Paths:** `modules/system/` is now `system/`. Re-apply any local edits there, and update paths in your own tooling (e.g. `system/sops/secrets.yaml`).
- **Scripts:** `scripts/*.sh` and `add-wg-user.sh` are gone. Use `nix run .#init`, `.#add-wg-user`, `.#new-app`, `.#render` and `.#update`.
- **Monitoring:** if you enabled it on v0.2, you now get the **light** flavor (no Grafana). Set `monitoring.flavor = "full"` to keep the previous stack.
- **Node upgrades:** these are **on by default**. They start once you deploy the nodes, and they pull `main` of `gitRepository`, which must be readable by the nodes. Set `autoUpgrade.enable = false` to opt out.
- **Weekly updates:** these need two repository settings. See [Updates](https://nixlab.sh/docs/updates.html).

Details: #6, #7.

## v0.2.0: backups, easy bootstrap, apps/, CI

*Released 2026-11-03.*

### Highlights

#### One-command setup and zero-touch Argo CD
- **`nix run .#init`**:
  - creates your age key and cluster SSH key, and writes them into `.sops.yaml` and `vars.nix`;
  - asks for the VPN endpoint, the node password and (with Cloudflare) the API token;
  - generates an **encrypted** `secrets.yaml`, with random passwords and the WireGuard server keys.

  The plaintext never touches the disk, and it's safe to re-run.
- **The master installs Argo CD by itself** on first boot (the `argocd-bootstrap` unit), and Argo then deploys everything else. The manual `scp`/`kubectl` bootstrap step is gone. To opt out, set `modules.k8s.bootstrapArgo = false`.
- **Only Nix is needed:** `nix develop` gives you age, sops, colmena, kubectl and the rest.

#### Adding apps in ~10 lines
- **`apps/` at the repo root** is discovered automatically: `apps/<name>.nix` or `apps/<name>/default.nix`, with a `_` prefix to disable a file. Each app gets its own namespace.
- **`nix run .#new-app -- <name> <image> <port>`** scaffolds an app, pinning the image digest. It's built on **`nixlab.webApp`**: a Deployment, Service, Longhorn volumes, and an HTTPS Ingress with a certificate and a Pi-hole DNS name.
- **`nix run .#render`** previews the manifests, and **`nix run .#add-wg-user`** adds a VPN user.

#### Backups (opt-in)
- **`backups` in `vars.nix`:**
  - Longhorn backs up every volume to **S3** (any S3-compatible service) or **NFS** on a schedule, with retention;
  - a nightly, verified **`pg_dump`** of Nextcloud's database is included;
  - optionally, the NAS backup store is **copied to S3** every night (3-2-1).
- **The Backups & Restore guide** covers setup, restoring a volume and restoring the database.

#### CI
- **In the template:** every PR runs a render matrix over all option combinations, a full build of a sample node, the `init`/`new-app` helpers, and a **real k3s**. On that k3s, all rendered objects pass API validation, the Argo CD bootstrap works, and an example app answers HTTP.
- **In your own copy:** a `your-config` job renders your manifests and builds every node on each push, so a broken change never reaches the cluster.

### Upgrading from v0.1

All new features are opt-in or automatic. Watch for these when merging into your copy:

- **Nextcloud and the Signal proxy moved** from `modules/system/k8s/services/apps/` to `apps/`. If you changed those files, re-apply your changes there.
- **Cloudflare ExternalDNS now publishes only objects annotated `nixlab/public: "true"`.** The template itself published nothing that way (Nextcloud and Signal use DDNS). If you added Ingresses that relied on getting a public Cloudflare record, add that annotation to them.
- **The render workflow** also triggers on `apps/**`, and there's a new `ci.yml` workflow.
- **`secrets.nix` entries** may now use `value` (a literal) instead of `sopsSecretName`.
- **On an existing cluster,** `argocd-bootstrap` sees that the parent "apps" Application exists and does nothing.

Full details: #3, #4, #5.

## v0.1.0: optional Cloudflare

*Released 2026-11-03.*

### Cloudflare is now optional

A new `vars.nix` switch, `cloudflare.enable`, defaults to `true`. **Existing setups are unaffected:** with the default, the rendered manifests are identical to v0.0.0.

Set it to `false` to run nixlab without a Cloudflare account or a public domain (`domain` can be a private name such as `home.arpa`):

| | `true` | `false` |
|---|---|---|
| TLS certificates | Let's Encrypt via Cloudflare DNS-01 | internal homelab CA (cert-manager) |
| Public DNS records | ExternalDNS (Cloudflare) | not deployed |
| DDNS for `vpn.<domain>` | yes | not deployed: use a static IP or your own DDNS name as `wireguard_server_endpoint` |
| Signal proxy | yes | not deployed (it needs a publicly trusted certificate) |
| `cloudflare_token` / `cloudflare_email` | required | not needed |

Pi-hole, local DNS, the VPN and VPN-only Nextcloud work the same in both modes.

Without Cloudflare, install the internal CA certificate on your devices once; see [Services: cert-manager](https://nixlab.sh/docs/services.html#cert-manager). Also make sure VPN devices use the tunnel's DNS, as there is no public record for Nextcloud in that mode ([details](https://nixlab.sh/docs/wireguard.html#choosing-allowedips)).

### Other changes

- The `cloudflare_token` secret file is now `0400 root` on the nodes.

Full details: #2

## v0.0.0: GitOps with Argo CD, critical security fixes

*Released 2026-11-03.*

First tagged release of nixlab. **If you deployed an earlier version, upgrade: it contains critical security fixes.**

### Security fixes

- **Critical: Nextcloud authentication bypass.** The VPN auto-login trusted a client-supplied `X-Remote-User` header on Nextcloud's public Ingress, so anyone on the internet could log in as any user, or create accounts. Nextcloud is now **VPN-only**, and the header is honoured only together with a shared secret that only the VPN proxy holds. Logins are limited to the VPN range.
- **Critical: Pi-hole admin and API were public with no password.** The public Ingress is removed and Pi-hole requires a password.
- **High: VPN access groups were not enforced.** The WireGuard server now enforces each group's `allowedNetworks` per peer.
- **Medium: node hardening.**
  - keys-only SSH, no root login;
  - host firewall on;
  - admin kubeconfig `0640 root:wheel` (was world-readable);
  - SOPS secret files `0400` (were world-readable);
  - host-key checking on;
  - nginx ignores client `X-Forwarded-For`.

### GitOps

Kubernetes services are now [nixidy](https://nixidy.dev) modules. CI renders them into a branch of your repo, and **Argo CD** syncs the cluster from it, with self-heal and pruning. The master node only pushes SOPS secrets. See [Architecture](https://nixlab.sh/docs/architecture.html#kubernetes-deployment-gitops).

### Upgrading from an earlier version

1. Add `gitRepository` and `renderedBranch` to `vars.nix`.
2. Add `nextcloud_sso_secret` (`openssl rand -hex 32`) and a strong `pihole_password` to `secrets.yaml`.
3. Run `colmena apply` on the master first, then push, then [bootstrap Argo CD](https://nixlab.sh/docs/getting-started.html#step-7-watch-it-come-up) once.
4. Expect behaviour changes:
   - Nextcloud is no longer reachable without the VPN, including public share links.
   - Non-admin VPN peers on a full tunnel lose internet; give them split-tunnel configs ([Choosing AllowedIPs](https://nixlab.sh/docs/wireguard.html#choosing-allowedips)).
5. Delete Pi-hole's old local record for `pihole.<domain>`, and any `nextcloud.<domain>` record pointing at nginx: external-dns never deletes records.
6. Check Nextcloud's user list for accounts you don't recognise; the old login could be abused to create them.

Full details: #1
