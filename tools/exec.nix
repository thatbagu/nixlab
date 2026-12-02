# nixlab exec [--dry-run] <app> [command...]: a shell in any app, or one
# command in it (its exit status, stdin and stdout passed through: it pipes).
# Where the app runs, from the render (lib/build/apps-data.nix):
# - on Kubernetes: kubectl exec on the first master that answers (as nixlab
#   status reaches it: tools/cluster.nix), into the app's Deployment or
#   StatefulSet (the first running pod) and its main container (named like
#   the app, as webApp names it; else the first: not a sidecar or an init
#   container);
# - natively, a Podman container: podman exec on its node;
# - natively, a NixOS module: on its node, inside its running service:
#   nsenter into the unit's main process, as its user (DynamicUser too),
#   in its mounts (a DynamicUser's /var/lib/private, PrivateTmp, ...),
#   with its environment as the process has it (EnvironmentFile and the
#   app's secretEnv included), the node's commands on PATH after its own.
#   systemd-run -p User= or sudo -u gets none of that: a DynamicUser's state
#   is out of reach outside its namespace, and its secrets aren't loaded.
#   (A module whose unit isn't known: as root on the node.)
# No command: bash if the app has it (NixOS images and nodes do), else sh.
# -t (a terminal) only when stdin is one; else stdin goes through (-i).
{
  pkgs,
  lib,
  nixlab,
  vars,
  mkTool,
  appsData ? null,
  sshHelpers,
  ...
}:

