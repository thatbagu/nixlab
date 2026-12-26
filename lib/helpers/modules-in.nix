# A folder of modules, flatly imported (unlike the provider pattern in
# core/dns/default.nix and core/sso/default.nix, which keys a *choice* by
# subfolder name): every file in `dir` that's a module gets imported,
# lexically sorted (builtins.readDir's own attrNames order), so the folder
# is the one place that needs a new file - no hand-kept list to drift from
# it (a file added but not imported, or imported twice).
#
# A module is `<name>.nix` or `<name>/default.nix`; a name starting with
# "_" (a file or a folder) is skipped, for something in the folder that
# isn't itself a module (docs data: platform/_page.nix) - the same
# convention lib/catalog/catalog.nix's `load` uses for entries. Pure and
# generic: no nixlab settings here.
{ lib }:

dir:
map (n: dir + "/${n}") (
  lib.attrNames (
    lib.filterAttrs (
      n: t:
      !lib.hasPrefix "_" n
      && (
        (t == "regular" && lib.hasSuffix ".nix" n)
        || (t == "directory" && builtins.pathExists (dir + "/${n}/default.nix"))
      )
    ) (builtins.readDir dir)
  )
)
