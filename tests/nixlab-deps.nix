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
in
{
  inherit core;
  handover = import ../modules/apps/handover { inherit lib names; };
  interfaces = import ../modules/interfaces.nix { inherit lib core; };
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
