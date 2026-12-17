# nixlab promote <worker>... [--yes] [--dry-run]: turn workers into masters
# (docs: Configuration, High availability). A k3s agent can't become a
# server in place, so: master = true on each in vars.nix (its "worker" tag
# becomes "master"), clusterInit = true on the master the cluster grew from
# (else a worker sorting before it would found a second cluster), committed
# and pushed (the nodes build from your repository); the masters upgrade
# first (etcd's ports open between several); then each worker in turn is
# drained, deleted from the cluster, upgraded (nixlab upgrade <node>: it
# rejoins as a server) and waited for until it's a Ready control-plane
# node; with Longhorn, its pods are restarted (their driver was registered
# to the deleted node) and its volumes are healthy before the next.
# Refused: an even number of masters (etcd: promote two at once), a node
# that's no worker, a lab without Kubernetes. Run again after a stop, it
# goes on: a node already master = true in vars.nix but not yet in the
# control plane is taken from where it is.
{
  pkgs,
  lib,
  nixlab,
  vars,
  mkTool,
  sshHelpers,
  wakeHelpers,
  saveHelpers,
  varsPath,
  upgradeTool,
  ...
}:

let
  d = vars._nixlab.derived;
  withKubernetes = vars.kubernetes.enable;
  longhorn = withKubernetes && d.layers.longhorn;
  masters = nixlab.nodes.masters vars;
  primary = nixlab.nodes.primaryMaster vars;
  primaryKey =
    if primary == null then
      ""
    else
      lib.findFirst (k: vars.nodes.${k}.hostname == primary.hostname) "" (lib.attrNames vars.nodes);
  hasClusterInit = lib.any (n: n.clusterInit or false) masters;
  info = _: n: {
    inherit (n) hostname master;
    address = nixlab.nodes.sshAddress n;
  };
  ops = import ./node-ops.nix;