let
  cluster = import ./cluster.nix {
    inherit
      lib
      nixlab
      vars
      sshHelpers
      ;
  };
  # Inside a NixOS-module app's running service, on its node (run as root:
  # $1 its unit, $2 the app, $3 the node, then the command): its main
  # process's namespaces, user and group, working directory and environment,
  # with the node's commands on PATH after the service's own (Nextcloud's:
  # PHP-FPM's, as root, where nextcloud-occ becomes its user). A module whose
  # unit nixlab can't name (none named like the app, declared by its catalog
  # entry, native.unit, or with its state): as root on the node. (No single
  # quotes: it's passed in them.)
  enterService = ''
    unit=$1 app=$2 node=$3; shift 3
    if [ "$(systemctl show -p LoadState --value "$unit")" = not-found ]; then
      echo "($app has no unit $unit on $node: as root there)" >&2
      exec env "PATH=/run/wrappers/bin:/run/current-system/sw/bin:$PATH" "$@"
    fi
    pid=$(systemctl show -p MainPID --value "$unit")
    if [ "''${pid:-0}" = 0 ]; then echo "$app is not running on $node ($unit): nixlab status shows how it is, or systemctl status $unit there." >&2; exit 125; fi
    mapfile -d "" env </proc/"$pid"/environ
    path=; for e in "''${env[@]}"; do case $e in PATH=*) path=''${e#PATH=}: ;; esac; done
    exec nsenter -t "$pid" -a -r -w -S follow -G follow /run/current-system/sw/bin/env -i "''${env[@]}" "PATH=''${path}/run/wrappers/bin:/run/current-system/sw/bin" ''${TERM:+"TERM=$TERM"} "$@"
  '';
in
assert !lib.hasInfix "'" enterService;
mkTool {
  name = "exec";
  runtimeInputs = with pkgs; [
    jq
    openssh
    coreutils
  ];
  text = ''
    usage() { echo "usage: nixlab exec [--dry-run] <app> [command...]" >&2; exit 2; }
    dry=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -n|--dry-run) dry=1; shift ;;
        --) shift; break ;;
        -*) usage ;;
        *) break ;;
      esac
    done
    app=''${1:-}; [[ -n "$app" ]] || usage
    shift
    [[ ''${1:-} != -- ]] || shift
    ${cluster.shell}

    data=''${NIXLAB_APPS_DATA:-${
      if appsData == null then "" else pkgs.writeText "nixlab-apps.json" (builtins.toJSON appsData)
    }}
    [[ -n "$data" ]] || { echo "exec needs your lab's render (run it from your homelab repo)." >&2; exit 1; }

    # The command, quoted for the remote shell; none: a shell.
    if [[ $# -eq 0 ]]; then
      set -- sh -c 'command -v bash >/dev/null 2>&1 && exec bash || exec sh'
    fi
    cmd=$(printf '%q ' "$@"); cmd=''${cmd% }
    tty=0; [[ -t 0 ]] && tty=1
    # Runs the remote command over SSH (or, --dry-run, says it would).
    run() {
      local host=$1 remote=$2 status=0
      if [[ $dry == 1 ]]; then
        echo "would run, over SSH as $user@$host$([[ $tty == 1 ]] && echo " (with a terminal)"):"
        echo "  $remote"
        exit 0
      fi
      if [[ $tty == 1 ]]; then $SSH "''${ssh_opts[@]}" -t "$user@$host" "$remote" || status=$?
      else $SSH "''${ssh_opts[@]}" "$user@$host" "$remote" || status=$?; fi
      [[ $status != 255 ]] || echo "Couldn't reach $host over SSH (or the command exited 255)." >&2
      exit "$status"
    }

    native=$(jq -c --arg a "$app" '.native[$a] // empty' "$data")
    workload=$(jq -c --arg a "$app" '(.workloads // {})[$a] // empty' "$data")
    if [[ -z "$native" && -z "$workload" ]]; then
      echo "No app named \"$app\" in your lab. Its apps:" >&2
      jq -r '[(.native | keys[]), ((.workloads // {}) | keys[])] | unique | .[] | "  " + .' "$data" >&2
      exit 2
    fi
    notRunning="nixlab status shows how it is"
    flags=-i; [[ $tty == 0 ]] || flags=-it

    if [[ -n "$native" ]]; then
      node=$(jq -r '.node' <<<"$native"); host=$(node_address "$node")
      name=$(jq -r '.name' <<<"$native")
      unit=$(jq -r '.unit // (if .module then .name else "podman-\(.name)" end + ".service")' <<<"$native")
      if jq -e '.module' <<<"$native" >/dev/null; then
        # As root (nsenter needs it), with the unit, the app and the node as
        # $1..$3, then the command.
        # shellcheck disable=SC2016 # it expands there
        enter=${lib.escapeShellArg enterService}
        run "$host" "sudo bash -c '$enter' bash $(printf '%q ' "$unit" "$app" "$node")$cmd"
      else
        run "$host" "if [ \"\$(sudo podman inspect -f '{{.State.Running}}' $name 2>/dev/null)\" != true ]; then echo \"$app isn't running on $node ($unit): $notRunning, or systemctl status $unit there.\" >&2; exit 125; fi; exec sudo podman exec $flags $name $cmd"
      fi
    fi

    # On Kubernetes, from the first master that answers.
    ns=$(jq -r '.namespace' <<<"$workload"); kind=$(jq -r '.kind' <<<"$workload")
    name=$(jq -r '.name' <<<"$workload"); container=$(jq -r '.container // empty' <<<"$workload")
    k="kubectl -n $ns"
    remote="export KUBECONFIG=${cluster.kubeconfig}; pods=\$($k get $kind/$name -o 'jsonpath={.status.replicas}') || exit 125; if [ \"\''${pods:-0}\" = 0 ]; then echo \"$app has no pods running ($ns, $kind/$name): $notRunning.\" >&2; exit 125; fi; exec $k exec $flags $kind/$name''${container:+ -c $container} -- $cmd"
    [[ ''${#masters[@]} -gt 0 ]] || { echo "$app runs on Kubernetes, and vars.nix has no master." >&2; exit 1; }
    if [[ $dry == 1 ]]; then
      master=''${masters[0]}
    else
      master=$(first_master) || { echo "No master answered over SSH (''${masters[*]}): can't reach the cluster." >&2; exit 1; }
    fi
    run "$master" "$remote"
  '';
}
