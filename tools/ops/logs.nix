# nixlab logs [-f] [--since <time>] [--dry-run] <app|node> [unit]: an app's
# logs wherever it runs, or a node's, from your machine. From the render
# (lib/build/apps-data.nix):
# - an app on Kubernetes: every container of its Deployment or StatefulSet
#   (prefixed with the pod and container), from the first master that
#   answers (as nixlab status reaches it: tools/nodes/cluster.nix); a NixOS image's
#   journal goes there too;
# - a native app: its unit's journal on its node (podman-<app>, or its NixOS
#   module's service);
# - a node (by hostname or its name in vars.nix): the errors since it booted,
#   or one unit's journal (`nixlab logs mymaster nixos-upgrade`).
# Without -f, the last 200 lines. A node with wakeOnLan that doesn't answer
# is woken first.
{
  pkgs,
  lib,
  vars,
  mkTool,
  appsData ? null,
  wakeHelpers,
  # Reaching the nodes and the cluster (tools/nodes/cluster.nix, built once
  # by tools/default.nix: shared with ca, backup, restore and status).
  cluster,
  ...
}:

let
  nodeNames = lib.unique (
    lib.concatLists (
      lib.mapAttrsToList (name: n: [
        name
        n.hostname
      ]) vars.nodes
    )
  );
in
mkTool {
  name = "logs";
  runtimeInputs = with pkgs; [
    jq
    openssh
    coreutils
  ];
  text = ''
    usage() { echo "usage: nixlab logs [-f] [--since <time>] [--dry-run] <app|node> [unit]" >&2; exit 2; }
    follow=0 since="" dry=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -f|--follow) follow=1; shift ;;
        --since) since=''${2:-}; [[ -n "$since" ]] || usage; shift 2 ;;
        -n|--dry-run) dry=1; shift ;;
        -*) usage ;;
        *) break ;;
      esac
    done
    target=''${1:-}; [[ -n "$target" ]] || usage
    unit=''${2:-}
    ${cluster.shell}
    ${wakeHelpers}

    data=''${NIXLAB_APPS_DATA:-${
      if appsData == null then "" else pkgs.writeText "nixlab-apps.json" (builtins.toJSON appsData)
    }}

    # Runs the remote command over SSH (or, --dry-run, says it would).
    run() {
      local host=$1 remote=$2 status=0
      if [[ $dry == 1 ]]; then
        echo "would run, over SSH as $user@$host:"
        echo "  $remote"
        exit 0
      fi
      # Asleep, with Wake-on-LAN: woken first.
      awake "$host" || true
      on "$host" "$remote" || status=$?
      [[ $status != 255 ]] || echo "Couldn't reach $host over SSH." >&2
      exit "$status"
    }
    # journalctl's options for the window asked for.
    jopts="--no-pager"
    if [[ $follow == 1 ]]; then jopts+=" -f -n 50"; else jopts+=" -n 200"; fi
    [[ -z "$since" ]] || jopts+=" --since $(printf '%q' "$since")"

    # A node: its errors since boot, or one unit.
    is_node=0
    for n in ${lib.concatMapStringsSep " " lib.escapeShellArg nodeNames}; do
      if [[ $n == "$target" ]]; then is_node=1; fi
    done
    if [[ $is_node == 1 ]]; then
      host=$(node_address "$target")
      if [[ -n "$unit" ]]; then
        run "$host" "sudo journalctl $jopts -u $(printf '%q' "$unit")"
      else
        run "$host" "sudo journalctl $jopts -b -p err"
      fi
    fi

    [[ -n "$data" ]] || { echo "logs needs your lab's render for an app (run it from your homelab repo); for a node, name it: ${lib.concatStringsSep ", " nodeNames}." >&2; exit 1; }
    native=$(jq -c --arg a "$target" '.native[$a] // empty' "$data")
    workload=$(jq -c --arg a "$target" '(.workloads // {})[$a] // empty' "$data")
    if [[ -z "$native" && -z "$workload" ]]; then
      echo "No app or node named \"$target\" in your lab. Its apps:" >&2
      jq -r '[(.native | keys[]), ((.workloads // {}) | keys[])] | unique | .[] | "  " + .' "$data" >&2
      echo "Its nodes: ${lib.concatStringsSep ", " nodeNames}" >&2
      exit 2
    fi

    if [[ -n "$native" ]]; then
      node=$(jq -r '.node' <<<"$native"); host=$(node_address "$node")
      u=$(jq -r '.unit // (if .module then .name else "podman-\(.name)" end + ".service")' <<<"$native")
      run "$host" "sudo journalctl $jopts -u $(printf '%q' "''${unit:-$u}")"
    fi

    # On Kubernetes, from the first master that answers.
    ns=$(jq -r '.namespace' <<<"$workload"); kind=$(jq -r '.kind' <<<"$workload")
    name=$(jq -r '.name' <<<"$workload")
    kopts="--all-containers --prefix --max-log-requests 20"
    if [[ $follow == 1 ]]; then kopts+=" -f --tail 50"; else kopts+=" --tail 200"; fi
    [[ -z "$since" ]] || kopts+=" --since $(printf '%q' "$since")"
    [[ -z "$unit" ]] || kopts="''${kopts/--all-containers/-c $(printf '%q' "$unit")}"
    remote="export KUBECONFIG=${cluster.kubeconfig}; exec kubectl -n $ns logs $kind/$name $kopts"
    [[ ''${#masters[@]} -gt 0 ]] || { echo "$target runs on Kubernetes, and vars.nix has no master: set master = true on a node (nodes.<name>.master)." >&2; exit 1; }
    if [[ $dry == 1 ]]; then
      master=''${masters[0]}
    else
      awake "''${masters[@]}" || true
      master=$(first_master) || { echo "No master answered over SSH (''${masters[*]}): can't reach the cluster." >&2; exit 1; }
    fi
    run "$master" "$remote"
  '';
}
