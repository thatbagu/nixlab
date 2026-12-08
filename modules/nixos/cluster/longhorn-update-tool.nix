# nixlab-longhorn-update, on the primary master every few minutes
# (longhorn-update.nix): applies a new Longhorn render by itself, but only
# when that's safe. Argo CD never syncs Longhorn on its own (Flux: its
# Kustomization is suspended), because Longhorn upgrades go one minor version
# at a time and shouldn't start while volumes are degraded or rebuilding.
#
# Each run, when the render in git is new (Argo CD: the Application is
# OutOfSync; both: its render digest, the annotation
# nixlab.dev/longhorn-render, isn't the one last tried), it syncs only if:
# - the change is a patch release, the same version (changed settings), or
#   exactly one minor version up from the running one (Longhorn's Setting
#   current-longhorn-version), never a major change or a downgrade;
# - every volume is healthy or detached, and no replica rebuild or engine
#   upgrade is running.
# Otherwise it holds and says why. A sync goes to the revision the root
# "apps" object applied (Argo CD: the revision Argo CD synced it to; Flux:
# the GitRepository's, once "apps" applied it), the one whose annotations it
# read the target version from. Argo CD: an operation on the Application,
# as the bootstrap's; Flux: the Kustomization resumed for one reconcile,
# then suspended again. It waits for the result.
#
# What it says: $stateDir/status ("<state> <reason> <detail>"), the journal,
# and with metrics on, nixlab_longhorn_update{state, reason} = 1 in
# $metricsDir/longhorn-update.prom, with since when (the LonghornUpdateHeld
# and LonghornUpdateFailed alerts). States: pending (waiting for git, or an
# operation running), held (not safe now: why in reason), applied (in sync,
# or the last sync worked), failed (the last sync didn't: not retried for
# the same render; a new render, or a sync by hand, clears it).
{
  pkgs,
  # "argocd" or "flux".
  engine,
  stateDir ? "/var/lib/nixlab-longhorn-update",
  # "" without metrics.
  metricsDir ? "",
  # Between two looks while a sync runs, and how long to wait for it.
  poll ? 10,
  timeout ? 1800,
  # (Tests: a stand-in.)
  kubectl ? pkgs.kubectl,
}:

