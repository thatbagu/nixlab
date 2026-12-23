{
  lib,
  pkgs,
  derived,
  ...
}:

with lib;
# Switching the gateway back from Cilium's (ingress.implementation): Cilium
# made a LoadBalancer Service for the Gateway, holding its address, and
# leaves it once the Gateway isn't its class anymore; the Gateway stays (it's
# protected), so nothing else removes it. Once the Gateway is on Traefik's
# class, the master deletes it, freeing the address for Traefik's Service.
# Cilium also leaves its status on routes: one created while its operator
# still ran with the Gateway API (Argo CD's UI route, back with Traefik)
# keeps Cilium's "Accepted=False NoMatchingParent" for good, which Argo CD
# reads as Degraded: the app-of-apps then never prunes the old app. Once
# the operator runs without the Gateway API, the master removes Cilium's
# entries from the routes' status. And its Envoy config for the Gateway
# (CiliumEnvoyConfig cilium-gateway-<name>), which nothing else removes
# either. Traefik's pod, created while Cilium's agent restarted, can lose
# its network for good (never Ready: its Service has no backend, and its
# app never syncs): once Cilium has settled, a Traefik pod that isn't
# Ready, or is older than the agent, is deleted once, to start anew.
{
  systemd.services.nixlab-gateway-handover =
    mkIf
      (
        derived.layers.ingress
        && derived.networkStack == "cilium"
        && derived.ingressImplementation == "traefik"
      )
      {
        description = "Free the gateway's address and routes from what Cilium left";
        after = [ "k3s.service" ];
        wants = [ "k3s.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [
          pkgs.kubectl
          pkgs.jq
        ];
        environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        script = ''
          until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
          svc=cilium-gateway-${derived.gateway.name}
          ns=${derived.gateway.namespace}
          cilium=io.cilium/gateway-controller
          # The routes with a status entry of Cilium's, one JSON per line.
          stale() {
            kubectl get httproutes.gateway.networking.k8s.io -A -o json 2>/dev/null \
              | jq -c --arg c "$cilium" '.items[]? | select(any(.status.parents[]?; .controllerName == $c))'
          }
          # Cilium's Envoy configs for nixlab's Gateways, by name.
          envoyConfigs() {
            kubectl -n "$ns" get ciliumenvoyconfigs.cilium.io -o name 2>/dev/null | grep '/cilium-gateway-' || true
          }
          # Kept until Traefik is Ready (across failed runs and reboots):
          # "pending", a handover whose Traefik check hasn't passed yet
          # (so a rerun checks it again, even with nothing of Cilium's
          # left); "restarted", the Traefik pods it deleted (name, UID),
          # so none is ever deleted a second time.
          state=''${STATE_DIRECTORY:-/var/lib/nixlab-gateway-handover}
          mkdir -p "$state"
          if [ ! -e "$state/pending" ] && ! kubectl -n "$ns" get service "$svc" >/dev/null 2>&1 \
            && [ -z "$(stale)" ] && [ -z "$(envoyConfigs)" ]; then
            exit 0
          fi
          touch "$state/pending"
          # Wait for the Gateway to be Traefik's (the new render applied).
          for _ in $(seq 360); do
            class=$(kubectl -n "$ns" get gateway ${derived.gateway.name} -o jsonpath='{.spec.gatewayClassName}' 2>/dev/null || true)
            [ "$class" = traefik ] && break
            sleep 10
          done
          [ "$class" = traefik ] || { echo "The Gateway isn't Traefik's yet"; exit 1; }
          kubectl -n "$ns" delete service "$svc" --ignore-not-found
          echo "Removed Cilium's leftover Service $svc."
          # Cilium's operator without the Gateway API: its settings changed
          # and it restarted on them (backends/network/stacks/cilium/cilium-app.nix). Its
          # settings unreadable: unknown, so waited for, never taken as off.
          # (Without the key, the chart leaves the Gateway API off.)
          for _ in $(seq 180); do
            api=$(
              set -o pipefail
              kubectl -n kube-system get configmap cilium-config -o json 2>/dev/null | jq -r '.data["enable-gateway-api"] // "false"'
            ) || api=unknown
            [ "$api" = false ] && break
            sleep 10
          done
          [ "$api" = false ] || { echo "Cilium's Gateway API isn't off (enable-gateway-api: $api)"; exit 1; }
          kubectl -n kube-system rollout status deployment/cilium-operator --timeout=15m
          kubectl -n kube-system rollout status daemonset/cilium --timeout=15m
          # Its Envoy config for the Gateway: without the Gateway API, no
          # one removes it.
          for c in $(envoyConfigs); do
            kubectl -n "$ns" delete "$c" --ignore-not-found
            echo "Removed Cilium's leftover Envoy config $c."
          done
          # Its entries, removed until none comes back (an operator on its
          # way out may still write one). Once per activation is enough:
          # from here on the operator runs without the Gateway API, so
          # nothing writes Cilium's status on a route again.
          for _ in $(seq 10); do
            routes=$(stale)
            [ -z "$routes" ] && break
            while read -r r; do
              parents=$(jq -c --arg c "$cilium" '[.status.parents[] | select(.controllerName != $c)]' <<<"$r")
              kubectl -n "$(jq -r .metadata.namespace <<<"$r")" patch httproute "$(jq -r .metadata.name <<<"$r")" \
                --subresource=status --type=merge -p "{\"status\":{\"parents\":$parents}}"
              echo "Removed Cilium's status from route $(jq -r '.metadata.namespace + "/" + .metadata.name' <<<"$r")."
            done <<<"$routes"
            sleep 30
          done
          [ -z "$(stale)" ] || { echo "Cilium's status keeps coming back on routes"; exit 1; }
          # Traefik's pods Ready. One created before Cilium's agent was
          # Ready again, or Running but not Ready for 5 minutes, lost its
          # network across the agent's restart: deleted once (its
          # Deployment starts a new one), then waited for again. Bounded:
          # once per handover, reruns included; still not Ready, the unit
          # fails, saying so (systemd reruns it: the check, no more restarts).
          traefik() {
            kubectl -n "$ns" get pods -l app.kubernetes.io/name=traefik \
              --field-selector=status.phase!=Succeeded,status.phase!=Failed -o json
          }
          isReady='any(.status.conditions[]?; .type == "Ready" and .status == "True")'
          traefikReady() {
            for _ in $(seq "$1"); do
              [ "$(traefik | jq -r "(.items | length > 0) and all(.items[]; $isReady)")" = true ] && return 0
              sleep 10
            done
            return 1
          }
          # $1: "<name> <uid>" lines.
          restart() {
            while read -r p uid; do
              echo "$p $uid" >>"$state/restarted"
              kubectl -n "$ns" delete pod "$p" --ignore-not-found --wait=false
              echo "Restarted Traefik's pod $p ($2)."
            done <<<"$1"
          }
          restarted() { [ -s "$state/restarted" ]; }
          pods='.metadata.name + " " + .metadata.uid'
          agent=$(
            kubectl -n kube-system get pods -l k8s-app=cilium -o json \
              | jq -r "[.items[] | .status.conditions[]? | select(.type == \"Ready\" and .status == \"True\") | .lastTransitionTime] | max // empty"
          )
          if [ -n "$agent" ] && ! restarted; then
            old=$(traefik | jq -r --arg t "$agent" ".items[] | select(.metadata.creationTimestamp < \$t) | $pods")
            if [ -n "$old" ]; then
              restart "$old" "created before Cilium's agent was Ready again, at $agent"
            fi
          fi
          if ! traefikReady 30; then
            stuck=$(traefik | jq -r ".items[] | select(.status.phase == \"Running\" and ($isReady | not)) | $pods")
            if restarted || [ -z "$stuck" ]; then
              echo "Traefik isn't Ready: kubectl -n $ns get pods -l app.kubernetes.io/name=traefik"
              exit 1
            fi
            restart "$stuck" "Running but not Ready"
            traefikReady 60 || { echo "Traefik isn't Ready, even restarted: kubectl -n $ns get pods -l app.kubernetes.io/name=traefik"; exit 1; }
          fi
          rm -f "$state/pending" "$state/restarted"
          echo "Traefik is Ready."
        '';
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 60;
          StateDirectory = "nixlab-gateway-handover";
        };
      };
}
