# What nixlab derives from your settings: read-only options under
# `_nixlab.derived` (nixlab's own namespace, so no setting of yours,
# extraVarsModules', can collide with it), computed from the evaluated
# settings (options.nix: typed, defaults filled in), never from vars.nix as
# written. The modules read them as `vars` (nixidy's, a special argument
# from mkNixlab), `derived` (the NixOS modules') or `_nixlab.derived` of the
# settings they're given (lib/apps, the catalog's wiring, the tools): vars.layers.metallb, vars.vpn.serverIp,
# vars.exposure.of.
#
# Also the checks across settings (`assertions`, which extraVarsModules add
# their own to, as in NixOS): every one that fails is a vars.nix mistake, and
# nothing renders or builds while there is one (lib/build/mk-nixlab.nix lists
# them all). What a single setting must look like is its type's job
# (options.nix), not a check's.
#
# The mechanics (addresses, names) are lib/'s helpers; what's here is
# nixlab's policy: which layers run, where services get their addresses, who
# can reach an app.
#
# Split by topic (one topic, one file; the shared helpers and checks they
# all draw on are in common.nix):
{ ... }:
{
  imports = [
    # In the order their topic first appears in the old derived.nix.
    ./assertions.nix
    ./platform.nix
    ./network.nix
    ./gitops.nix
    ./storage.nix
    ./features.nix
    ./apps.nix
  ];
}