in
mkTool {
  name = "promote";
  runtimeInputs = with pkgs; [
    coreutils
    gnugrep
    gnused
    gawk
    git
    jq
    nix
    openssh
  ];
  text = ''
    usage() { echo "usage: nixlab promote <worker>... [--yes] [--dry-run]" >&2; exit 2; }
    targets=() yes=0 dry=0
    for a in "$@"; do
      case "$a" in
        --yes) yes=1 ;;
        --dry-run) dry=1 ;;
        -*) usage ;;
        *) targets+=("$a") ;;
      esac
    done
    [[ ''${#targets[@]} -gt 0 ]] || usage
    die() { echo "$*" >&2; exit 1; }
    ${lib.optionalString (!withKubernetes) ''
      die "Without Kubernetes there's no control plane to join: master = true only says which node runs the core services by default (gateway.node, pihole.node, vpn.node, monitoring.node say it per service)."
    ''}
    ${sshHelpers}
    ${wakeHelpers}
    ${ops.shell}
    upgrade=''${NIXLAB_UPGRADE:-${upgradeTool}/bin/nixlab-upgrade}

    file=${varsPath}
    nodes=${lib.escapeShellArg (builtins.toJSON (lib.mapAttrs info vars.nodes))}

    # --- which nodes, and whether they may ---------------------------------
    keys=() hosts=() addrs=() fresh=()
    for t in "''${targets[@]}"; do
      key=$(jq -r --arg n "$t" 'to_entries | map(select(.key == $n or .value.hostname == $n)) | first | .key // empty' <<<"$nodes")
      [[ -n "$key" ]] || die "$t isn't a node in $file: name one of $(jq -r 'keys | join(", ")' <<<"$nodes")."
      for k in "''${keys[@]}"; do [[ $k != "$key" ]] || continue 2; done
      keys+=("$key")
      hosts+=("$(jq -r --arg k "$key" '.[$k].hostname' <<<"$nodes")")
      addrs+=("$(jq -r --arg k "$key" '.[$k].address' <<<"$nodes")")
      # Already master = true (an earlier run that stopped): only the rest.
      if [[ $(jq -r --arg k "$key" '.[$k].master' <<<"$nodes") == true ]]; then fresh+=(0); else fresh+=(1); fi
    done
    names="''${hosts[*]}"
    new=0; for f in "''${fresh[@]}"; do new=$((new + f)); done
    total=$((${toString (lib.length masters)} + new))
    if [[ $((total % 2)) == 0 ]]; then
      die "That makes $total masters. The cluster's database (etcd, on every master) needs a majority of its masters up, so $total masters survive no more failures than $((total - 1)): nixlab refuses an even number. Promote two workers at once (nixlab promote <a> <b>)."
    fi
    # The masters that are masters already (not these, from an earlier run).
    old_masters=() old_addrs=()
    while read -r m a; do
      for h in "''${hosts[@]}"; do [[ $h != "$m" ]] || continue 2; done
      old_masters+=("$m"); old_addrs+=("$a")
    done <<'MASTERS'
    ${lib.concatMapStringsSep "\n" (n: "${n.hostname} ${nixlab.nodes.sshAddress n}") masters}
    MASTERS
    [[ ''${#old_masters[@]} -gt 0 ]] || die "$file has no other master: the cluster has none to join."
    ranges=()
    for i in "''${!keys[@]}"; do
      [[ ''${fresh[$i]} == 1 ]] || { ranges+=(""); continue; }
      range=$(entry_range "$file" "''${keys[$i]}")
      [[ -n "$range" ]] || die "Can't find ''${keys[$i]}'s entry in $file's nodes = { ... }: set master = true on it by hand, push, then run this again."
      ranges+=("$range")
    done
    primary=${lib.escapeShellArg primaryKey}
    set_init=${if hasClusterInit then "0" else "1"}

    # --- the plan --------------------------------------------------------------
    steps=()
    [[ $new == 0 ]] || steps+=("in $file: master = true on $names$([[ $set_init == 1 ]] && echo ", clusterInit = true on $primary (the master the cluster grew from)"); commit and push it")
    steps+=("upgrade the masters (''${old_masters[*]}), one at a time")
    for h in "''${hosts[@]}"; do
      steps+=("$h: drain it, delete it from the cluster, upgrade it (it rejoins as a master) and wait until it's a Ready control-plane node${lib.optionalString longhorn ", its Longhorn volumes healthy"}")
    done
    if [[ $dry == 1 ]]; then
      echo "Dry run: nothing changes. Would:"
      printf '  - %s\n' "''${steps[@]}"
      exit 0
    fi
    if [[ $yes == 0 ]]; then
      [[ -t 0 ]] || die "Add --yes to go ahead (or --dry-run to see the steps)."
      echo "This makes $names master(s):"
      printf '  - %s\n' "''${steps[@]}"
      read -r -p "Go ahead? [y/N] " ok
      [[ "$ok" == [yY]* ]] || die "Stopped: nothing changed."
    fi

    # --- vars.nix, committed and pushed ---------------------------------------
    if [[ $new -gt 0 ]]; then
      echo "==> $file: master = true on $names"
      ${saveHelpers}
      save_check "$file"
      # On a copy, checked before it replaces vars.nix.
      cp "$file" "$file.new"
      for i in "''${!keys[@]}"; do
        [[ ''${fresh[$i]} == 1 ]] || continue
        read -r from to <<<"''${ranges[$i]}"
        # (Already so: an earlier run, with a tool built before it.)
        if sed -n "''${from},''${to}p" "$file.new" | grep -qE 'master[[:space:]]*=[[:space:]]*true'; then continue; fi
        if sed -n "''${from},''${to}p" "$file.new" | grep -qE 'master[[:space:]]*=[[:space:]]*false'; then
          sed -i -E "''${from},''${to}s/master([[:space:]]*)=([[:space:]]*)false/master\1=\2true/" "$file.new"
        else
          sed -i -E "''${from}s/=[[:space:]]*\{/= { master = true;/" "$file.new"
        fi
        sed -i -E "''${from},''${to}s/\"worker\"/\"master\"/" "$file.new"
      done
      if [[ $set_init == 1 ]]; then
        range=$(entry_range "$file.new" "$primary")
        read -r from to <<<"$range"
        [[ -z "$from" ]] || sed -n "''${from},''${to}p" "$file.new" | grep -q clusterInit || sed -i -E "''${from}s/=[[:space:]]*\{/= { clusterInit = true;/" "$file.new"
      fi
      check='let n = (import ./'"$file.new"').nodes; in '
      for k in "''${keys[@]}"; do check+="n.\"$k\".master == true && "; done
      [[ $set_init == 0 ]] || check+="(n.\"$primary\".clusterInit or false) == true && "
      if [[ "$(nix-instantiate --eval -E "''${check}true" 2>/dev/null)" != true ]]; then
        rm -f "$file.new"
        die "Couldn't make that change to $file safely: set master = true on $names$([[ $set_init == 1 ]] && echo " and clusterInit = true on $primary") by hand, push, then run this again."
      fi
      mv "$file.new" "$file"
      save "nodes: promote $names to master" "$file" || exit 1
    fi
    # The nodes build main of your repository: it must have this.
    if ! git branch -r --contains HEAD 2>/dev/null | grep -qE '/main$'; then
      die "The nodes build main of your repository, which doesn't have this yet: push it to main (git push), then run nixlab promote $names again; it goes on from there."
    fi

    # --- the cluster ----------------------------------------------------------
    awake "''${old_addrs[@]}" "''${addrs[@]}" || true
    master=""
    for m in "''${old_addrs[@]}"; do if on "$m" true 2>/dev/null; then master=$m; break; fi; done
    [[ -n "$master" ]] || die "No master answered over SSH (''${old_addrs[*]}): can't reach the cluster."
    for m in "''${old_masters[@]}"; do
      echo "==> Upgrading the master $m"
      "$upgrade" "$m" || die "Upgrading $m failed (see above): stopping here. Run nixlab promote $names again once it's fixed."
    done
    for i in "''${!keys[@]}"; do
      h=''${hosts[$i]}
      role=$(kube "$master" "get node $h --ignore-not-found -o jsonpath='{.metadata.labels.node-role\.kubernetes\.io/control-plane}'") \
        || die "Couldn't ask the cluster (on $master) about $h."
      if [[ "$role" == true ]]; then echo "==> $h is in the control plane already"; continue; fi
      if [[ -n "$(node_ready "$master" "$h")" ]]; then
        echo "==> Draining $h"
        kube "$master" "drain $h --ignore-daemonsets --delete-emptydir-data --timeout=600s" \
          || die "Couldn't drain $h (a PodDisruptionBudget, or a pod that won't stop: see above). It stays cordoned; fix that and run this again."
        echo "==> Deleting $h from the cluster (it joins again as a master)"
        kube "$master" "delete node $h" >/dev/null || die "Couldn't delete the node $h."
      fi
      echo "==> Upgrading $h"
      "$upgrade" "$h" || die "Upgrading $h failed (see above): run nixlab promote $names again once it's fixed."
      echo "==> Waiting for $h in the control plane"
      deadline=$((SECONDS + 600))
      until [[ "$(node_ready "$master" "$h" 2>/dev/null)" == True && "$(kube "$master" "get node $h -o jsonpath='{.metadata.labels.node-role\.kubernetes\.io/control-plane}'" 2>/dev/null)" == true ]]; do
        ((SECONDS < deadline)) || die "$h isn't a Ready control-plane node after 10 minutes: journalctl -u k3s on it says why (nixlab logs $h k3s)."
        sleep "$poll"
      done
      ${lib.optionalString longhorn ''
        echo "==> Restarting Longhorn on $h"
        kube "$master" "-n longhorn-system delete pod --field-selector spec.nodeName=$h --wait=false" >/dev/null \
          || echo "    couldn't restart Longhorn's pods on $h: kubectl -n longhorn-system delete pod --field-selector spec.nodeName=$h" >&2
        echo "==> Waiting for Longhorn's volumes to be healthy"
        longhorn_wait_healthy "$master" || die "Stopping before the next node; run this again once they are (nixlab status)."
      ''}
      echo "    $h is a master."
    done
    echo "Done: $names $([[ ''${#keys[@]} == 1 ]] && echo is || echo are) master(s): $total masters."
  '';
}
