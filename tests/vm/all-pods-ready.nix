# A VM test subtest: every pod in the cluster comes up. A test checks the
# apps it's about; in a lab without GitOps k3s deploys the whole render, and
# a pod whose image wasn't preloaded (the VMs have no internet) would sit in
# ImagePullBackOff unnoticed. Put it after the test's bring-up, before the
# test makes pods of its own fail on purpose.
#
# Until the deadline (timeout, seconds), every pod must be Running with
# every container Ready, twice in a row 15 seconds apart (so a crash-looping
# one that's briefly up doesn't pass), except:
#   - Succeeded pods (a Job's finished run)
#   - pods of a Job that has completed (an earlier, failed try of it)
#   - pods being deleted (a rollout's old ones)
#   - except: { "<namespace>/<pod name regex>" = "why it never becomes Ready"; }
#     (matched against "<namespace>/<name>" from the start)
# Otherwise it fails, and prints each pod that isn't up (its phase, each
# container's waiting or last termination reason and message:
# ImagePullBackOff, CrashLoopBackOff, ...) and its recent events.
#
# on: the machine with kubectl (k3s).
{ pkgs }:

{
  timeout ? 600,
  except ? { },
  on ? null,
}:

let
  check = pkgs.writeShellApplication {
    name = "all-pods-ready";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      timeout=$1 except=$2
      k() { k3s kubectl "$@"; }
      tmp=$(mktemp -d)
      # The pods that aren't up: "<namespace> <name>" per line.
      bad() {
        k get pods -A -o json >"$tmp/pods" || return 2
        k get jobs -A -o json >"$tmp/jobs" || return 2
        jq -r --slurpfile jobs "$tmp/jobs" --argjson except "$except" '
          ([$jobs[0].items[]
            | select(any(.status.conditions[]?; .type == "Complete" and .status == "True"))
            | "\(.metadata.namespace)/\(.metadata.name)"]) as $complete
          | .items[]
          | .metadata.namespace as $ns
          | "\($ns)/\(.metadata.name)" as $id
          | select(.metadata.deletionTimestamp == null)
          | select(.status.phase != "Succeeded")
          | select([.metadata.ownerReferences[]? | select(.kind == "Job")
              | "\($ns)/\(.name)" as $j | $complete | any(. == $j)] | any | not)
          | select(.status.phase != "Running"
              or ([.status.containerStatuses[]? | .ready] | (length == 0 or any(. | not))))
          | select([$except | keys[] as $re | $id | test("^" + $re)] | any | not)
          | "\($ns) \(.metadata.name)"
        ' "$tmp/pods"
      }
      # Each pod that isn't up, and why.
      explain() {
        local ns name
        while read -r ns name; do
          echo "=== $ns/$name"
          k -n "$ns" get pod "$name" -o json | jq -r '
            "phase: \(.status.phase)\(if .status.reason then " (\(.status.reason): \(.status.message // ""))" else "" end)",
            "owner: \([.metadata.ownerReferences[]? | "\(.kind)/\(.name)"] | join(" ")) security context: \(.spec.securityContext // {} | tojson) \([.spec.containers[]? | .securityContext // {}] | tojson)",
            (.status.conditions[]? | select(.status != "True")
              | "condition \(.type): \(.reason // "") \(.message // "")"),
            (((.status.initContainerStatuses // []) + (.status.containerStatuses // []))[]
              | "container \(.name) (\(.image)): ready=\(.ready) restarts=\(.restartCount)"
                + (if .state.waiting then " waiting: \(.state.waiting.reason) \(.state.waiting.message // "")"
                   elif .state.terminated then " terminated: \(.state.terminated.reason) (exit \(.state.terminated.exitCode)) \(.state.terminated.message // "")"
                   else "" end)
                + (if .lastState.terminated then "; last: \(.lastState.terminated.reason) (exit \(.lastState.terminated.exitCode))" else "" end))
          ' || true
          echo "namespace annotations: $(k get namespace "$ns" -o jsonpath='{.metadata.annotations}' 2>&1)"
          echo "--- events"
          k -n "$ns" get events --field-selector "involvedObject.name=$name" \
            --sort-by=.lastTimestamp 2>&1 | tail -n 10 || true
          echo "--- logs (last 20 lines)"
          k -n "$ns" logs "$name" --all-containers --tail=20 2>&1 | tail -n 40 || true
        done <<<"$1"
      }

      deadline=$((SECONDS + timeout))
      passes=0 last=""
      while ((SECONDS < deadline)); do
        if now=$(bad); then
          if [[ -z $now ]]; then
            passes=$((passes + 1))
            if ((passes == 2)); then
              echo "every pod is up" >&2
              k get pods -A -o wide
              jq -rn --argjson except "$except" '$except | to_entries[] | "not checked: \(.key): \(.value)"'
              exit 0
            fi
          else
            passes=0
            if [[ $now != "$last" ]]; then
              echo "waiting for: $(tr '\n' ' ' <<<"$now")" >&2
              last=$now
            fi
          fi
        else
          passes=0
          echo "kubectl failed; trying again" >&2
        fi
        sleep 15
      done
      echo "These pods didn't come up within $timeout seconds (a missing preload shows as ImagePullBackOff or ErrImagePull: add the image in tests/vm/preloads.nix):"
      if now=$(bad); then
        explain "$now"
      fi
      k get pods -A -o wide || true
      exit 1
    '';
  };
in
{
  name = "every pod comes up";
  steps = [
    (
      {
        desc = "every pod is Running and Ready (or a finished Job's)";
        succeed = "${check}/bin/all-pods-ready ${toString timeout} ${pkgs.lib.escapeShellArg (builtins.toJSON except)}";
      }
      // pkgs.lib.optionalAttrs (on != null) { inherit on; }
    )
  ];
}
