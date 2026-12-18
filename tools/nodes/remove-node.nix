# nixlab remove-node <node>... [--poweroff] [--yes] [--dry-run] [--no-commit]:
# take machines out of the lab, the counterpart of add-node. With
# Kubernetes, from another master: each node is cordoned; with Longhorn its
# replicas are moved to the other nodes first (a node that's down: only
# when every volume keeps a healthy replica elsewhere); it's drained
# (evictions, which respect PodDisruptionBudgets), Longhorn's volumes are
# healthy again, and it's deleted from the cluster (its k3s stopped, so it
# doesn't register again). Masters go one at a time, each while the
# others are up (etcd needs a majority of its current members): it must
# have left etcd (its member list one shorter; etcdctl member remove when
# deleting the node didn't do it) and the API be healthy before the next;
# only the end state needs an odd number of masters. Then its entry leaves vars.nix and its hardware
# config hosts/<hostname>/, committed and pushed (--no-commit: not), and
# --poweroff powers it off. Refused before anything changes: the last
# master, a master that would leave an even number of them (etcd), a node
# your settings still point at, a node running apps natively or (without
# Kubernetes) a core service. Asks you to type the node's name (--yes:
# doesn't).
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
  hostsDir,
  appsData ? null,
  ...
}:

let
  d = vars._nixlab.derived;
  withKubernetes = vars.kubernetes.enable;
  longhorn = withKubernetes && d.layers.longhorn;
  info = _: n: {
    inherit (n) hostname master;
    address = nixlab.nodes.sshAddress n;
  };
  masterCount = lib.length (nixlab.nodes.masters vars);
  # Without Kubernetes, the core services each run on a node (by default the
  # first master): hostname -> what runs there.
  coreNames = {
    gateway = "the gateway (Caddy, the status page)";
    # The lab's DNS server, whichever it is (core/dns title).
    pihole = nixlab.interfaces.modules.core-dns.providers.${d.dnsProvider}.title;
    vpn = "the VPN";
    monitoring = "monitoring";
  };
  coreOn = lib.mapAttrs' (s: label: lib.nameValuePair label (d.core.${s}.node or null)) coreNames;
  ops = import ./node-ops.nix;
