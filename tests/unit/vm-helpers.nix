# The VM tests' own helpers, run in the build sandbox against a fake
# kubectl: apply-render (tests/vm/apply-render.nix, the upgrade test's)
# rides out a k3s that's still starting.
{ pkgs, testLib }:

let
  # A fake kubectl: /readyz fails $KREADY times (default 2), a CRD's first
  # $KDROP applies (default 1) lose the connection like a starting k3s's,
  # an object named "denied" is refused. Every call is logged in $KLOG.
  kubectl = pkgs.writeShellScriptBin "kubectl" ''
    echo "$*" >>"$KLOG"
    count() {
      n=$(cat "$KLOG.$1" 2>/dev/null || echo 0)
      n=$((n + 1))
      echo "$n" >"$KLOG.$1"
      echo "$n"
    }
    case "$*" in
      *"get --raw /readyz"*)
        [ "$(count ready)" -gt "''${KREADY:-2}" ] || exit 1
        ;;
      "apply --server-side --force-conflicts -f "*CustomResourceDefinition-*)
        if [ "$(count crd)" -le "''${KDROP:-1}" ]; then
          echo 'error: http2: server sent GOAWAY and closed the connection; LastStreamID=1, ErrCode=NO_ERROR' >&2
          exit 1
        fi
        ;;
      *"create namespace"*) echo "apiVersion: v1" ;;
      *Deployment-denied*)
        echo 'Error from server (Forbidden): denied' >&2
        exit 1
        ;;
    esac
    exit 0
  '';
  apply = import ../vm/apply-render.nix { inherit pkgs kubectl; };
  object = name: ''
    apiVersion: apps/v1
    kind: Deployment
    metadata:
      name: ${name}
      namespace: demo
  '';
in
{
  apply-render = testLib.mkSandboxTest {
    name = "apply-render";
    runtimeInputs = [ apply ];
    setup = ''
      mkdir -p env bad
      echo 'kind: CustomResourceDefinition' >env/CustomResourceDefinition-demo.yaml
      cp env/CustomResourceDefinition-demo.yaml bad/
      cat >env/Deployment-demo.yaml <<'YAML'
      ${object "demo"}
      YAML
      cat >bad/Deployment-denied.yaml <<'YAML'
      ${object "denied"}
      YAML
      render() { (export KLOG=$PWD/$1.log; shift; apply-render "$@"); }
    '';
    steps = [
      {
        desc = "it waits for the API server, and tries an apply again when the connection drops";
        succeed = "render ok env yes >ok.out 2>&1 || { cat ok.out; false; }";
      }
      {
        desc = ".../readyz until it answers, the dropped CRD applied again, then the rest";
        succeed = ''
          [ "$(grep -c 'get --raw /readyz' ok.log)" -ge 3 ]
          [ "$(grep -c '^apply.*CustomResourceDefinition-demo' ok.log)" = 2 ]
          grep -q 'dropped the connection (try 1)' ok.out && grep -q '1 CRDs, 1 objects, 0 rejected' ok.out
        '';
      }
      {
        desc = "an object the API server refuses isn't tried again: it's counted as rejected";
        succeed = ''
          if render denied bad no >denied.out 2>&1; then false; fi
          [ "$(grep -c 'Deployment-denied' denied.log)" = 1 ]
          grep -q '1 CRDs, 1 objects, 1 rejected' denied.out
        '';
      }
      {
        desc = "a connection that keeps dropping: it gives up after 5 tries";
        succeed = ''
          if KDROP=100 render dropped env yes >dropped.out 2>&1; then false; fi
          [ "$(grep -c 'apply.*CustomResourceDefinition-demo' dropped.log)" = 5 ]
          grep -q 'CRD CustomResourceDefinition-demo.yaml rejected' dropped.out
        '';
      }
    ];
  };
}
