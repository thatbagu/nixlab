# nixlab restore [--as-of <time>] [--db] [--yes] [--dry-run] <app>
#   | --all --as-of <time> [--yes]
# Restore an app's data from its per-app backups, wherever it runs, from your
# machine; its current data is replaced:
# - on Kubernetes, each of its volumes (nixlab-restore on the first master
#   that answers: the app stopped, its GitOps paused, then started again);
# - natively, each of its backed-up paths (nixlab-restore-app on its node).
# --as-of: the last backup before then (default: the latest).
# --db: back to its database dump (for apps whose catalog entry has one,
#   e.g. Nextcloud): with --as-of, its dumps restored to then first; its
#   restore runs at the next start, with the app's own steps after it.
#   --db <namespace>/<name>: a nixlab.database, from its newest dump.
# --storage-class <class> <app> | <namespace>/<claim>: move its volumes to
#   another storage class (after longhorn.enable changed), as they are now.
# --all --as-of: every app with per-app backups, as of one moment (after a
#   new cluster: its first backups are of empty volumes).
{
  pkgs,
  vars,
  mkTool,
  appsData ? null,
  # Reaching the nodes and the cluster (tools/nodes/cluster.nix, built once
  # by tools/default.nix: shared with ca, backup, logs and status).
  cluster,
  ...
}:

