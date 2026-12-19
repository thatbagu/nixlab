# Tests derived from definitions, and the index of what tests what
# (lib.testIndex), which `nix run .#check -- affected|coverage` and the
# per-app update units read.
#
# A definition is "<kind>/<name>" (kinds below): a catalog entry, a
# platform service, an interface, a setting, ... Its entry in the index:
#   checks    the cheap checks (unit, eval, render) that test it
#   vmChecks  the VM tests (vm-*) that test it
#   sources   repo-relative paths whose change affects it ("dir/": anything
#             under the directory; no globs): its own files, and its
#             checks' (tests/index.nix)
#   labs      the lab variants its generated checks use
#   pins      what it owns in pins/default.nix: { images; charts; releases; }
#             (lib/pin-owners.nix: from the entries' text and the
#             platform's list)
# lib.testCoverage: each definition's number of checks, and why it has none
# when it says so (tests.skip = "<reason>"). lib.testIndexUnmapped: the
# hand-written checks no definition claims (affected by anything).
#
# A generator (generators below) is a function of { lab } returning
#   "<kind>/<name>" = {
#     sources ? [ ];  skip ? null;  pins ? <from lib/pin-owners.nix>;
#     labs ? { <variant> = <mkTestLab arguments>; };  # labs it adds
#     aspects.<aspect> = { check = <derivation>; vm ? false; labs ? [ <variant> ]; };
#   };
# Each aspect is the check <kind>-<name>-<aspect>, with passthru.definition
# and passthru.aspect. `lab "<variant>"` is a lab from the shared cache:
# tests/labs.nix's variants and every generator's own, each made once
# however many checks use it.
#
# LAZINESS: the index, the coverage and the checks' names read only names
# and paths (attribute names, sources, labs' names, pins/default.nix, the
# catalog entries' own attributes): never a lab, a render or a check. The
# check test-index-lazy holds it to that (tests/unit/test-index.nix).
{
  lib,
  pkgs,
  mkTestLab,
  labs,
  # The generic catalog VM test's own (tests/generate/catalog.nix): the VM
  # test helpers tests/vm/default.nix doesn't export (it's wired here
  # rather than there, so tests/vm/* needs no change for it).
  testLib,
  mkVmLab,
  vmNode,
  allLayersOff,
  # The hand-written checks, by name (only their names are read).
  handWritten,
  # vars.nix's typed settings, with no lab (modules/vars/default.nix,
  # tests/labs.nix): settings.nix's assertion checks use these instead of
  # a lab (cheaper: no catalog, no nixidyEnv).
  baseVars,
  derivedOf,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  kinds = [
    "catalog"
    "platform"
    "interface"
    "setting"
    "assertion"
    "lab"
    "tool"
    "vm"
  ];
  kindOf =
    def:
    let
      kind = lib.head (lib.splitString "/" def);
    in
    if lib.length (lib.splitString "/" def) == 2 && lib.elem kind kinds then
      kind
    else
      throw "tests: definition ${def} isn't <kind>/<name> with kind one of ${toString kinds}";

  generators = [
    (import ./catalog.nix {
      inherit
        lib
        pkgs
        testLib
        mkVmLab
        vmNode
        allLayersOff
        ;
    })
    (import ./platform.nix { inherit lib pkgs; })
    (import ./interface.nix { inherit lib pkgs; })
    (import ./settings.nix { inherit lib pkgs; } { inherit baseVars derivedOf; })
  ];

  # The shared, memoised lab cache: each name one lab, made when a check
  # first needs it. A generator's labs may not reuse a name.
  labSpecs = lib.foldl' (
    all: d:
    let
      twice = lib.attrNames (builtins.intersectAttrs all (d.labs or { }));
    in
    if twice == [ ] then all // d.labs or { } else throw "tests: labs defined twice: ${toString twice}"
  ) { } (lib.concatMap lib.attrValues generated);
  cache = labs // lib.mapAttrs (_: mkTestLab) labSpecs;
  lab =
    name:
    cache.${name} or (throw "tests: no lab ${name} (tests/labs.nix variants, or a generator's labs)");
  generated = map (g: g { inherit lab; }) generators;
  definitionsGenerated = lib.foldl' (
    all: d:
    let
      twice = lib.attrNames (builtins.intersectAttrs all d);
    in
    if twice == [ ] then all // d else throw "tests: definitions generated twice: ${toString twice}"
  ) { } generated;

  checkName = def: aspect: "${lib.replaceStrings [ "/" ] [ "-" ] def}-${aspect}";
  generatedChecks = lib.concatMapAttrs (
    def: d:
    lib.mapAttrs' (
      aspect: a:
      lib.nameValuePair (checkName def aspect) (
        a.check
        // {
          definition = def;
          inherit aspect;
          passthru = (a.check.passthru or { }) // {
            definition = def;
            inherit aspect;
          };
        }
      )
    ) (d.aspects or { })
  ) definitionsGenerated;

  # The catalog's entries, and their files.
  inherit
    ((import ../../lib {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    }).catalog
    )
    nixlabEntries
    ;
  entryFile =
    name:
    if builtins.pathExists (../../catalog + "/${name}.nix") then
      "catalog/${name}.nix"
    else
      "catalog/${name}/";

  # Definitions written by hand until their generators come: each catalog
  # entry (its file, and its handover's), and the platform services with
  # checks of their own.
  definitionsWritten =
    lib.mapAttrs' (
      name: e:
      lib.nameValuePair "catalog/${name}" {
        sources = [
          (entryFile name)
        ]
        ++ lib.optional (builtins.pathExists (
          ../../catalog/handover + "/${name}.nix"
        )) "catalog/handover/${name}.nix";
        skip = e.tests.skip or null;
      }
    ) nixlabEntries
    // lib.mapAttrs' (name: sources: lib.nameValuePair "platform/${name}" { inherit sources; }) {
      gateway = [
        "modules/core/gateway/"
        "modules/k8s/platform/core/gateway.nix"
        "modules/nixos/native/gateway/"
      ];
      monitoring = [
        "modules/core/monitoring/"
        "modules/k8s/platform/core/monitoring.nix"
        "modules/nixos/native/monitoring/"
      ];
      vpn = [
        "modules/core/vpn/"
        "modules/k8s/platform/vpn/"
        "modules/nixos/native/vpn/"
      ];
      status-page = [
        "modules/core/status/"
        "modules/k8s/apps/status-page.nix"
      ];
    };

  # tests/index.nix: the hand-written checks' definitions.
  map' = import ../index.nix {
    inherit lib;
    entries = nixlabEntries;
  };
  missing = lib.filter (c: !lib.elem c handWritten) (lib.attrNames map');
  handMap =
    if missing == [ ] then
      map'
    else
      throw "tests/index.nix names checks there aren't: ${toString missing}";

  pins = (import ../../lib/pin-owners.nix { inherit lib; }).definitions {
    decisions = import ../../pins/default.nix;
    catalogDirs = [ ../../catalog ];
  };
  noPins = {
    images = [ ];
    charts = [ ];
    releases = [ ];
  };

  isVm = lib.hasPrefix "vm-";
  claims = lib.concatLists (
    lib.mapAttrsToList (check: m: map (def: { inherit def check m; }) m.definitions) handMap
  );
  claimsOf = def: lib.filter (c: c.def == def) claims;

  allDefinitions = lib.unique (
    lib.attrNames definitionsWritten ++ lib.attrNames definitionsGenerated ++ map (c: c.def) claims
  );

  index = lib.genAttrs allDefinitions (
    def:
    let
      w = definitionsWritten.${def} or { };
      g = definitionsGenerated.${def} or { };
      hand = map (c: c.check) (claimsOf def);
      gen = map (aspect: {
        name = checkName def aspect;
        vm = g.aspects.${aspect}.vm or false;
      }) (lib.attrNames (g.aspects or { }));
      all = hand ++ map (c: c.name) gen;
      vms = lib.filter isVm hand ++ map (c: c.name) (lib.filter (c: c.vm) gen);
    in
    assert kindOf def != null;
    {
      checks = lib.sort lib.lessThan (lib.subtractLists vms all);
      vmChecks = lib.sort lib.lessThan vms;
      sources = lib.unique (
        w.sources or [ ] ++ g.sources or [ ] ++ lib.concatMap (c: c.m.sources or [ ]) (claimsOf def)
      );
      labs = lib.unique (lib.concatMap (a: a.labs or [ ]) (lib.attrValues (g.aspects or { })));
      pins = g.pins or (pins.${def}.pins or noPins);
    }
  );
in
{
  checks = generatedChecks;
  inherit index;
  coverage = lib.mapAttrs (def: d: {
    checks = lib.length (d.checks ++ d.vmChecks);
    skip = definitionsGenerated.${def}.skip or definitionsWritten.${def}.skip or null;
  }) index;
  unmapped = lib.filter (c: !(handMap ? ${c})) handWritten;
}
