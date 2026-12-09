# Switching the gateway back from Cilium's to Traefik (vm-gateway-switch,
# "and back to Traefik"): the master's nixlab-gateway-handover, run in the
# build sandbox against a fake kubectl. Cilium leaves its Service holding the
# gateway's address, and its status on routes: Argo CD's UI route, created
# while Cilium's operator still ran with the Gateway API, kept Cilium's
# "Accepted=False NoMatchingParent", so Argo CD saw the route Degraded and
# the app-of-apps never removed Cilium's gateway app. Its Envoy config for
# the Gateway stayed too; and Traefik's pod, created while Cilium's agent
# restarted, never became Ready (its Service had no backend), so Traefik's
# app never synced.
{
  labs,
  master,
  pkgs,
  testLib,
}:

let
  # A fake kubectl over $HOME: the API is up, the Gateway is Traefik's,
  # Cilium's Gateway API is off (its configmap unreadable the next
  # $HOME/cm-fails times); $HOME/svc while Cilium's Service exists,
  # $HOME/routes.json the routes (patches of their status apply to it);
  # $HOME/cec while Cilium's Envoy config for the Gateway exists (another
  # CiliumEnvoyConfig, not the gateway's, always does); $HOME/agent.json
  # Cilium's agent pods, $HOME/traefik.json Traefik's (a deleted one is
  # replaced by traefik-new, Ready if $HOME/new-ready says True).
  # Every call is logged in $HOME/calls.
  kubectl = pkgs.writeShellScriptBin "kubectl" ''
    echo "$*" >>"$HOME/calls"
    case "$*" in
      *"get --raw /readyz"*) exit 0 ;;
      *"get service cilium-gateway-nixlab"*) [ -e "$HOME/svc" ] ;;
      *"delete service cilium-gateway-nixlab"*) rm -f "$HOME/svc" ;;
      *"get gateway nixlab"*) printf traefik ;;
      *"get configmap cilium-config"*)
        n=$(cat "$HOME/cm-fails" 2>/dev/null || echo 0)
        if [ "$n" -gt 0 ]; then
          echo $((n - 1)) >"$HOME/cm-fails"
          echo 'error: the server is currently unable to handle the request' >&2
          exit 1
        fi
        echo '{"data": {"enable-gateway-api": "false"}}'
        ;;
      *"rollout status"*) exit 0 ;;
      *"get ciliumenvoyconfigs.cilium.io -o name"*)
        [ -e "$HOME/cec" ] && echo ciliumenvoyconfig.cilium.io/cilium-gateway-nixlab
        echo ciliumenvoyconfig.cilium.io/hubble-l7
        ;;
      *"delete ciliumenvoyconfig.cilium.io/cilium-gateway-nixlab"*) rm -f "$HOME/cec" ;;
      *"get pods -l k8s-app=cilium -o json"*) cat "$HOME/agent.json" ;;
      *"get pods -l app.kubernetes.io/name=traefik"*) cat "$HOME/traefik.json" ;;
      *"delete pod "*)
        jq --arg n "$5" --arg r "$(cat "$HOME/new-ready")" \
          '.items |= map(select(.metadata.name != $n)) + [{metadata: {name: "traefik-new", uid: "uid-new", creationTimestamp: "2026-12-09T02:00:00Z"}, status: {phase: "Running", conditions: [{type: "Ready", status: $r}]}}]' \
          "$HOME/traefik.json" >"$HOME/traefik.new" && mv "$HOME/traefik.new" "$HOME/traefik.json"
        ;;
      *"get httproutes.gateway.networking.k8s.io -A -o json"*) cat "$HOME/routes.json" ;;
      *"patch httproute"*)
        ns=$2 name=$5 patch=''${*: -1}
        jq --arg ns "$ns" --arg n "$name" --argjson p "$patch" \
          '.items |= map(if .metadata.namespace == $ns and .metadata.name == $n then .status.parents = $p.status.parents else . end)' \
          "$HOME/routes.json" >"$HOME/routes.new" && mv "$HOME/routes.new" "$HOME/routes.json"
        ;;
      *) echo "unexpected: $*" >&2; exit 1 ;;
    esac
  '';
  # No waiting in the sandbox.
  sleep = pkgs.writeShellScriptBin "sleep" "exit 0";
  script = pkgs.writeText "gateway-handover" (master labs.cilium)
  .systemd.services.nixlab-gateway-handover.script;
  parent = controller: accepted: {
    controllerName = controller;
    parentRef.name = "nixlab";
    conditions = [
      {
        type = "Accepted";
        status = accepted;
      }
    ];
  };
  route = ns: name: parents: {
    metadata = {
      inherit name;
      namespace = ns;
    };
    status = { inherit parents; };
  };
  routes = pkgs.writeText "routes.json" (
    builtins.toJSON {
      items = [
        (route "argocd" "argocd" [
          (parent "traefik.io/gateway-controller" "True")
          (parent "io.cilium/gateway-controller" "False")
        ])
        (route "whoami" "whoami" [ (parent "traefik.io/gateway-controller" "True") ])
      ];
    }
  );
  # Cilium's agent Ready again at 01:40 (after its restart).
  agent = pkgs.writeText "agent.json" (
    builtins.toJSON {
      items = [
        {
          metadata.name = "cilium-r6ns8";
          status.conditions = [
            {
              type = "Ready";
              status = "True";
              lastTransitionTime = "2026-12-09T01:40:00Z";
            }
          ];
        }
      ];
    }
  );
  pods =
    name: created: phase: ready:
    pkgs.writeText "traefik.json" (
      builtins.toJSON {
        items = [
          {
            metadata = {
              inherit name;
              creationTimestamp = created;
              uid = "uid-${name}";
            };
            status = {
              inherit phase;
              conditions = [
                {
                  type = "Ready";
                  status = ready;
                }
              ];
            };
          }
        ];
      }
    );
  # Fine: created after the agent was Ready, and Ready.
  healthy = pods "traefik-ok" "2026-12-09T01:45:00Z" "Running" "True";
  run = "bash -e ${script} >out 2>&1 || { cat out; false; }";
  deletes = "$(grep -c 'delete pod' \"$HOME/calls\")";
