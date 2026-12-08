# The VM tests' own helpers, run in the build sandbox against a fake
# kubectl: apply-render (tests/vm/apply-render.nix, the upgrade test's) and
# validate (tests/vm/validate.nix, vm-cluster's) ride out a k3s that's
# still starting and a slow runner.
{ pkgs, testLib }:

let
  # A fake kubectl: /readyz fails $KREADY times (default 2), a CRD's first
  # $KDROP applies (default 1) lose the connection like a starting k3s's,
  # its first $KWAIT CRD waits (default 0) fail as a CRD without a status
  # does, an object named "denied" is refused, a Job is already running
  # differently (immutable) and a copy of it is refused if its name has
  # "denied" too. Every call is logged in $KLOG.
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
      wait*)
        if [ "$(count wait)" -le "''${KWAIT:-0}" ]; then
          echo 'error: .status.conditions accessor error: <nil> is of the type <nil>, expected []interface{}' >&2
          exit 1
        fi
        ;;
      *"create namespace"*) echo "apiVersion: v1" ;;
      *"create --dry-run=server -f -"*)
        name=$(grep -m1 '^  name: ' | awk '{print $2}')
        echo "copy $name" >>"$KLOG"
        case $name in *denied*)
          echo 'Error from server (Invalid): denied' >&2
          exit 1
          ;;
        esac
        ;;
      *Job-*)
        echo 'The Job "x" is invalid: spec.template: Invalid value: {}: field is immutable' >&2
        exit 1
        ;;
      *Deployment-webhook*)
        echo 'Error from server (InternalError): failed calling webhook "x": no endpoints available for service "x"' >&2
        exit 1
        ;;
      *Deployment-denied*)
        echo 'Error from server (Forbidden): denied' >&2
        exit 1
        ;;
    esac
    exit 0
  '';
  apply = import ../vm/apply-render.nix { inherit pkgs kubectl; };
  validate = import ../vm/validate.nix { inherit pkgs kubectl; };
  object = name: ''
    apiVersion: apps/v1
    kind: Deployment
    metadata:
      name: ${name}
      namespace: demo
  '';
  job = name: ''
    apiVersion: batch/v1
    kind: Job
    metadata:
      name: ${name}
      namespace: demo
    spec:
      template:
        metadata:
          labels:
            name: ${name}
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

  validate = testLib.mkSandboxTest {
    name = "validate";
    runtimeInputs = [ validate ];
    setup = ''
      mkdir -p env bad
      echo 'kind: CustomResourceDefinition' >env/CustomResourceDefinition-demo.yaml
      cp env/CustomResourceDefinition-demo.yaml bad/
      cat >env/Deployment-demo.yaml <<'YAML'
      ${object "demo"}
      YAML
      cat >env/Deployment-webhook.yaml <<'YAML'
      ${object "webhook"}
      YAML
      cat >env/Job-init.yaml <<'YAML'
      ${job "init"}
      YAML
      cat >bad/Job-denied.yaml <<'YAML'
      ${job "denied"}
      YAML
      cat >bad/Deployment-denied.yaml <<'YAML'
      ${object "denied"}
      YAML
      check() { (export KLOG=$PWD/$1.log; shift; validate "$@"); }
    '';
    steps = [
      {
        desc = "on a slow runner: it waits for the API server, a dropped CRD apply and CRDs without a status yet";
        succeed = "KWAIT=3 check ok env >ok.out 2>&1 || { cat ok.out; false; }";
      }
      {
        desc = ".../readyz until it answers, the CRD applied again, the wait tried again until established";
        succeed = ''
          [ "$(grep -c 'get --raw /readyz' ok.log)" -ge 3 ]
          [ "$(grep -c '^apply.*CustomResourceDefinition-demo' ok.log)" = 2 ]
          [ "$(grep -c '^wait --for=condition=Established' ok.log)" = 4 ]
          grep -q 'Waiting for the CRDs to be established' ok.out
          grep -q '1 CRDs, 3 objects, 0 rejected' ok.out
        '';
      }
      {
        desc = "a Job the cluster already runs differently is checked as a new object (a renamed copy)";
        succeed = "grep -qx 'copy init-check' ok.log";
      }
      {
        desc = "still, an object or a Job copy the API server refuses is rejected, and it fails";
        succeed = ''
          if check denied bad >denied.out 2>&1; then false; fi
          grep -q 'Job-denied.yaml: .*field is immutable' denied.out
          grep -q 'Deployment-denied.yaml: .*denied' denied.out
          grep -q '1 CRDs, 2 objects, 2 rejected' denied.out
        '';
      }
    ];
  };
}
