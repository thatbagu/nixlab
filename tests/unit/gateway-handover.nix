# Switching the gateway back from Cilium's to Traefik (vm-gateway-switch,
# "and back to Traefik"): the master's nixlab-gateway-handover, run in the
# build sandbox against a fake kubectl. Cilium leaves its Service holding the
# gateway's address, and its status on routes: Argo CD's UI route, created
# while Cilium's operator still ran with the Gateway API, kept Cilium's
# "Accepted=False NoMatchingParent", so Argo CD saw the route Degraded and
# the app-of-apps never removed Cilium's gateway app.
{
  labs,
  master,
  pkgs,
  testLib,
}:

let
  # A fake kubectl over $HOME: the API is up, the Gateway is Traefik's,
  # Cilium's Gateway API is off; $HOME/svc while Cilium's Service exists,
  # $HOME/routes.json the routes (patches of their status apply to it).
  # Every call is logged in $HOME/calls.
  kubectl = pkgs.writeShellScriptBin "kubectl" ''
    echo "$*" >>"$HOME/calls"
    case "$*" in
      *"get --raw /readyz"*) exit 0 ;;
      *"get service cilium-gateway-nixlab"*) [ -e "$HOME/svc" ] ;;
      *"delete service cilium-gateway-nixlab"*) rm -f "$HOME/svc" ;;
      *"get gateway nixlab"*) printf traefik ;;
      *"get configmap cilium-config"*) echo '{"data": {"enable-gateway-api": "false"}}' ;;
      *"rollout status"*) exit 0 ;;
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
  run = "bash -e ${script} >out 2>&1 || { cat out; false; }";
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
      cp ${routes} "$HOME/routes.json"; chmod u+w "$HOME/routes.json"; touch "$HOME/svc"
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
        desc = "with nothing of Cilium's left (every later boot), it ends at once";
        succeed = ''
          : >"$HOME/calls"
          ${run}
          ! grep -qE 'get gateway|configmap|rollout|patch' "$HOME/calls"
        '';
      }
    ];
  };
}
