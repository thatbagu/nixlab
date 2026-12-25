# What every direct `import ../lib { ... }` (or `import ../lib/apps { ... }`)
# now needs, since lib/ no longer reaches into modules/ itself
# (tests/unit/repo.nix no-cross-imports): modules/apps/handover (every
# catalog entry's volumes need it) and modules/interfaces.nix (the core
# services behind one interface, and the Kubernetes backends:
# docs/interfaces.md). tests/ and tools/ are free to import modules/
# directly (the check doesn't scan them), so one place computes these
# instead of each test repeating the same three imports.
{ lib }:

let
  core = import ../modules/core { inherit lib; };
  names = import ../lib/helpers/names.nix { inherit lib; };
  handover = import ../modules/apps/handover { inherit lib names; };
  interfaces = import ../modules/interfaces.nix { inherit lib core; };
  # The shared library (lib/), as a `nixlab` ready for a vars evaluation
  # (modules/vars/options.nix, modules/vars/options-model.nix): every
  # aspect's enum (dns.provider, sso.provider, gitops.engine,
  # network.stack) and the checks across them (modules/vars/derived/)
  # read nixlab.core directly, not nixlab.interfaces - closed, generically,
  # for every aspect at once (docs/architecture-direction.md). Every test
  # that feeds a `nixlab` into modules/vars builds it from here (`nixlab`
  # below, or `mkNixlab extraCatalog` with catalog entries of its own)
  # instead of repeating `import ../lib {...} // { inherit core; }` by
  # hand - which a future aspect's own options.nix could leave out again,
  # the same way this one did at first.
  mkNixlab =
    extraCatalog:
    (import ../lib {
      inherit
        lib
        extraCatalog
        handover
        interfaces
        ;
    })
    // {
      inherit core;
    };
in
{
  inherit
    core
    handover
    interfaces
    mkNixlab
    ;
  nixlab = mkNixlab null;
  # lib/apps' handover (modules/apps/handover/app.nix): only when you have
  # userVars (its `vars` argument).
  appHandoverFor =
    userVars:
    import ../modules/apps/handover/app.nix {
      inherit lib names;
      inherit (import ../lib/images.nix { inherit lib; }) images;
      vars = userVars._nixlab.derived;
    };
}
