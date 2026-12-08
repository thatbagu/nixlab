# The GitOps engines' bootstraps (modules/k8s/backends/gitops), run in the
# build sandbox against a fake kubectl: right after CRDs are applied,
# `kubectl wait --for=condition=Established` fails at once on a CRD without
# a status yet (".status.conditions accessor error: <nil>"); the bootstrap
# waits it out instead of failing (wait-crds.nix), within a time limit.
{
  labs,
  lib,
  master,
  pkgs,
  testLib,
}:

let
  # A fake kubectl: the API is up, nothing is bootstrapped yet, and its
  # first $KFAILS waits (default 2) fail as a CRD without a status does.
  # Every call is logged in $KLOG.
  kubectl = pkgs.writeShellScriptBin "kubectl" ''
    echo "$*" >>"$KLOG"
    case "$*" in
      *"get --raw /readyz"*) exit 0 ;;
      *"get applications.argoproj.io apps"* | *"get kustomizations.kustomize.toolkit.fluxcd.io apps"*) exit 1 ;;
      wait*)
        n=$(cat "$KSTATE" 2>/dev/null || echo 0)
        n=$((n + 1))
        echo "$n" >"$KSTATE"
        if [ "$n" -le "''${KFAILS:-2}" ]; then
          echo 'error: .status.conditions accessor error: <nil> is of the type <nil>, expected []interface{}' >&2
          exit 1
        fi
        ;;
      *"create namespace"*) echo "apiVersion: v1" ;;
      # Longhorn's first sync went through.
      *"applications.argoproj.io longhorn -o json"*)
        echo '{"status": {"sync": {"status": "Synced"}, "health": {"status": "Healthy"}}}' ;;
      *"-o json"*) echo '{}' ;;
      *" -f -"* | *"/dev/stdin"*) cat >/dev/null ;;
    esac
    exit 0
  '';
  scriptOf = lab: service: pkgs.writeText service (master lab).systemd.services.${service}.script;
  argocd = scriptOf labs.default "argocd-bootstrap";
  flux = scriptOf labs.flux "flux-bootstrap";
  waitCrds = pkgs.writeText "wait-crds.sh" (import ../../modules/k8s/backends/gitops/wait-crds.nix);
  run = "export KLOG=$PWD/$1.log KSTATE=$PWD/$1.state; bash -e";
in
{
  gitops-bootstrap = testLib.mkSandboxTest {
    name = "gitops-bootstrap";
    runtimeInputs = [
      kubectl
      pkgs.jq
    ];
    setup = ''
      boot() { (${run} "$2"); }
    '';
    steps = [
      {
        desc = "Argo CD's bootstrap waits out CRDs without a status yet";
        succeed = "boot argocd ${argocd} >argocd.out 2>&1 || { cat argocd.out; false; }";
      }
      {
        desc = "...trying again until they're established (three waits: two failed)";
        succeed = "[ \"$(grep -c '^wait --for=condition=Established' argocd.log)\" = 3 ] && grep -q 'Waiting for the CRDs to be established' argocd.out";
      }
      {
        desc = "...then installs Argo CD and the parent Application";
        succeed = "grep -q 'Creating the parent Application' argocd.out && grep -q '^Done' argocd.out";
      }
      {
        desc = "...once its repo server answers (the parent's first comparison would fail, and wait minutes for the next)";
        succeed = ''
          repo=$(grep -n 'rollout status deployment/argocd-repo-server' argocd.log | cut -d: -f1)
          apps=$(grep -n 'apply -f .*Application-apps.yaml' argocd.log | cut -d: -f1)
          [ -n "$repo" ] && [ -n "$apps" ] && [ "$repo" -lt "$apps" ]
        '';
      }
      {
        desc = "Flux's bootstrap waits them out too";
        succeed = "boot flux ${flux} >flux.out 2>&1 || { cat flux.out; false; }";
      }
      {
        desc = "...trying again until they're established";
        succeed = "[ \"$(grep -c '^wait --for=condition=Established' flux.log)\" -ge 3 ] && grep -q '^Done' flux.out";
      }
      {
        desc = "CRDs that never get established: it gives up after its time limit, with kubectl's error";
        succeed = ''
          export KLOG=$PWD/never.log KSTATE=$PWD/never.state KFAILS=1000
          if bash -ec ". ${waitCrds}; wait_established 3 -f crd.yaml" >never.out 2>&1; then false; fi
          grep -q 'accessor error' never.out && grep -q "aren't established after 3s" never.out
          [ "$(grep -c '^wait' never.log)" -ge 2 ]
        '';
      }
    ];
  };
}
