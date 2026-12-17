# GitOps engine settings nixlab derives. Split from the old
# modules/vars/derived.nix (see default.nix).
{
  lib,
  config,
  nixlab,
  ...
}:

let
  common = import ./common.nix { inherit lib config nixlab; };
  inherit (common)
    str
    bool
    d
    ;
in
{
  options._nixlab.derived = {
    gitopsEngine = str "The GitOps controller: \"argocd\" or \"flux\". Only with layers.gitops.";
    argocd = bool "Argo CD deploys.";
    flux = bool "Flux deploys.";
  };

  config._nixlab.derived = {
    gitopsEngine = config.gitops.engine;
    argocd = d.layers.gitops && d.gitopsEngine == "argocd";
    flux = d.layers.gitops && d.gitopsEngine == "flux";
  };
}