mkTool {
  name = "restore";
  runtimeInputs = with pkgs; [
    jq
    openssh
    coreutils
  ];
  text = ''
    usage() { echo "usage: nixlab restore [--as-of <time>] [--db] [--yes] [--dry-run] <app> | --storage-class <class> <app|namespace/claim> | --all --as-of <time> [--yes]" >&2; exit 2; }
    dry=0 all=0 db=0 yes=0 asOf="" class="" app=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -n|--dry-run) dry=1; shift ;;
        --all) all=1; shift ;;
        --db) db=1; shift ;;
        --yes) yes=1; shift ;;
        --as-of) asOf=''${2:-}; [[ -n "$asOf" ]] || usage; shift 2 ;;
        --storage-class) class=''${2:-}; [[ -n "$class" ]] || usage; shift 2 ;;
        -*) usage ;;
        *) [[ -z "$app" ]] || usage; app=$1; shift ;;
      esac
    done
    if [[ $all == 1 ]]; then
      [[ -z "$app" && $db == 0 ]] || usage
      [[ -n "$asOf" ]] || { echo "--all needs --as-of <time>: right after a new cluster, the latest backups are of its empty volumes." >&2; exit 2; }
    else
      [[ -n "$app" ]] || usage
    fi
    ${cluster.shell}
    data=''${NIXLAB_APPS_DATA:-${
      if appsData == null then "" else pkgs.writeText "nixlab-apps.json" (builtins.toJSON appsData)
    }}
    [[ -n "$data" ]] || { echo "restore needs your lab's render (run it from your homelab repo)." >&2; exit 1; }
    q() { printf '%q' "$1"; }
    asOfArg=""; [[ -z "$asOf" ]] || asOfArg=" --as-of $(q "$asOf")"
    if [[ -n "$asOf" ]]; then from="the last backup before $asOf"; else from="its latest backup"; fi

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
    confirm() {
      [[ $yes == 0 && $dry == 0 ]] || return 0
      local answer
      read -r -p "Type \"$1\" to continue: " answer
      [[ "$answer" == "$1" ]] || { echo "Cancelled."; exit 1; }
    }

    restore_app() {
      local a=$1 native k8s
      native=$(jq -c --arg a "$a" '.native[$a] // empty' "$data")
      k8s=$(jq -c --arg a "$a" '.kubernetes[$a] // empty' "$data")
      if [[ -n "$native" ]]; then
        local node name
        node=$(jq -r '.node' <<<"$native"); name=$(jq -r '.name' <<<"$native")
        remote "$(node_address "$node")" "sudo nixlab-restore-app $(q "$name")$asOfArg"
      elif [[ -n "$k8s" ]]; then
        local ns claims
        ns=$(jq -r '.namespace' <<<"$k8s"); claims=$(jq -r '[.volumes[].claim] | join(" ")' <<<"$k8s")
        the_master
        remote "$master" "for c in $claims; do sudo nixlab-restore $ns/\$c --yes$asOfArg || exit; done"
      else
        echo "$a has no data to restore." >&2
        return 3
      fi
    }

    if [[ $all == 1 ]]; then
      echo "Restoring every app with per-app backups from $from: their current data is replaced."
      confirm "all"
      failed=()
      if [[ "$(jq '.kubernetes | length' "$data")" != 0 ]]; then
        the_master
        remote "$master" "sudo nixlab-restore-all --yes$asOfArg" || failed+=("(Kubernetes apps)")
      fi
      while read -r a; do
        [[ -n "$a" ]] || continue
        restore_app "$a" || failed+=("$a")
      done < <(jq -r '.native | keys[]' "$data")
      [[ ''${#failed[@]} == 0 ]] || { echo "Not restored: ''${failed[*]}" >&2; exit 1; }
      exit 0
    fi

    # --storage-class <class>: move an app's volumes (or one volume,
    # <namespace>/<claim>) to another storage class, as they are now: on a
    # master, nixlab-restore backs each up with its apps stopped, recreates
    # it on the class and restores it. Never automatic: it recreates them.
    if [[ -n "$class" ]]; then
      [[ $db == 0 && $all == 0 && -z "$asOf" ]] || { echo "--storage-class moves the volumes as they are now: not with --as-of, --db or --all" >&2; exit 2; }
      if [[ "$app" == */* ]]; then
        targets=$app
      else
        if [[ -n "$(jq -r --arg a "$app" '.native[$a] // empty | "x"' "$data")" ]]; then
          echo "$app runs natively: its data isn't in a Kubernetes volume, so it has no storage class to change." >&2; exit 2
        fi
        k8s=$(jq -c --arg a "$app" '.kubernetes[$a] // empty' "$data")
        [[ -n "$k8s" ]] || { echo "No app with volumes named \"$app\" in your lab (or give the volume: <namespace>/<claim>)." >&2; exit 2; }
        ns=$(jq -r '.namespace' <<<"$k8s")
        targets=$(jq -r --arg n "$ns" '[.volumes[] | "\($n)/\(.claim)"] | join(" ")' <<<"$k8s")
      fi
      echo "Moving $targets to the storage class $class: each is backed up with its apps stopped, recreated on $class and restored."
      confirm "$app"
      the_master
      remote "$master" "for v in $targets; do sudo nixlab-restore \$v --storage-class $(q "$class") --yes || exit; done"
      exit
    fi
    # --db <namespace>/<name>: a nixlab.database, from its newest dump
    # (nixlab-restore-db on a master: the apps reading its Secret stopped
    # meanwhile).
    if [[ $db == 1 && "$app" == */* ]]; then
      [[ -z "$asOf" ]] || { echo "--as-of with a database: restore its dumps volume to then first (nixlab restore <app> --as-of ...), then this." >&2; exit 2; }
      echo "Replacing the database $app with its newest dump."
      confirm "$app"
      the_master
      remote "$master" "sudo nixlab-restore-db $(q "$app") --yes"
      exit
    fi
    if [[ -z "$(jq -r --arg a "$app" '(.native[$a] // .kubernetes[$a] // .workloads[$a]) // empty | "x"' "$data")" ]]; then
      echo "No app named \"$app\" in your lab. Its apps with data:" >&2
      jq -r '[(.native | keys[]), (.kubernetes | keys[])] | unique | .[] | "  " + .' "$data" >&2
      exit 2
    fi

    if [[ $db == 0 ]]; then
      echo "Restoring $app from $from: its current data is replaced (files newer than the backup go), and it's stopped meanwhile."
      confirm "$app"
      restore_app "$app"
      exit
    fi

    # --db: back to the app's database dump.
    spec=$(jq -c --arg a "$app" '(.catalog[$a].dbRestore) // empty' "$data")
    [[ -n "$spec" ]] || { echo "$app has no database dump to go back to (--db is for apps whose catalog entry dumps one, e.g. Nextcloud)." >&2; exit 2; }
    dumps=$(jq -r '.dumps' <<<"$spec"); request=$(jq -r '.request' <<<"$spec")
    echo "Replacing $app's database with its dump$([[ -n "$asOf" ]] && echo " as of $asOf"); it restarts."
    confirm "$app"
    native=$(jq -c --arg a "$app" '.native[$a] // empty' "$data")
    if [[ -n "$native" ]]; then
      node=$(jq -r '.node' <<<"$native"); name=$(jq -r '.name' <<<"$native"); host=$(node_address "$node")
      if [[ -n "$asOf" ]]; then remote "$host" "sudo nixlab-restore-app $(q "$name")$asOfArg --path $(q "$dumps")"; fi
      dir=$(jq -r --arg d "$dumps" '.nativeDirs[$d] // $d' <<<"$native")
      req="$dir''${request#"$dumps"}"
      stop=$(jq -r '.native.stop | join(" ")' <<<"$spec"); start=$(jq -r '.native.start | join(" ")' <<<"$spec")
      remote "$host" "sudo systemctl stop $stop && sudo touch $(q "$req") && sudo systemctl start $start"
      exit
    fi
    k8s=$(jq -c --arg a "$app" '.kubernetes[$a] // empty' "$data")
    w=$(jq -c --arg a "$app" '(.workloads // {})[$a] // empty' "$data")
    [[ -n "$k8s" && -n "$w" ]] || { echo "$app isn't running anywhere nixlab knows." >&2; exit 1; }
    ns=$(jq -r '.namespace' <<<"$k8s"); kind=$(jq -r '.kind' <<<"$w"); wname=$(jq -r '.name' <<<"$w")
    container=$(jq -r '.container // empty' <<<"$w")
    the_master
    if [[ -n "$asOf" ]]; then
      claim=$(jq -r --arg d "$dumps" '[.volumes[] | select(.path == $d) | .claim][0] // empty' <<<"$k8s")
      [[ -n "$claim" ]] || { echo "$app has no volume at $dumps." >&2; exit 1; }
      remote "$master" "sudo nixlab-restore $ns/$claim --yes$asOfArg"
    fi
    k="sudo kubectl --kubeconfig ${cluster.kubeconfig} -n $ns"
    # (/bin/sh with the system's PATH: a NixOS image's exec environment has
    # no PATH of its own.)
    remote "$master" "$k rollout status $kind/$wname --timeout 15m >/dev/null && $k exec $kind/$wname''${container:+ -c $container} -- /bin/sh -c 'PATH=/run/current-system/sw/bin:\$PATH; touch $(q "$request")' && $k rollout restart $kind/$wname && $k rollout status $kind/$wname --timeout 15m"
  '';
}
