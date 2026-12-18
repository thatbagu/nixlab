# Attribute sets. Pure and generic: no nixlab settings here.
{ lib }:

{
  # Without its null attributes, at every depth (in lists too): a setting
  # left null reads as absent. Derivations are kept as they are.
  withoutNulls =
    let
      clean =
        v:
        if builtins.isAttrs v && !(lib.isDerivation v) then
          lib.mapAttrs (_: clean) (lib.filterAttrs (_: x: x != null) v)
        else if builtins.isList v then
          map clean v
        else
          v;
    in
    clean;
}
