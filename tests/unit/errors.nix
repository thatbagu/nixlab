# Errors say how to fix them: one sample per kind of mistake, each naming
# its fix (a command, a setting, a file to edit). Evaluated where the
# message is a value; read from the source where it's a throw or a tool's
# shell (neither can be caught in Nix).
{
  expect,
  is,
  k8sVars,
  lib,
  mkTestLab,
  typeVars,
  baseVars,
  variants,
}:

let
  has = text: lib.any (lib.hasInfix text);
  # The file says the fix (its message, as written there). (Not
  # lib.hasInfix: its regular expression overflows on a long file.)
  says =
    file: text: builtins.length (builtins.split (lib.escapeRegex text) (builtins.readFile file)) > 1;
  nodes = "one of \"tmaster\", \"tworker\"";
in
{
  errors-say-the-fix = expect "errors-say-the-fix" [
    # Settings: a node that isn't one names the ones there are.
    (is (has "ups.node must be the node the UPS is plugged into: ${nodes}"
      (k8sVars {
        ups = {
          enable = true;
          node = "nope";
        };
      }).errors
    ) "settings: an unknown node lists yours")
    (is (has "Use profile = \"cluster\", or keep one node"
      (k8sVars { profile = "single"; }).errors
    ) "settings: the single profile with two nodes says what to change")
    # An unknown setting: the closest one.
    (is (has "\"montoring\" isn't a nixlab setting (did you mean \"monitoring\"?"
      (typeVars {
        vars = baseVars // {
          montoring.enable = true;
        };
      }).warnings
    ) "settings: a misspelled one suggests the setting")
    # The catalog: an app it doesn't have, with the closest name and where
    # an app of your own goes.
    (
      let
        lab = mkTestLab (lib.recursiveUpdate variants.catalog { overrides.apps.jelyfin.enable = true; });
      in
      is
        (has "did you mean apps.jellyfin?" lab.errors && has "catalog/jelyfin.nix in your repo" lab.errors)
        "catalog: an unknown app suggests the closest, and where yours goes (${lib.concatStringsSep "; " lab.errors})"
    )
    # Pins and the lock: what to run.
    (is (says ../../lib/pins.nix "pins/lock.json has no \${what} (or one for another version): run `nix run .#fix`") "pins: a lock entry missing says nix run .#fix")
    (is (says ../../lib/images.nix "Pin it in pins/default.nix (images.<name> =") "pins: an image that isn't pinned says where to pin it")
    (is (says ../../modules/apps/catalog.nix "in pins/default.nix: pin it there (charts.") "pins: a chart that isn't pinned says where to pin it")
    # Generated files: every staleness check names nix run .#fix.
    (is (lib.all (f: says f "nix run .#fix") [
      ../../tests/unit/derived.nix
      ../../tests/unit/repo.nix
      ../../tests/unit/vm-images.nix
      ../../tests/unit/docs.nix
    ]) "generated files: each staleness check says nix run .#fix")
    # Secrets: the command that sets a missing one.
    (is (
      says ../../modules/k8s/platform/core/secrets.nix "(set it: nixlab secrets sync)"
      && says ../../modules/k8s/platform/core/secrets.nix "Set it: nixlab secrets set \${name}"
      && says ../../tools/nodes/unlock.nix "set it (nixlab secrets set disk_encryption_passphrase)"
    ) "secrets: a missing one names nixlab secrets sync / set")
    # The tools: what to change in vars.nix, or which names there are.
    (is (
      says ../../tools/ops/status.nix "No masters in vars.nix: set master = true on a node"
      && says ../../tools/nodes/remove-node.nix "isn't a node in $file: name one of"
    ) "tools: a missing master or an unknown node says what to do")
  ];
}
