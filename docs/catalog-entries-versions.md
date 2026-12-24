# Versions and Updates

This page is for keeping an entry's two sides on the same release, and for how that version gets updated automatically.

## Versions: which side follows which

An entry with both a NixOS form and an image runs the same release on both: a database a newer release migrated may not open in an older one, so a runtime switch would be one-way. Its `version` says which side is the source of truth, and `nix run .#fix` moves the other one, in CI on every Renovate branch (the weekly `flake.lock` update among them), so nobody edits a version or a hash by hand:

```nix
# nixpkgs' package decides: its version is the image's tag.
version = {
  follows = "nixpkgs"; # the default
  package = "forgejo-lts"; # its nixpkgs attribute (default: the entry's name)
  tagSuffix = "-rootless"; # the tag is tagPrefix + version + tagSuffix
};
```

With `follows = "nixpkgs"`, fix sets the main image's tag (`pins/default.nix`, `images.<image>`, default the entry's name) to the package's version, with its digest, whenever nixpkgs moves. Renovate never bumps that image's version (the rule is generated into `renovate.json5` with the update groups), only its digest; the same goes for every other image the entry pins (`images.<name>` anywhere in its file, read generically, `lib/pin-owners.nix`'s `followers`), a companion image released alongside it (Immich's machine-learning half, its PostgreSQL build): keep one in step by hand (`catalog/immich.nix`'s own check, thrown when it's behind) or leave it pinned on its own, like a database whose major version a migration alone can move (`images.<name>.major = false`: no automated path, Renovate's or the weekly update's, proposes bumping it). Pick it when nixpkgs' package is current enough, or when nixpkgs can't build the newer release (Vaultwarden: a newer rustc).

```nix
# The image decides: the native package is overridden to its tag's version.
version = {
  follows = "image";
  tagSuffix = "-slim";
  sources.uptime-kuma = {
    owner = "louislam"; # its GitHub repository, at tag tagPrefix + version
    repo = "uptime-kuma";
    npm = true; # also: cargo = true; nuget = true (.NET, one source at most)
  };
  override = { pkgs, version, sources }:
    pkgs.uptime-kuma.overrideAttrs (_: {
      inherit version;
      inherit (sources.uptime-kuma) src npmDeps;
    });
};
native.extra = app: { pkgs, ... }: {
  services.uptime-kuma.package = app.nativePackage pkgs;
};
```

With `follows = "image"`, Renovate bumps the image's tag. A new patch or minor version merges by itself once every check passes on the commit with fix's hashes (a rule generated like the one above); a new major waits for you. `fix` then computes everything the native package needs at that version: each source's `src` hash, its `npmDeps` and `cargoDeps` (`fetchNpmDeps`, `fetchCargoVendor`), and its .NET dependencies (from the package's own `fetch-deps`), all into `pins/lock.json` (`native.<app>`, its .NET dependencies at `native.<app>.nuget.<source>`: every lock lives there). `override` gets them as `sources.<source>.{src, npmDeps, cargoDeps, nugetDeps}` and returns the package at `version`; the NixOS form gets it as `app.nativePackage pkgs`. Pick it when nixpkgs lags behind the app's releases. A builder that reads a dependency before `mkDerivation` (`buildDotnetModule`'s `nugetDeps`) is overridden through it instead of `overrideAttrs`: `catalog/jellyfin.nix` is one.

`parity` should still compare the version on both sides (`inherit (config.services.<app>.package) version;` natively, the image's tag on Kubernetes): `catalog-parity` checks they're equal, and `catalog-versions` checks fix has nothing left to do (an image behind nixpkgs, hashes missing for the image's version), naming `nix run .#fix`.

An entry without a NixOS form, or without parity, has no version to follow: leave `version` out.
