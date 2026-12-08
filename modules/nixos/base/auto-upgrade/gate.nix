# The nightly upgrade on a Kubernetes node, one node at a time for real
# (not only by the clock): the scripts behind nixos-upgrade.service.
#
# Every node records its upgrade on its own Node object, in the annotation
# nixlab.dev/upgrade = "<state> <commit> <started>" (state: waiting,
# upgrading, draining, rebooting, done, failed, held or skipped; started: the
# Unix time its run started). It writes it with its own kubelet credentials:
# the NodeRestriction admission plugin lets a node change its own Node object
# (not its taints or protected labels), so annotations, cordoning and
# evicting its own pods need nothing new.
#
# - upgrade (the unit's script): the first node builds main's newest commit.
#   Every later node first waits (up to waitSeconds) until every node before
#   it in the order has upgraded since this node last tried, is Ready and is
#   schedulable again, then builds exactly the commit the node just before it
#   upgraded to: a rollout carries one commit down the order, and no node
#   ever runs ahead of the ones before it. An earlier node whose upgrade
#   failed (or was held) holds the rest: they don't upgrade, and say so
#   (nixlab_upgrade_held). A wait that runs out skips the night
#   (nixlab_upgrade_skipped_runs) instead of piling upgrades up. When the new
#   system needs a reboot (a new kernel or initrd), inside the reboot window,
#   the node drains itself first (cordon, evict its pods but DaemonSets'),
#   and reboots only once they're gone; a drain that can't finish in
#   drainSeconds (a PodDisruptionBudget, Longhorn's last replica) uncordons
#   and leaves the new system for the next boot.
# - report (ExecStopPost): the result, on the Node object (done or failed)
#   and in the textfile metrics.
# - rejoin (at boot): after the reboot, once the node is Ready again,
#   uncordons it and records the upgrade as done (or failed, if it booted
#   something else than the system the upgrade installed).
# - imageUpgrade (a timer, every few minutes): a catalog app's NixOS image
#   is built by the node at its switch, but the render reaches the cluster
#   first, so a newly enabled or changed app waits (ErrImageNeverPull) for
#   the node. When a pod on this node waits for an image under
#   catalogRepository, it starts this node's upgrade at once, "targeted":
#   - it skips the wait for the nodes before it (they have no reason to
#     upgrade), but not a held rollout (an earlier node failed: no build);
#   - it builds main's newest commit (what the cluster's render came from, or
#     newer), not the commit the node before it built;
#   - it switches and never reboots: a new kernel waits for the nightly
#     upgrade's reboot (in the window, drained, in order);
#   - its record keeps the started time of the node's last nightly run, so
#     to the nightly gate (this node's and the next ones') it isn't a step of
#     the rollout: the next night goes in order as before. Only a failure
#     shows (failed holds the next nodes, as the nightly run's would).
#   At most once per commit of main (stateDir/image-upgrade), not while an
#   upgrade runs. A failed one is tried again, 5 minutes later, then
#   doubling up to an hour (whatever main's commit by then); after 3
#   failures in a row NixlabImageSwitchFailing names the node and the
#   images (NixlabUpgradeFailed fires at once), and the pod keeps waiting.
#
# A node reads the other nodes with k3s' own controller credentials (agent/
# k3scontroller.kubeconfig, which may list nodes: kubelet credentials may
# read only their own Node), or the admin kubeconfig on masters.
{
  pkgs,
  lib,
  hostname,
  # The repository as a flake reference without ref or rev: git+https://...
  repo,
  configName,
  # The nodes before this one in the upgrade order (hostnames).
  earlier ? [ ],
  # Drain before a reboot: off on a one-node cluster (nowhere to go).
  drain ? true,
  allowReboot ? true,
  rebootWindow ? null,
  waitSeconds ? 7200,
  drainSeconds ? 900,
  pollSeconds ? 15,
  metrics ? false,
  # Writes upgrade.prom (the existing metrics), $1: 1 (worked) or 0.
  writeMetrics ? "",
  kubectl ? pkgs.kubectl,
  nix ? pkgs.nix,
  nixos-rebuild,
  # Provides shutdown.
  shutdown ? pkgs.systemd,
  # Provides systemctl (imageUpgrade).
  systemctl ? pkgs.systemd,
  # The catalog's NixOS images are named <catalogRepository><app> (lib/oci.nix).
  catalogRepository ? "docker.io/nixlab-catalog/",
  stateDir ? "/var/lib/nixlab",
  runDir ? "/run/nixlab-upgrade",
  metricsDir ? "/var/lib/nixlab-metrics",
  booted ? "/run/booted-system",
  built ? "/nix/var/nix/profiles/system",
  nodeKubeconfig ? "/var/lib/rancher/k3s/agent/kubelet.kubeconfig",
  readKubeconfig ? "/var/lib/rancher/k3s/agent/k3scontroller.kubeconfig",
  # Exists from the drain until the node is back and uncordoned (kept across
  # the reboot): without it, rejoin has nothing to do at boot.
  pendingFile ? "/var/lib/nixlab-upgrade/pending",
}:

