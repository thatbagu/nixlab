# nixlab's top-level evaluation (docs/architecture-direction.md, step F):
# the dendritic pattern (https://github.com/mightyiam/dendritic, by
# @mightyiam). Every feature file is a module of this one evaluation: it
# contributes its lower-level modules - NixOS, nixidy (Kubernetes), the
# vars.nix settings - as deferred modules under
# nixlab.modules.<class>.<feature>, and each lower-level evaluation (every
# node's NixOS system, the nixidy env, the vars evaluation) is built from
# that class's collected modules, instead of nixlab's own code importing a
# feature's files by name.
#
# An entry point, not a module itself: modules/core/default.nix evaluates
# it once (nixlab.core.top), with no lab yet - the class modules don't
# depend on one, so every vars evaluation (modules/vars/options.nix, the
# docs, the tests) reads its settings modules from there. mkNixlab
# (lib/build/mk-nixlab.nix) extends that same evaluation with the lab
# (nixlab.lab below), and gives each lower-level evaluation the result as
# its own option, nixlab.top: what a lower-level module reads, instead of
# a module argument threaded in through specialArgs.
#
# The features converted so far are the ones whose folder lists its own
# top-level modules (topLevelModules: modules/core/dns/default.nix); every
# other feature is still wired the old way (node.nix's and nixidy.nix's
# imports, modules/vars/options.nix's), until its own pull request moves it
# here too.
{
  lib,
  # modules/core/default.nix's aspects, already loaded.
  features,
}:

let
  inherit (lib) mkOption types;
  # The lower-level classes whose modules read the top-level configuration
  # through their own nixlab.top option (the vars evaluation still gets the
  # library as its own argument: modules/vars/default.nix).
  readers = [
    "nixos"
    "nixidy"
  ];
  bridge =
    description:
    mkOption {
      type = types.raw;
      internal = true;
      inherit description;
    };
in
lib.evalModules {
  class = "nixlab";
  modules = [
    {
      options.nixlab = {
        modules = mkOption {
          type = types.lazyAttrsOf (types.lazyAttrsOf types.deferredModule);
          default = { };
          description = ''
            Every feature's lower-level modules, by class (nixos, nixidy,
            vars) and feature: several files contributing to the same
            feature merge into one module (deferredModule), in their import
            order. Each lower-level evaluation imports its class's, all of
            them.
          '';
        };
        # The temporary bridge: what mkNixlab still computes outside this
        # evaluation (the vars evaluation, the shared library, the nixidy
        # render), given to it as plain values, so a converted feature
        # reads them from here already. Each moves in as the features
        # that compute it do (docs/architecture-direction.md, step F).
        lab = {
          library = bridge "The shared library (lib/), as the render has it: with the lab's settings, the catalog's apps, nixlab.core.";
          settings = bridge "The typed settings (vars.nix through modules/vars), with what nixlab derives from them under _nixlab.derived.";
          render = bridge "The nixidy render's evaluated configuration (what a native module reads off the cluster's routes).";
          secretsDir = bridge "The cluster's Secrets directory (mkNixlab's secretsDir), or null.";
        };
      };
      # Every reader class's own nixlab.top: this configuration's nixlab
      # (modules, lab), set by mkNixlab for each evaluation it builds.
      config.nixlab.modules = lib.genAttrs readers (_: {
        top = {
          options.nixlab.top = mkOption {
            type = types.raw;
            internal = true;
            description = "The top-level evaluation's configuration (modules/top-level.nix): what this evaluation's modules read the lab from.";
          };
        };
      });
    }
  ]
  ++ lib.concatMap (f: f.topLevelModules or [ ]) (lib.attrValues features);
}
