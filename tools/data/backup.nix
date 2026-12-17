# nixlab backup [--dry-run] <app> | --all: back an app up now, wherever it
# runs, from your machine (per-app backups: backups.apps.enable). On
# Kubernetes, each of its volumes (nixlab-backup-now on the first master that
# answers); natively, its backup unit on its node (the app stops while it's
# copied). Waits until done, and fails if a backup did.
{
  pkgs,
  vars,
  mkTool,
  appsData ? null,
  # Reaching the nodes and the cluster (tools/nodes/cluster.nix, built once
  # by tools/default.nix: shared with ca, restore, logs and status).
  cluster,
  ...
}:

mkTool {
  name = "backup";
  runtimeInputs = with pkgs; [
    jq
    openssh
    coreutils
  ];
  text = ''
    usage() { echo "usage: nixlab backup [--dry-run] <app> | --all" >&2; exit 2; }
    dry=0 all=0 app=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -n|--dry-run) dry=1; shift ;;
        --all) all=1; shift ;;
        -*) usage ;;
        *) [[ -z "$app" ]] || usage; app=$1; shift ;;
      esac
    done
    [[ $all == 1 || -n "$app" ]] || usage
    [[ $all == 0 || -z "$app" ]] || usage
    ${cluster.shell}
    data=''${NIXLAB_APPS_DATA:-${
      if appsData == null then "" else pkgs.writeText "nixlab-apps.json" (builtins.toJSON appsData)
    }}
    [[ -n "$data" ]] || { echo "backup needs your lab's render (run it from your homelab repo)." >&2; exit 1; }

    # Runs a command over SSH (or, --dry-run, says it would); its status.
    remote() {
      local host=$1 cmd=$2
      if [[ $dry == 1 ]]; then echo "would run, over SSH as $user@$host:"; echo "  $cmd"; return 0; fi
      on "$host" "$cmd"
    }
    master=""
    the_master() {
      [[ -z "$master" ]] || return 0
      [[ ''${#masters[@]} -gt 0 ]] || { echo "vars.nix has no master: set master = true on a node (nodes.<name>.master)." >&2; exit 1; }
      if [[ $dry == 1 ]]; then master=''${masters[0]}; return 0; fi
      master=$(first_master) || { echo "No master answered over SSH (''${masters[*]}): can't reach the cluster." >&2; exit 1; }
    }

    backup_app() {
      local a=$1 native k8s
      native=$(jq -c --arg a "$a" '.native[$a] // empty' "$data")
      k8s=$(jq -c --arg a "$a" '.kubernetes[$a] // empty' "$data")
      if [[ -n "$native" ]]; then
        local node name
        node=$(jq -r '.node' <<<"$native"); name=$(jq -r '.name' <<<"$native")
        echo "backing up $a on $node ..."
        remote "$(node_address "$node")" "if ! systemctl cat nixlab-backup-$name.service >/dev/null 2>&1; then echo \"$a has no backups on $node (per-app backups: backups.apps.enable, and state to back up).\" >&2; exit 3; fi; sudo systemctl start nixlab-backup-$name.service"
      elif [[ -n "$k8s" ]]; then
        local ns claims
        ns=$(jq -r '.namespace' <<<"$k8s"); claims=$(jq -r '[.volumes[].claim] | join(" ")' <<<"$k8s")
        the_master
        echo "backing up $a ($claims) ..."
        remote "$master" "for c in $claims; do sudo nixlab-backup-now $ns/\$c || exit; done"
      else
        echo "$a has no data to back up." >&2
        return 3
      fi
    }

    if [[ $all == 1 ]]; then
      failed=()
      while read -r a; do
        [[ -n "$a" ]] || continue
        backup_app "$a" || failed+=("$a")
      done < <(jq -r '[(.native | keys[]), (.kubernetes | keys[])] | unique | .[]' "$data")
      [[ ''${#failed[@]} == 0 ]] || { echo "Not backed up: ''${failed[*]}" >&2; exit 1; }
      exit 0
    fi
    if [[ -z "$(jq -r --arg a "$app" '(.native[$a] // .kubernetes[$a] // .workloads[$a]) // empty | "x"' "$data")" ]]; then
      echo "No app named \"$app\" in your lab. Its apps with data:" >&2
      jq -r '[(.native | keys[]), (.kubernetes | keys[])] | unique | .[] | "  " + .' "$data" >&2
      exit 2
    fi
    backup_app "$app"
  '';
}