in
{
  gateway-handover = testLib.mkSandboxTest {
    name = "gateway-handover";
    runtimeInputs = [
      kubectl
      sleep
      pkgs.jq
    ];
    setup = ''
      # Back to just switched: Cilium's leftovers there, Traefik's pods as
      # given ($1), a restarted one Ready ($2, by default).
      # The handover's state directory (systemd's StateDirectory).
      export STATE_DIRECTORY=$HOME/state
      reset() {
        rm -rf "$STATE_DIRECTORY"
        install -m 644 ${routes} "$HOME/routes.json"
        install -m 644 ${agent} "$HOME/agent.json"
        install -m 644 "$1" "$HOME/traefik.json"
        touch "$HOME/svc" "$HOME/cec"
        echo "''${2:-True}" >"$HOME/new-ready"
        : >"$HOME/calls"
      }
      reset ${healthy}
    '';
    steps = [
      {
        desc = "back on Traefik, the handover runs through";
        succeed = run;
      }
      {
        desc = "...removing Cilium's Service, which holds the gateway's address";
        succeed = "[ ! -e \"$HOME/svc\" ]";
      }
      {
        desc = "...and Cilium's stale status on a route, keeping Traefik's";
        succeed = ''
          [ "$(jq -c '[.items[] | select(.metadata.name == "argocd") | .status.parents[].controllerName]' "$HOME/routes.json")" = '["traefik.io/gateway-controller"]' ]
          grep -q "Removed Cilium's status from route argocd/argocd" out
        '';
      }
      {
        desc = "...leaving a route Cilium never wrote to alone";
        succeed = ''
          [ "$(jq -c '[.items[] | select(.metadata.name == "whoami") | .status.parents[].controllerName]' "$HOME/routes.json")" = '["traefik.io/gateway-controller"]' ]
          ! grep -q 'patch httproute whoami' "$HOME/calls"
        '';
      }
      {
        desc = "...and Cilium's Envoy config for the Gateway, once its agent has rolled out, leaving others alone";
        succeed = ''
          [ ! -e "$HOME/cec" ]
          grep -q "Removed Cilium's leftover Envoy config ciliumenvoyconfig.cilium.io/cilium-gateway-nixlab" out
          ! grep -q 'delete ciliumenvoyconfig.cilium.io/hubble-l7' "$HOME/calls"
          agent=$(grep -n 'rollout status daemonset/cilium' "$HOME/calls" | cut -d: -f1)
          cec=$(grep -n 'delete ciliumenvoyconfig' "$HOME/calls" | cut -d: -f1)
          [ -n "$agent" ] && [ "$agent" -lt "$cec" ]
        '';
      }
      {
        desc = "...checking Traefik is Ready, and restarting no pod that is";
        succeed = ''
          grep -q 'Traefik is Ready.' out
          [ ${deletes} = 0 ]
        '';
      }
      {
        desc = "with nothing of Cilium's left (every later boot), it ends at once";
        succeed = ''
          : >"$HOME/calls"
          ${run}
          ! grep -qE 'get gateway|configmap|rollout|patch|delete' "$HOME/calls"
        '';
      }
      {
        desc = "only Cilium's Envoy config left: it still goes through, and removes it";
        succeed = ''
          reset ${healthy}; rm "$HOME/svc"
          jq '.items |= map(.status.parents |= map(select(.controllerName != "io.cilium/gateway-controller")))' ${routes} >"$HOME/routes.json"
          ${run}
          [ ! -e "$HOME/cec" ]
        '';
      }
      {
        desc = "a Traefik pod created before Cilium's agent was Ready again: restarted once, then Ready";
        succeed = ''
          reset ${pods "traefik-old" "2026-12-09T01:39:30Z" "Running" "True"}
          ${run}
          [ ${deletes} = 1 ]
          grep -q 'delete pod traefik-old' "$HOME/calls"
          grep -q "Restarted Traefik's pod traefik-old (created before Cilium's agent was Ready again" out
          grep -q 'Traefik is Ready.' out
        '';
      }
      {
        desc = "a Traefik pod Running but never Ready: restarted once, then Ready";
        succeed = ''
          reset ${pods "traefik-stuck" "2026-12-09T01:45:00Z" "Running" "False"}
          ${run}
          [ ${deletes} = 1 ]
          grep -q "Restarted Traefik's pod traefik-stuck (Running but not Ready)" out
          grep -q 'Traefik is Ready.' out
        '';
      }
      {
        desc = "...and still not Ready restarted: it fails (systemd retries), restarting it only once";
        succeed = ''
          reset ${pods "traefik-stuck" "2026-12-09T01:45:00Z" "Running" "False"} False
          ! bash -e ${script} >out 2>&1
          [ ${deletes} = 1 ]
          grep -q "Traefik isn't Ready, even restarted" out
        '';
      }
      {
        desc = "a pod older than the agent, restarted, and its successor not Ready: no second restart";
        succeed = ''
          reset ${pods "traefik-old" "2026-12-09T01:39:30Z" "Running" "False"} False
          ! bash -e ${script} >out 2>&1
          [ ${deletes} = 1 ]
          grep -q "Traefik isn't Ready" out
        '';
      }
      {
        desc = "a failed Traefik check, then systemd's rerun with nothing of Cilium's left: it checks Traefik again";
        succeed = ''
          reset ${pods "traefik-stuck" "2026-12-09T01:45:00Z" "Running" "False"} False
          ! bash -e ${script} >out 2>&1
          [ ${deletes} = 1 ]
          grep -qx 'traefik-stuck uid-traefik-stuck' "$STATE_DIRECTORY/restarted"
          # (Cilium's leftovers are gone; the restarted pod gets Ready late.)
          [ ! -e "$HOME/svc" ] && [ ! -e "$HOME/cec" ]
          jq '.items[].status.conditions[0].status = "True"' "$HOME/traefik.json" >"$HOME/traefik.new"
          mv "$HOME/traefik.new" "$HOME/traefik.json"
          : >"$HOME/calls"
          ${run}
          grep -q 'get pods -l app.kubernetes.io/name=traefik' "$HOME/calls"
          grep -q 'Traefik is Ready.' out
          [ ${deletes} = 0 ]
          [ ! -e "$STATE_DIRECTORY/pending" ] && [ ! -e "$STATE_DIRECTORY/restarted" ]
        '';
      }
      {
        desc = "...and once Traefik was Ready, the next run ends at once";
        succeed = ''
          : >"$HOME/calls"
          ${run}
          ! grep -qE 'get pods|get gateway|rollout|delete' "$HOME/calls"
        '';
      }
      {
        desc = "a rerun with Traefik still not Ready fails again, deleting no second pod";
        succeed = ''
          reset ${pods "traefik-stuck" "2026-12-09T01:45:00Z" "Running" "False"} False
          ! bash -e ${script} >out 2>&1
          ! bash -e ${script} >out 2>&1
          [ ${deletes} = 1 ]
          grep -q "Traefik isn't Ready" out
          [ -e "$STATE_DIRECTORY/pending" ]
        '';
      }
      {
        desc = "a rerun after restarting a pod older than the agent: no second restart, even of its successor";
        succeed = ''
          reset ${pods "traefik-old" "2026-12-09T01:39:30Z" "Running" "False"} False
          ! bash -e ${script} >out 2>&1
          # Its successor, now also older than an agent Ready again later.
          jq '.items[0].status.conditions[0].lastTransitionTime = "2026-12-09T02:30:00Z"' ${agent} >"$HOME/agent.json"
          ! bash -e ${script} >out 2>&1
          [ ${deletes} = 1 ]
        '';
      }
      {
        desc = "a Traefik pod still Pending (its image pulling, say): not restarted";
        succeed = ''
          reset ${pods "traefik-pending" "2026-12-09T01:45:00Z" "Pending" "False"}
          ! bash -e ${script} >out 2>&1
          [ ${deletes} = 0 ]
          grep -q "Traefik isn't Ready" out
        '';
      }
      {
        desc = "Cilium's settings unreadable for a while: it waits, never taking them as off";
        succeed = ''
          reset ${healthy}; echo 2 >"$HOME/cm-fails"
          ${run}
          [ "$(grep -c 'get configmap cilium-config' "$HOME/calls")" = 3 ]
          conf=$(grep -n 'get configmap cilium-config' "$HOME/calls" | tail -1 | cut -d: -f1)
          rollout=$(grep -n 'rollout status deployment/cilium-operator' "$HOME/calls" | cut -d: -f1)
          [ "$conf" -lt "$rollout" ]
        '';
      }
      {
        desc = "...and unreadable for good: it fails (systemd retries), touching no route";
        succeed = ''
          reset ${healthy}; echo 1000 >"$HOME/cm-fails"
          ! bash -e ${script} >out 2>&1
          grep -q "Cilium's Gateway API isn't off (enable-gateway-api: unknown)" out
          ! grep -qE 'rollout|patch' "$HOME/calls"
        '';
      }
    ];
  };
}