assert builtins.elem engine [
  "argocd"
  "flux"
];
pkgs.writeShellApplication {
  name = "nixlab-longhorn-update";
  runtimeInputs = [
    kubectl
    pkgs.jq
    pkgs.coreutils
  ];
  text = ''
    export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
    engine=${engine} state=${stateDir} metrics=${metricsDir}
    poll=${toString poll} timeout=${toString timeout}
    ns=longhorn-system me=nixlab-longhorn-update
    mkdir -p "$state"

    say() { echo "$me: $*" >&2; }

    # report <state> <reason> [<detail>]: the status file, the journal, the
    # metrics. "since" is when this state began (a new reason keeps it).
    report() {
      local st=$1 reason=$2 detail=''${3:-} prev since
      prev=$(cat "$state/since" 2>/dev/null || true)
      if [[ ''${prev%% *} == "$st" ]]; then since=''${prev#* }; else since=$(date +%s); fi
      echo "$st $since" >"$state/since"
      echo "$st $reason $detail" >"$state/status"
      say "$st ($reason)''${detail:+: $detail}"
      if [[ -n $metrics ]]; then
        mkdir -p "$metrics"
        {
          echo "nixlab_longhorn_update{state=\"$st\",reason=\"$reason\"} 1"
          echo "nixlab_longhorn_update_since_timestamp_seconds $since"
          echo "nixlab_longhorn_update_last_run_timestamp_seconds $(date +%s)"
        } >"$metrics/longhorn-update.prom.tmp"
        mv "$metrics/longhorn-update.prom.tmp" "$metrics/longhorn-update.prom"
      fi
    }

    # The outcome of the last sync tried: "<render digest> <state> <reason>".
    remember() { echo "$1 $2 $3" >"$state/last"; }

    # classify <running> <target>: patch (or the same version), minor (one
    # up), minor-skip, major, downgrade, or unknown.
    classify() {
      local r=''${1#v} t=''${2#v} rM rm rp tM tm tp
      r=''${r%%-*} t=''${t%%-*}
      IFS=. read -r rM rm rp <<<"$r"
      IFS=. read -r tM tm tp <<<"$t"
      rp=''${rp:-0} tp=''${tp:-0}
      for n in "$rM" "$rm" "$rp" "$tM" "$tm" "$tp"; do
        [[ $n =~ ^[0-9]+$ ]] || { echo unknown; return; }
      done
      if ((tM > rM)); then echo major
      elif ((tM < rM || tm < rm)); then echo downgrade
      elif ((tm == rm)); then if ((tp < rp)); then echo downgrade; else echo patch; fi
      elif ((tm == rm + 1)); then echo minor
      else echo minor-skip
      fi
    }

    # running_version: Longhorn's own record of what runs.
    running_version() {
      kubectl -n "$ns" get settings.longhorn.io current-longhorn-version -o json 2>/dev/null \
        | jq -r '.value // ""' || true
    }

    # gate <target version>: exits 0 when syncing is safe; else prints
    # "<reason> <detail>".
    gate() {
      local running class vols engines bad
      running=$(running_version)
      [[ -n $running ]] || { echo "not-installed Longhorn reports no version (Setting current-longhorn-version)"; return 1; }
      class=$(classify "$running" "$1")
      case $class in
        patch | minor) ;;
        minor-skip)
          echo "minor-skip $running is running, the render has $1: more than one minor version up"
          return 1
          ;;
        major)
          echo "major $running is running, the render has $1: a major version change"
          return 1
          ;;
        downgrade)
          echo "downgrade $running is running, the render has $1: Longhorn can't be downgraded"
          return 1
          ;;
        *)
          echo "unknown-version can't compare $running (running) with $1 (the render)"
          return 1
          ;;
      esac
      # (Not readable is never taken for healthy.)
      vols=$(kubectl -n "$ns" get volumes.longhorn.io -o json) && [[ -n $vols ]] \
        || { echo "unreadable can't read Longhorn's volumes"; return 1; }
      bad=$(jq -r '[.items[] | select((.status.state // "") != "detached" and (.status.robustness // "") != "healthy")
        | "\(.metadata.name) (\(.status.robustness // "unknown"))"] | join(", ")' <<<"$vols")
      [[ -z $bad ]] || { echo "volumes-degraded $bad"; return 1; }
      engines=$(kubectl -n "$ns" get engines.longhorn.io -o json) && [[ -n $engines ]] \
        || { echo "unreadable can't read Longhorn's engines"; return 1; }
      bad=$(jq -r '[.items[] | select((.status.rebuildStatus // {}) | length > 0) | .spec.volumeName] | unique | join(", ")' <<<"$engines")
      [[ -z $bad ]] || { echo "rebuilding $bad"; return 1; }
      bad=$(jq -r '[.items[] | select((.status.currentImage // "") != "" and .spec.image != .status.currentImage)
        | .spec.volumeName] | unique | join(", ")' <<<"$engines")
      [[ -z $bad ]] || { echo "engine-upgrade $bad"; return 1; }
    }

    # decide <in sync: 1/0> <target version> <render digest>: reports and
    # exits unless a sync should start now.
    decide() {
      local insync=$1 target=$2 digest=$3 last why
      last=$(cat "$state/last" 2>/dev/null || true)
      if [[ $insync == 1 ]]; then
        report applied in-sync "$target"
        exit 0
      fi
      if [[ -z $target || -z $digest ]]; then
        report pending waiting-for-render "the render in git doesn't say its Longhorn version yet"
        exit 0
      fi
      # Tried already: its outcome stands (a failed sync isn't retried for
      # the same render).
      if [[ ''${last%% *} == "$digest" ]]; then
        read -r _ st reason <<<"$last"
        report "$st" "$reason" "$target (render $digest, tried already)"
        exit 0
      fi
      if ! why=$(gate "$target"); then
        report held "''${why%% *}" "''${why#* }"
        exit 0
      fi
    }

    until kubectl get --raw /readyz >/dev/null 2>&1; do
      say "waiting for the Kubernetes API"
      sleep "$poll"
    done
    annotation() { jq -r --arg k "nixlab.dev/longhorn-$1" '.metadata.annotations[$k] // ""'; }

    if [[ $engine == argocd ]]; then
      a() { kubectl -n argocd "$@"; }
      app=$(a get applications.argoproj.io longhorn -o json)
      if [[ $(jq -r '.status.operationState.phase // ""' <<<"$app") == Running ]] || jq -e '.operation' <<<"$app" >/dev/null; then
        report pending operation-running "a sync of Longhorn is running"
        exit 0
      fi
      target=$(annotation version <<<"$app") digest=$(annotation render <<<"$app")
      insync=0
      [[ $(jq -r '.status.sync.status // ""' <<<"$app") == Synced ]] && insync=1
      decide "$insync" "$target" "$digest"
      # The revision Argo CD synced "apps" (and so this Application's
      # annotations) to.
      revision=$(a get applications.argoproj.io apps -o json \
        | jq -r 'select(.status.sync.status == "Synced") | .status.sync.revision // ""')
      if [[ -z $revision ]]; then
        report pending waiting-for-apps "the root Application isn't synced yet"
        exit 0
      fi
      report pending syncing "$target (revision $revision)"
      # An operation doesn't inherit the app's sync options or retry (as in
      # the bootstrap); a few retries, not the app's endless ones.
      jq -c --arg rev "$revision" --arg me "$me" '{operation: {initiatedBy: {username: $me},
          sync: {revision: $rev, syncOptions: (.spec.syncPolicy.syncOptions // [])},
          retry: ((.spec.syncPolicy.retry // {}) + {limit: 3})}}' <<<"$app" \
        | a patch applications.argoproj.io longhorn --type merge --patch-file /dev/stdin >/dev/null
      deadline=$(($(date +%s) + timeout))
      while :; do
        sleep "$poll"
        app=$(a get applications.argoproj.io longhorn -o json)
        phase=$(jq -r 'if .operation then "" else .status.operationState.phase // "" end' <<<"$app")
        by=$(jq -r '.status.operationState.operation.initiatedBy.username // ""' <<<"$app")
        if [[ $by == "$me" ]]; then
          case $phase in
            Succeeded)
              remember "$digest" applied synced
              report applied synced "$target (revision $revision)"
              exit 0
              ;;
            Failed | Error)
              msg=$(jq -r '.status.operationState.message // ""' <<<"$app")
              remember "$digest" failed sync-failed
              report failed sync-failed "$target: $msg"
              exit 0
              ;;
          esac
        fi
        if (($(date +%s) > deadline)); then
          remember "$digest" failed timeout
          report failed timeout "$target: the sync didn't finish in ''${timeout}s"
          exit 0
        fi
      done
    fi

    # Flux.
    f() { kubectl -n flux-system "$@"; }
    ks=$(f get kustomizations.kustomize.toolkit.fluxcd.io longhorn -o json)
    target=$(annotation version <<<"$ks") digest=$(annotation render <<<"$ks")
    last=$(cat "$state/last" 2>/dev/null || true)
    insync=0
    [[ -n $digest && $last == "$digest applied "* ]] && insync=1
    decide "$insync" "$target" "$digest"
    # The revision "apps" applied (whose annotations these are) is the
    # source's current one: the reconcile applies that.
    applied=$(f get kustomizations.kustomize.toolkit.fluxcd.io apps -o json \
      | jq -r 'select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | .status.lastAppliedRevision // ""')
    source=$(f get gitrepositories.source.toolkit.fluxcd.io nixlab -o json | jq -r '.status.artifact.revision // ""')
    if [[ -z $applied || $applied != "$source" ]]; then
      report pending waiting-for-apps "the root Kustomization hasn't applied the source's revision yet"
      exit 0
    fi
    report pending syncing "$target (revision $source)"
    requested=$(date +%s%N)
    # Suspended again whatever happens (the root Kustomization would also
    # put it back at its next apply).
    trap 'f patch kustomizations.kustomize.toolkit.fluxcd.io longhorn --type merge -p "{\"spec\":{\"suspend\":true}}" >/dev/null || true' EXIT
    f patch kustomizations.kustomize.toolkit.fluxcd.io longhorn --type merge \
      -p "{\"metadata\":{\"annotations\":{\"reconcile.fluxcd.io/requestedAt\":\"$requested\"}},\"spec\":{\"suspend\":false}}" >/dev/null
    deadline=$(($(date +%s) + timeout))
    while :; do
      sleep "$poll"
      ks=$(f get kustomizations.kustomize.toolkit.fluxcd.io longhorn -o json)
      ready=$(jq -r --arg req "$requested" 'select(.status.lastHandledReconcileAt == $req
        and .status.observedGeneration == .metadata.generation)
        | .status.conditions[]? | select(.type == "Ready") | .status' <<<"$ks")
      case $ready in
        True)
          remember "$digest" applied synced
          report applied synced "$target (revision $(jq -r '.status.lastAppliedRevision // ""' <<<"$ks"))"
          exit 0
          ;;
        False)
          msg=$(jq -r '.status.conditions[]? | select(.type == "Ready") | .message' <<<"$ks")
          remember "$digest" failed sync-failed
          report failed sync-failed "$target: $msg"
          exit 0
          ;;
      esac
      if (($(date +%s) > deadline)); then
        if [[ $(jq -r '.status.lastHandledReconcileAt // ""' <<<"$ks") != "$requested" ]]; then
          # Suspended again (by the root Kustomization) before Flux took it
          # up: the next run tries again.
          report pending interrupted "Flux didn't take the reconcile up"
        else
          remember "$digest" failed timeout
          report failed timeout "$target: the reconcile didn't finish in ''${timeout}s"
        fi
        exit 0
      fi
    done
  '';
}