let
  esc = lib.escapeShellArg;
  runtimeInputs = [
    kubectl
    nix
    nixos-rebuild
    shutdown
    pkgs.jq
    pkgs.coreutils
    pkgs.gnused
  ];

  # Shared by the three scripts.
  common = ''
    me=${esc hostname}
    key=nixlab.dev/upgrade
    as_node() { kubectl --kubeconfig ${esc nodeKubeconfig} "$@"; }
    # note <state> <commit> <started>: this node's upgrade, on its Node object.
    note() {
      as_node annotate --overwrite node "$me" "$key=$1 ''${2:--} $3" >/dev/null \
        || echo "warning: couldn't record '$1' on node $me" >&2
    }
    uncordon() {
      as_node patch node "$me" -p '{"spec":{"unschedulable":false}}' >/dev/null
    }
  '';

  # The gate's verdict from `kubectl get nodes -o json`: "go <commit>",
  # "wait <why>", "held <why>" or "skip <why>". $last: when this node last
  # tried (its annotation's start time, 0 if none).
  verdict = pkgs.writeText "nixlab-upgrade-gate.jq" ''
    def upgrade:
      ((.metadata.annotations // {})["nixlab.dev/upgrade"] // "" | split(" ")) as $a
      | { state: ($a[0] // "none"), rev: ($a[1] // "-"), ts: (($a[2] // "0") | tonumber? // 0) };
    (.items | map({ key: .metadata.name, value: . }) | from_entries) as $nodes
    | [ $earlier[] as $h
        | $nodes[$h] as $n
        | if $n == null then { v: "wait", why: "\($h) isn't in the cluster" }
          else ($n | upgrade) as $u
          | ([ ($n.status.conditions // [])[] | select(.type == "Ready") | .status ] == [ "True" ]) as $ready
          | if $u.state == "failed" then { v: "held", why: "\($h)'s upgrade to \($u.rev) failed" }
            elif $u.state == "held" then { v: "held", why: "\($h) is held too" }
            elif $u.ts <= $last then { v: "wait", why: "\($h) hasn't upgraded yet" }
            elif $u.state == "skipped" then { v: "skip", why: "\($h) skipped this rollout" }
            elif $u.state != "done" then { v: "wait", why: "\($h) is \($u.state)" }
            elif ($ready | not) then { v: "wait", why: "\($h) isn't Ready" }
            elif $n.spec.unschedulable == true then { v: "wait", why: "\($h) is cordoned" }
            else { v: "go", rev: $u.rev }
            end
          end ]
    | (map(select(.v == "held")) + map(select(.v == "skip")) + map(select(.v == "wait"))) as $stop
    | if $stop != [ ] then "\($stop[0].v) \($stop[0].why)" else "go \(.[-1].rev)" end
  '';

  # Inside the reboot window (nixpkgs' test, the same way).
  inWindow = ''
    in_window() {
      ${
        if rebootWindow == null then
          "return 0"
        else
          ''
            local now lower=${esc rebootWindow.lower} upper=${esc rebootWindow.upper}
            now=$(date +%H:%M)
            if [[ $lower < $upper ]]; then [[ $now > $lower && $now < $upper ]]
            else [[ $now < $upper || $now > $lower ]]; fi
          ''
      }
    }
  '';

  upgrade = pkgs.writeShellApplication {
    name = "nixlab-upgrade";
    inherit runtimeInputs;
    text = ''
      ${common}
      ${inWindow}
      run=${esc runDir}
      metrics_dir=${esc metricsDir}
      ${lib.optionalString drain "pending=${esc pendingFile}"}
      mkdir -p "$run"
      forced=0
      if [[ -e $run/force ]]; then forced=1; rm -f "$run/force"; fi
      # Targeted (imageUpgrade): the commit of main to build.
      targeted=""
      if [[ -e $run/targeted ]]; then targeted=$(cat "$run/targeted"); rm -f "$run/targeted"; fi
      rm -f "$run/outcome" "$run/rev"
      started=$(date +%s)
      echo "$started" > "$run/started"
      rev=""

      # gate_metrics <waiting> <held> <skipped runs>
      gate_metrics() {
        ${
          if metrics then
            ''
              mkdir -p "$metrics_dir"
              printf 'nixlab_upgrade_waiting %s\nnixlab_upgrade_held %s\nnixlab_upgrade_skipped_runs %s\n' "$1" "$2" "$3" \
                > "$metrics_dir/upgrade-gate.prom.tmp"
              mv "$metrics_dir/upgrade-gate.prom.tmp" "$metrics_dir/upgrade-gate.prom"
            ''
          else
            ":"
        }
      }
      skipped_before=$(sed -n 's/^nixlab_upgrade_skipped_runs //p' "$metrics_dir/upgrade-gate.prom" 2>/dev/null || true)
      skipped_before=''${skipped_before:-0}
      # finish <held|skipped> <held: 0/1>: this run doesn't upgrade.
      finish() {
        echo "$1" > "$run/outcome"
        note "$1" "$rev" "$started"
        gate_metrics 0 "$2" $((skipped_before + 1))
        exit 0
      }

      earlier=(${lib.concatMapStringsSep " " esc earlier})
      if [[ $forced == 1 ]]; then
        echo "Forced (nixlab upgrade --force): not waiting for the nodes before this one."
      elif [[ -n $targeted ]]; then
        echo "Targeted: a catalog image this node needs is missing; upgrading to main ($targeted) now, without waiting for the nodes before it."
        if [[ ''${#earlier[@]} -gt 0 ]]; then
          # Only a held rollout stops it (the verdict puts held first).
          if nodes=$(kubectl --kubeconfig ${esc readKubeconfig} get nodes -o json); then
            v=$(jq -r --argjson earlier "$(printf '%s\n' "''${earlier[@]}" | jq -R . | jq -s .)" \
              --argjson last 0 -f ${verdict} <<<"$nodes")
          else
            v="unknown"
          fi
          case $v in
            held\ *) echo "ROLLOUT HELD: ''${v#held } - not upgrading this node (fix it, or: nixlab upgrade --force)." >&2; echo held > "$run/outcome"; exit 0 ;;
            unknown) echo "The cluster's nodes can't be read (is the rollout held?): not upgrading now." >&2; echo skipped > "$run/outcome"; exit 0 ;;
          esac
        fi
        # The record keeps the last nightly run's start: to the nightly gate
        # this run isn't a step of the rollout.
        started=$(as_node get node "$me" -o json 2>/dev/null \
          | jq -r '((.metadata.annotations // {})["nixlab.dev/upgrade"] // "" | split(" "))[2] // "0" | tonumber? // 0' \
          || echo 0)
        echo "$started" > "$run/started"
        rev=$targeted
      elif [[ ''${#earlier[@]} -gt 0 ]]; then
        # When this node last tried, before "waiting" replaces it.
        last=$(as_node get node "$me" -o json 2>/dev/null \
          | jq -r '((.metadata.annotations // {})["nixlab.dev/upgrade"] // "" | split(" "))[2] // "0" | tonumber? // 0' \
          || echo 0)
        note waiting "" "$started"
        gate_metrics 1 0 "$skipped_before"
        echo "Waiting for ''${earlier[*]} to upgrade first (up to ${toString waitSeconds}s)."
        said=""
        while :; do
          if nodes=$(kubectl --kubeconfig ${esc readKubeconfig} get nodes -o json); then
            v=$(jq -r --argjson earlier "$(printf '%s\n' "''${earlier[@]}" | jq -R . | jq -s .)" \
              --argjson last "$last" -f ${verdict} <<<"$nodes")
          else
            v="wait the cluster's nodes can't be read"
          fi
          case $v in
            go\ *) rev=''${v#go }; echo "The nodes before this one are upgraded and Ready: upgrading to $rev."; break ;;
            held\ *) echo "ROLLOUT HELD: ''${v#held } - not upgrading this node (fix it, or: nixlab upgrade --force)." >&2; finish held 1 ;;
            skip\ *) echo "Skipping tonight: ''${v#skip }."; finish skipped 0 ;;
            *) [[ $v == "$said" ]] || echo "Waiting: ''${v#wait }."; said=$v ;;
          esac
          if (( $(date +%s) - started >= ${toString waitSeconds} )); then
            echo "Skipping tonight: still waiting after ${toString waitSeconds}s (''${v#wait })." >&2
            finish skipped 0
          fi
          sleep ${toString pollSeconds}
        done
      fi
      if [[ -z $rev || $rev == - ]]; then
        rev=$(nix flake metadata --refresh --json ${esc "${repo}?ref=main"} | jq -r .revision)
        echo "main is at $rev."
      fi
      echo "$rev" > "$run/rev"
      note upgrading "$rev" "$started"
      # (A targeted run leaves the nightly gate's metrics as they are.)
      [[ -n $targeted ]] || gate_metrics 0 0 0
      flake=${esc "${repo}?ref=main&rev="}"$rev"${esc "#${configName}"}
      flags=(--refresh --print-build-logs --flake "$flake")

      if [[ -n $targeted ]]; then
        # Never a reboot: a new kernel waits for the nightly upgrade's.
        nixos-rebuild switch "''${flags[@]}"
        echo upgraded > "$run/outcome"
        exit 0
      fi
      ${
        if allowReboot then
          ''
            nixos-rebuild boot "''${flags[@]}"
            booted_k=$(readlink ${esc booted}/{initrd,kernel,kernel-modules})
            built_k=$(readlink ${esc built}/{initrd,kernel,kernel-modules})
            if [[ $booted_k == "$built_k" ]]; then
              nixos-rebuild switch "''${flags[@]}"
              echo upgraded > "$run/outcome"
            elif ! in_window; then
              echo "Outside of the reboot window: the new system starts at the next boot."
              echo staged > "$run/outcome"
            else
              ${
                if drain then
                  ''
                    mkdir -p "$(dirname "$pending")" && touch "$pending"
                    note draining "$rev" "$started"
                    echo "A reboot is needed: draining this node first (up to ${toString drainSeconds}s)."
                    drained=0 pods=""
                    drain_end=$(( $(date +%s) + ${toString drainSeconds} ))
                    if as_node patch node "$me" -p '{"spec":{"unschedulable":true}}' >/dev/null; then
                      while :; do
                        # Its pods but DaemonSets' (they stay) and static ones,
                        # not counting finished ones.
                        if pods=$(as_node get pods -A --field-selector "spec.nodeName=$me" -o json | jq -r '
                          .items[]
                          | select(.status.phase != "Succeeded" and .status.phase != "Failed")
                          | select((.metadata.annotations // {})["kubernetes.io/config.mirror"] == null)
                          | select(any(.metadata.ownerReferences[]?; .kind == "DaemonSet") | not)
                          | "\(.metadata.namespace) \(.metadata.name) \(.metadata.deletionTimestamp != null)"'); then
                          [[ -n $pods ]] || { drained=1; break; }
                          while read -r ns pod going; do
                            [[ $going == true ]] && continue
                            # Refused (429) while a PodDisruptionBudget doesn't
                            # allow it yet: tried again next round.
                            eviction="{\"apiVersion\":\"policy/v1\",\"kind\":\"Eviction\",\"metadata\":{\"name\":\"$pod\",\"namespace\":\"$ns\"}}"
                            as_node create --raw "/api/v1/namespaces/$ns/pods/$pod/eviction" -f - <<<"$eviction" >/dev/null 2>&1 || true
                          done <<<"$pods"
                        fi
                        (( $(date +%s) < drain_end )) || break
                        sleep ${toString pollSeconds}
                      done
                    fi
                    if [[ $drained != 1 ]]; then
                      echo "DRAIN BLOCKED: these pods didn't leave in time, not rebooting (the new system starts at the next boot):" >&2
                      echo "''${pods:-?}" >&2
                      if uncordon; then rm -f "$pending"; else echo "warning: couldn't uncordon $me" >&2; fi
                      echo staged > "$run/outcome"
                      gate_metrics 0 0 $((skipped_before + 1))
                      exit 0
                    fi
                    echo "Drained."
                  ''
                else
                  ""
              }
              note rebooting "$rev" "$started"
              echo rebooting > "$run/outcome"
              echo "Rebooting into the new system."
              shutdown -r +1
            fi
          ''
        else
          ''
            nixos-rebuild switch "''${flags[@]}"
            echo upgraded > "$run/outcome"
          ''
      }
    '';
  };

  report = pkgs.writeShellApplication {
    name = "nixlab-upgrade-report";
    inherit runtimeInputs;
    text = ''
      ${common}
      run=${esc runDir}
      outcome=$(cat "$run/outcome" 2>/dev/null || true)
      rev=$(cat "$run/rev" 2>/dev/null || true)
      started=$(cat "$run/started" 2>/dev/null || date +%s)
      # The gate already recorded a run that didn't upgrade, and the last
      # upgrade's result stays what it was.
      case $outcome in held | skipped) exit 0 ;; esac
      if [[ ''${SERVICE_RESULT:-} != success ]]; then
        note failed "$rev" "$started"
        set -- 0
      else
        [[ $outcome == rebooting ]] || note "done" "$rev" "$started"
        set -- 1
      fi
      ${lib.optionalString metrics writeMetrics}
    '';
  };

  rejoin = pkgs.writeShellApplication {
    name = "nixlab-upgrade-rejoin";
    inherit runtimeInputs;
    text = ''
      ${common}
      pending=${esc pendingFile}
      # Nothing pending (every boot but the one after an upgrade's reboot):
      # nothing to ask the cluster.
      [[ -e $pending ]] || exit 0
      # k3s may take a while to answer after a boot.
      for _ in $(seq 120); do
        if node=$(as_node get node "$me" -o json 2>/dev/null); then break; fi
        node=""
        sleep 5
      done
      [[ -n $node ]] || { echo "The API server didn't answer: can't tell whether $me was drained for an upgrade." >&2; exit 1; }
      read -r state rev started <<<"$(jq -r '(.metadata.annotations // {})["nixlab.dev/upgrade"] // "none - 0"' <<<"$node")"
      case $state in draining | rebooting) ;; *) rm -f "$pending"; exit 0 ;; esac
      ready() { [[ $(as_node get node "$me" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}') == True ]]; }
      for _ in $(seq 180); do ready && break; sleep 5; done
      ready || { echo "$me isn't Ready after 15 minutes: leaving it cordoned." >&2; exit 1; }
      uncordon
      rm -f "$pending"
      if [[ $state == rebooting && $(readlink -f ${esc booted}) == "$(readlink -f ${esc built})" ]]; then
        echo "Back after the upgrade to $rev: uncordoned."
        note "done" "$rev" "$started"
      else
        echo "Uncordoned, but $me didn't boot the system its upgrade to $rev installed: recording it as failed." >&2
        note failed "$rev" "$started"
      fi
    '';
  };
  imageUpgrade = pkgs.writeShellApplication {
    name = "nixlab-image-upgrade";
    runtimeInputs = runtimeInputs ++ [ systemctl ];
    text = ''
      ${common}
      run=${esc runDir}
      state=${esc stateDir}/image-upgrade
      ${lib.optionalString metrics "metrics_dir=${esc metricsDir}"}
      active=$(systemctl show -P ActiveState nixos-upgrade.service)
      case $active in inactive | failed) ;; *) echo "nixos-upgrade is $active: not now."; exit 0 ;; esac
      # This node's pods (its kubelet credentials may read them), and each
      # container waiting for a catalog image ("<pod> <image>"). The render
      # never pulls them (imagePullPolicy Never: ErrImageNeverPull); a pull
      # error on one (a pod from an older render, a policy overridden) means
      # the same, as the catalog's repository is in no registry.
      pods=$(as_node get pods -A --field-selector "spec.nodeName=$me" -o json) \
        || { echo "This node's pods can't be read: not now." >&2; exit 0; }
      missing=$(jq -r --arg repo ${esc catalogRepository} '
        def bare: sub("^docker\\.io/"; "");
        .items[]
        | "\(.metadata.namespace)/\(.metadata.name)" as $pod
        | ((.status.initContainerStatuses // []) + (.status.containerStatuses // []))[]
        | select(.state.waiting.reason // "" | IN("ErrImageNeverPull", "ErrImagePull", "ImagePullBackOff"))
        | select(.image | bare | startswith($repo | bare))
        | "\($pod) \(.image)"' <<<"$pods")
      [[ -n $missing ]] || exit 0
      echo "Waiting for a catalog image this node builds at its switch:"
      echo "$missing"
      rev=$(nix flake metadata --refresh --json ${esc "${repo}?ref=main"} | jq -r .revision) \
        || { echo "main can't be fetched: not now." >&2; exit 0; }
      # The state: "<commit> <failures in a row> <last failure>". A commit
      # that worked isn't tried again; after a failure the next try waits
      # 5 minutes, doubling each time, up to an hour (whatever the commit).
      prev=$(cat "$state" 2>/dev/null || true)
      read -r last failures failed_at <<<"$prev" || true
      failures=''${failures:-0} failed_at=''${failed_at:-0}
      if [[ $failures == 0 && $last == "$rev" ]]; then
        echo "Already upgraded for main's $rev: not again (journalctl -u nixos-upgrade says how it went)."
        exit 0
      fi
      if [[ $failures -gt 0 ]]; then
        delay=$((300 << (failures > 4 ? 4 : failures - 1)))
        if [[ $delay -gt 3600 ]]; then delay=3600; fi
        if [[ $(date +%s) -lt $((failed_at + delay)) ]]; then
          echo "The last $failures tries failed: trying again $((failed_at + delay - $(date +%s)))s from now (journalctl -u nixos-upgrade)."
          exit 0
        fi
      fi
      ${lib.optionalString metrics ''
        # metrics <triggered total> <failures>: one failure line per image
        # waited for (NixlabImageSwitchFailing names them).
        write_metrics() {
          mkdir -p "$metrics_dir"
          {
            printf 'nixlab_image_upgrade_triggered_total %s\nnixlab_image_upgrade_last_timestamp_seconds %s\nnixlab_image_upgrade_last_commit{commit="%s"} 1\n' \
              "$1" "$(date +%s)" "$rev"
            if [[ $2 == 0 ]]; then
              echo "nixlab_image_upgrade_failures 0"
            else
              cut -d' ' -f2 <<<"$missing" | sort -u | while read -r image; do
                printf 'nixlab_image_upgrade_failures{image="%s"} %s\n' "$image" "$2"
              done
            fi
          } > "$metrics_dir/image-upgrade.prom.tmp"
          mv "$metrics_dir/image-upgrade.prom.tmp" "$metrics_dir/image-upgrade.prom"
        }
        count=$(sed -n 's/^nixlab_image_upgrade_triggered_total //p' "$metrics_dir/image-upgrade.prom" 2>/dev/null || true)
        count=$((''${count:-0} + 1))
      ''}
      # Recorded first: whatever happens next, this try counts.
      mkdir -p "$(dirname "$state")"
      echo "$rev $((failures + 1)) $(date +%s)" > "$state"
      ${lib.optionalString metrics ''write_metrics "$count" "$failures"''}
      echo "Upgrading this node to main ($rev) now: it switches (no reboot), which builds the image."
      mkdir -p "$run"
      echo "$rev" > "$run/targeted"
      rm -f "$run/outcome"
      # Waits for the run: if the clock started one first, it joined that
      # one, which didn't read the flag, so it mustn't stay for the next.
      result=0
      systemctl start nixos-upgrade.service || result=$?
      rm -f "$run/targeted"
      outcome=$(cat "$run/outcome" 2>/dev/null || true)
      if [[ $result != 0 ]]; then
        failures=$((failures + 1))
        delay=$((300 << (failures > 4 ? 4 : failures - 1)))
        if [[ $delay -gt 3600 ]]; then delay=3600; fi
        echo "The upgrade failed ($failures in a row): trying again in $((delay / 60)) minutes (journalctl -u nixos-upgrade)." >&2
        ${lib.optionalString metrics ''write_metrics "$count" "$failures"''}
      elif [[ $outcome == skipped ]]; then
        # It couldn't tell whether the rollout is held: next time, as if
        # this try hadn't happened.
        if [[ -n $prev ]]; then echo "$prev" > "$state"; else rm -f "$state"; fi
      else
        # Done (or held: the rollout's alert says so; not again for it).
        echo "$rev 0 0" > "$state"
        ${lib.optionalString metrics ''write_metrics "$count" 0''}
      fi
    '';
  };
in
{
  inherit
    upgrade
    report
    rejoin
    imageUpgrade
    # (For the tests: the window's shell function.)
    inWindow
    ;
}