in
mkTool {
  name = "remove-node";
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
        usage() { echo "usage: nixlab remove-node <node>... [--poweroff] [--yes] [--dry-run] [--no-commit]" >&2; exit 2; }
        targets=() poweroff=0 yes=0 dry=0 no_commit=0
        for a in "$@"; do
          case "$a" in
            --poweroff) poweroff=1 ;;
            --yes) yes=1 ;;
            --dry-run) dry=1 ;;
            --no-commit) no_commit=1 ;;
            -*) usage ;;
            *) targets+=("$a") ;;
          esac
        done
        [[ ''${#targets[@]} -gt 0 ]] || usage
        ${sshHelpers}
        ${wakeHelpers}
        ${ops.shell}
        die() { echo "$*" >&2; exit 1; }

        file=${varsPath}
        nodes=${lib.escapeShellArg (builtins.toJSON (lib.mapAttrs info vars.nodes))}
        core=${lib.escapeShellArg (builtins.toJSON coreOn)}
        data=''${NIXLAB_APPS_DATA:-${
          if appsData == null then "" else pkgs.writeText "nixlab-apps.json" (builtins.toJSON appsData)
        }}

        # --- what to remove, and whether it may go ------------------------------
        keys=() hosts=() addrs=() roles=()
        gone_masters=0
        for t in "''${targets[@]}"; do
          key=$(jq -r --arg n "$t" 'to_entries | map(select(.key == $n or .value.hostname == $n)) | first | .key // empty' <<<"$nodes")
          [[ -n "$key" ]] || die "$t isn't a node in $file: name one of $(jq -r 'keys | join(", ")' <<<"$nodes")."
          for k in "''${keys[@]}"; do [[ $k != "$key" ]] || continue 2; done
          keys+=("$key")
          hosts+=("$(jq -r --arg k "$key" '.[$k].hostname' <<<"$nodes")")
          addrs+=("$(jq -r --arg k "$key" '.[$k].address' <<<"$nodes")")
          if [[ $(jq -r --arg k "$key" '.[$k].master' <<<"$nodes") == true ]]; then
            roles+=(master); gone_masters=$((gone_masters + 1))
          else
            roles+=(worker)
          fi
        done
        names="''${hosts[*]}"
        left=$((${toString masterCount} - gone_masters))
        if [[ $gone_masters -gt 0 && $left == 0 ]]; then
          die "That removes the last master: the cluster (its control plane and database) lives on the masters. To start it again on a fresh install: nixlab reinstall <node> --new-cluster; to move it to another machine: nixlab replace-node <old> <new> root@<IP>."
        fi
        if [[ $gone_masters -gt 0 && $((left % 2)) == 0 ]]; then
          die "That leaves $left masters. The cluster's database (etcd, on every master) needs a majority of its masters up, so $left masters survive no more failures than $((left - 1)): nixlab refuses an even number. Remove two masters (nixlab remove-node <a> <b>: one after the other, each checked out of etcd before the next), or put another machine in this one's place (nixlab replace-node <old> <new> root@<IP>)."
        fi

        # Each entry's lines in vars.nix, and the settings that still name it.
        ranges=()
        for i in "''${!keys[@]}"; do
          range=$(entry_range "$file" "''${keys[$i]}")
          [[ -n "$range" ]] || die "Can't find ''${keys[$i]}'s entry in $file's nodes = { ... }: remove it by hand (and ${hostsDir}/''${hosts[$i]}/), then commit and push."
          ranges+=("$range")
        done
        refs=""
        for i in "''${!keys[@]}"; do
          refs+=$(awk -v k="''${keys[$i]}" -v h="''${hosts[$i]}" -v skip="''${ranges[*]}" '
            BEGIN { n = split(skip, s, " ") }
            { for (x = 1; x < n; x += 2) if (NR >= s[x] && NR <= s[x + 1]) next }
            { line = $0; sub(/#.*/, "", line) }
            index(line, "\"" k "\"") || index(line, "\"" h "\"") { printf "  %s:%d: %s\n", FILENAME, NR, $0 }
          ' "$file")
        done
        [[ -z "$refs" ]] || die "These settings still name $names: point them at another node (or remove them) first, then run this again.
    $(sort -u <<<"$refs")"
        # What runs on it natively: its data is on that machine.
        for i in "''${!keys[@]}"; do
          k=''${keys[$i]} h=''${hosts[$i]}
          services=$(jq -r --arg h "$h" '[to_entries[] | select(.value == $h) | .key] | join(", ")' <<<"$core")
          [[ -z "$services" ]] || die "$h runs $services (by default on the first master, or as its .node says). Set gateway.node, pihole.node, vpn.node or monitoring.node to another node, push, and run this again once they run there (their data doesn't move by itself)."
          if [[ -n "$data" ]]; then
            apps=$(jq -r --arg k "$k" --arg h "$h" '.native // {} | to_entries[] | select(.value.node == $k or .value.node == $h) | .key' "$data")
            [[ -z "$apps" ]] || die "$h runs these apps natively, with their data: $(paste -sd' ' <<<"$apps"). Move them first (apps.<name>.node, or runtime = \"kubernetes\") and push, or turn them off."
          fi
        done

        # --- the plan ------------------------------------------------------------
        steps=()
        for i in "''${!keys[@]}"; do
          h=''${hosts[$i]}
          ${lib.optionalString withKubernetes ''
            steps+=("cordon $h${lib.optionalString longhorn ", move its Longhorn replicas to the other nodes"}, drain it${lib.optionalString longhorn " and wait for Longhorn's volumes to be healthy"}")
            steps+=("stop k3s on $h and delete it from the cluster (''${roles[$i]})")
          ''}
          steps+=("remove ''${keys[$i]} from $file and ${hostsDir}/$h/")
        done
        [[ $no_commit == 1 ]] || steps+=("commit and push that")
        [[ $poweroff == 0 ]] || steps+=("power off $names")
        if [[ $dry == 1 ]]; then
          echo "Dry run: nothing changes. Would:"
          printf '  - %s\n' "''${steps[@]}"
          exit 0
        fi
        if [[ $yes == 0 ]]; then
          [[ -t 0 ]] || die "Add --yes to go ahead (or --dry-run to see the steps)."
          echo "This takes $names out of your lab:"
          printf '  - %s\n' "''${steps[@]}"
          read -r -p "Type \"$names\" to go ahead: " ok
          [[ "$ok" == "$names" ]] || die "Stopped: nothing changed."
        fi

        ${lib.optionalString withKubernetes ''
          # --- the cluster ---------------------------------------------------------
          # From a master that stays (the first that answers, woken if need be).
          others=()
          all_masters=(${
            lib.concatMapStringsSep " " (n: lib.escapeShellArg (nixlab.nodes.sshAddress n)) (
              nixlab.nodes.masters vars
            )
          })
          for m in "''${all_masters[@]}"; do
            for a in "''${addrs[@]}"; do [[ $a != "$m" ]] || continue 2; done
            others+=("$m")
          done
          awake "''${others[@]}" "''${addrs[@]}" || true
          master=""
          for m in "''${others[@]}"; do if on "$m" true 2>/dev/null; then master=$m; break; fi; done
          [[ -n "$master" ]] || die "No other master answered over SSH (''${others[*]}): can't reach the cluster. Nothing changed."
          for i in "''${!keys[@]}"; do
            h=''${hosts[$i]} addr=''${addrs[$i]}
            ready=$(node_ready "$master" "$h") || die "Couldn't ask the cluster (on $master) about $h. Nothing more changed."
            reachable=0; if on "$addr" true 2>/dev/null; then reachable=1; fi
            if [[ -z "$ready" ]]; then
              echo "==> $h isn't in the cluster (gone already): nothing to drain"
            else
              echo "==> Cordoning $h"
              kube "$master" "cordon $h" >/dev/null || die "Couldn't cordon $h. Nothing more changed."
              ${lib.optionalString longhorn ''
                if [[ "$ready" == True ]]; then
                  echo "==> Moving its Longhorn replicas to the other nodes"
                  kube "$master" "-n longhorn-system patch nodes.longhorn.io $h --type merge -p '{\"spec\":{\"allowScheduling\":false,\"evictionRequested\":true}}'" >/dev/null 2>&1 \
                    || echo "    (Longhorn doesn't know $h: nothing to move)"
                  deadline=$((SECONDS + longhorn_timeout))
                  while n=$(longhorn_on "$master" "$h") && [[ "$n" != 0 ]]; do
                    ((SECONDS < deadline)) || die "$n Longhorn replica(s) still on $h after ''${longhorn_timeout}s: it stays cordoned, nothing else changed. Run this again to go on (kubectl uncordon $h gives up)."
                    echo "    $n replica(s) left on $h"
                    sleep "$poll"
                  done
                else
                  # Down: its replicas can't be copied, only rebuilt from others.
                  unsafe=$(longhorn_unsafe "$master" "$h") || die "Couldn't ask Longhorn about $h's replicas. It stays cordoned."
                  [[ -z "$unsafe" ]] || die "$h is down, and these volumes have no healthy replica anywhere else: $(paste -sd' ' <<<"$unsafe"). Bring $h back (nixlab wake, or power it on) and run this again, or restore them from a backup (nixlab restore). It stays cordoned."
                fi
              ''}
              echo "==> Draining $h"
              if ! kube "$master" "drain $h --ignore-daemonsets --delete-emptydir-data --timeout=600s"; then
                [[ "$ready" != True ]] || die "Couldn't drain $h (a PodDisruptionBudget, or a pod that won't stop: see above). It stays cordoned; fix that and run this again (kubectl uncordon $h gives up)."
                echo "    $h is down: its pods start elsewhere once it's deleted"
              fi
              ${lib.optionalString longhorn ''
                echo "==> Waiting for Longhorn's volumes to be healthy"
                longhorn_wait_healthy "$master" || die "It stays cordoned and drained; run this again once they are (nixlab status)."
              ''}
            fi
            # A worker stops first, or its kubelet registers it again. A master
            # leaves etcd while every other member is still up (etcd needs a
            # majority of its current members), checked, then stops; the API
            # is healthy again before the next one.
            stop() {
              if [[ $reachable == 1 ]]; then
                on "$addr" "sudo systemctl mask --runtime --now k3s.service" >/dev/null 2>&1 \
                  || echo "    couldn't stop k3s on $h: it may register again until it's off" >&2
              fi
            }
            member="" before=0
            if [[ ''${roles[$i]} == master ]]; then
              members=$(etcd_members "$master") || die "Couldn't list etcd's members on $master (etcdctl): stopping before $h leaves the cluster. It stays cordoned."
              before=$(grep -c . <<<"$members" || true)
              member=$(etcd_member_of "$h" <<<"$members")
              [[ -n "$member" ]] || echo "    etcd has no member for $h (gone already)"
            else
              stop
            fi
            echo "==> Deleting $h from the cluster"
            kube "$master" "delete node $h --ignore-not-found" >/dev/null || die "Couldn't delete the node $h (kubectl delete node $h on a master). Nothing more changed."
            if [[ -n "$member" ]]; then
              # k3s removes a deleted server's member by itself, usually:
              # checked, and done here when it didn't.
              deadline=$((SECONDS + ''${NIXLAB_ETCD_TIMEOUT:-60}))
              while members=$(etcd_members "$master") && grep -q "^$member," <<<"$members" && ((SECONDS < deadline)); do sleep "$poll"; done
              if grep -q "^$member," <<<"$members"; then
                echo "    etcd: kubectl delete node didn't remove $h's member ($member): removing it with etcdctl member remove"
                etcd_on "$master" "member remove $member" >/dev/null || die "Couldn't remove $h's etcd member ($member) on $master: etcdctl member remove $member there, with k3s' certificates (docs: Adding Nodes). Stopping."
                members=$(etcd_members "$master") || die "Couldn't list etcd's members on $master after removing $h's. Stopping."
              fi
              after=$(grep -c . <<<"$members" || true)
              if grep -q "^$member," <<<"$members" || [[ $after != $((before - 1)) ]]; then
                die "etcd still has $after member(s) (it had $before) after removing $h's: stopping here, before anything else changes (etcdctl member list on $master)."
              fi
              echo "    etcd: $h's member is gone ($before -> $after members)"
            fi
            if [[ ''${roles[$i]} == master ]]; then
              stop
              echo "==> Waiting for the cluster's API to be healthy"
              deadline=$((SECONDS + ''${NIXLAB_API_TIMEOUT:-300}))
              until [[ "$(kube "$master" "get --raw /readyz" 2>/dev/null)" == ok ]]; do
                ((SECONDS < deadline)) || die "The API on $master isn't healthy after $h left (kubectl get --raw /readyz): stopping here."
                sleep "$poll"
              done
            fi
            ${lib.optionalString longhorn ''
              kube "$master" "-n longhorn-system delete nodes.longhorn.io $h --ignore-not-found" >/dev/null 2>&1 \
                || echo "    Longhorn still lists $h: kubectl -n longhorn-system delete nodes.longhorn.io $h" >&2
            ''}
          done
        ''}

        # --- the repository --------------------------------------------------------
        echo "==> $file: removing ''${keys[*]}"
        ${saveHelpers}
        paths=("$file")
        for h in "''${hosts[@]}"; do paths+=("${hostsDir}/$h"); done
        save_check "''${paths[@]}"
        # Every entry, last first (the line numbers stay right), on a copy
        # checked before it replaces vars.nix.
        cp "$file" "$file.new"
        while read -r from to; do sed -i "''${from},''${to}d" "$file.new"; done < <(printf '%s\n' "''${ranges[@]}" | sort -rn)
        left_keys=$(nix-instantiate --eval --json -E "builtins.attrNames (import ./$file.new).nodes" 2>/dev/null || echo "")
        for k in "''${keys[@]}"; do
          if [[ -z "$left_keys" ]] || jq -e --arg k "$k" 'index($k)' <<<"$left_keys" >/dev/null; then
            rm -f "$file.new"
            die "Removing $k's lines from $file didn't leave a vars.nix that evaluates without it: remove it by hand, then commit and push."
          fi
        done
        mv "$file.new" "$file"
        for h in "''${hosts[@]}"; do rm -rf "${hostsDir}/$h"; done
        rc=0
        save "nodes: remove $names" "''${paths[@]}" || rc=$?

        if [[ ''${#keys[@]} == 1 ]]; then runs=runs it=it; else runs=run it=them; fi
        if [[ $poweroff == 1 ]]; then
          for i in "''${!keys[@]}"; do
            echo "==> Powering ''${hosts[$i]} off"
            on "''${addrs[$i]}" "sudo systemctl poweroff" >/dev/null 2>&1 || true
          done
        else
          echo "$names still $runs NixOS${lib.optionalString withKubernetes " (k3s stopped until the next boot)"}: power $it off or wipe $it (--poweroff does it)."
        fi
        echo "Done: $names removed. The other nodes forget $it (/etc/hosts) at their next upgrade (nixlab upgrade: now)."
        exit "$rc"
  '';
}
