# The master's tidying up after removed apps (leftovers.nix, docs/
# troubleshooting.md "After removing an app"):
#   leftovers   hourly: namespaces nixlab made that no app has and nothing
#               runs in go a day after; volumes (PVCs) of a removed app are
#               reported (nixlab_orphaned_volume_since_seconds: the
#               OrphanedVolume alert) and, with cleanup.volumes.delete,
#               deleted afterDays later once a final backup of each
#               succeeded; Longhorn's backups of deleted volumes are reported
#               and, with cleanup.backups.delete, deleted.
#   dnsRecords  hourly: Pi-hole's records of names nixlab's routes had and no
#               longer have go (ExternalDNS can't: Pi-hole keeps no owner
#               records, so it only adds); so do those of names no route
#               has that point at an address only nixlab serves (records
#               from before nixlab remembered its names); records you added
#               elsewhere stay.
# Only what carries nixlab's marks (lib/leftovers.nix) is ever touched; what
# an app still has, in this node's render or in the GitOps controller (a
# render newer or older than this node's), never is.
{
  pkgs,
  lib,
  # The shared library (lib/).
  nixlab,
  # The render this node was built with: { apps; namespaces; }.
  rendered,
  # "argocd", "flux" or "" (no GitOps: the render is all there is).
  engine,
  # cleanup.volumes: { delete; afterDays; }.
  volumes,
  # Per-app backups, for a volume's final backup: { repoBase; mover; }
  # (restic's settings of every ReplicationSource), or null: none.
  finalBackup ? null,
  # Longhorn's backups (backups.enable): { delete; afterDays; immutable; },
  # or null: none.
  longhornBackups ? null,
  # The DNS reconciler: { namespace; domains; routes; addresses; keep; }
  # (routes: whether HTTPRoutes exist to read; addresses: the addresses only
  # nixlab serves, each with what serves it ({ "10.0.0.1" = "the gateway"; }),
  # whose records of names no route has are nixlab's too; keep: names nixlab
  # serves without a route, whose records are never taken for nixlab's).
  dns ? { },
  stateDir ? "/var/lib/nixlab-leftovers",
  # Where node-exporter reads textfile metrics ("": nowhere).
  metricsDir ? "",
  # How long a namespace stays unused before it goes, a removed host's
  # record before it goes (seconds).
  namespaceGrace ? 86400,
  recordGrace ? 3600,
  # (tests: a stand-in)
  kubectl ? pkgs.kubectl,
}:

let
  marks = nixlab.leftovers;
  dnsArgs = {
    namespace = "";
    domains = [ ];
    routes = false;
    addresses = { };
    keep = [ ];
  }
  // dns;
  e = lib.escapeShellArg;
  json = v: e (builtins.toJSON v);
  nsLabel = lib.head (lib.attrNames marks.namespaceLabels);
  nsSelector = "${nsLabel}=${marks.namespaceLabels.${nsLabel}}";
  # jq's path to an annotation or label.
  ann = key: ''.metadata.annotations["${key}"]'';
  label = key: ''.metadata.labels["${key}"]'';

  metrics = ''
    metrics=''${NIXLAB_METRICS_DIR:-${metricsDir}}
    # write <name>: stdin to $metrics/<name>.prom, at once (nowhere without
    # monitoring).
    write() {
      if [[ -z "$metrics" ]]; then cat >/dev/null; return; fi
      mkdir -p "$metrics"
      cat > "$metrics/$1.prom.tmp" && mv "$metrics/$1.prom.tmp" "$metrics/$1.prom"
    }
  '';
in
{
  leftovers = pkgs.writeShellApplication {
    name = "nixlab-leftovers";
    runtimeInputs = [
      kubectl
      pkgs.jq
      pkgs.coreutils
    ];
    text = ''
      export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
      ${metrics}
      now=''${NIXLAB_NOW:-$(date +%s)}
      lines=()
      # A run that stopped half-way says so.
      stopped() {
        local rc=$?
        if [[ $rc != 0 ]]; then
          printf 'nixlab_leftovers_success 0\nnixlab_leftovers_last_run_timestamp_seconds %s\n' "$now" | write leftovers
        fi
      }
      trap stopped EXIT

      # What still has an app: this node's render, and what the GitOps
      # controller runs.
      ${
        {
          argocd = ''
            # (A fresh cluster, Argo CD not there yet: nothing can be told.)
            if ! kubectl get crd applications.argoproj.io >/dev/null 2>&1; then
              echo "Argo CD isn't running yet: nothing to tidy up"; exit 0
            fi
            live=$(kubectl -n argocd get applications.argoproj.io -o json \
              | jq -c '[.items[] | {name: .metadata.name, namespace: (.spec.destination.namespace // "")}]')
          '';
          flux = ''
            if ! kubectl get crd kustomizations.kustomize.toolkit.fluxcd.io >/dev/null 2>&1; then
              echo "Flux isn't running yet: nothing to tidy up"; exit 0
            fi
            live=$(kubectl -n flux-system get kustomizations.kustomize.toolkit.fluxcd.io -o json \
              | jq -c '[.items[] | {name: .metadata.name, namespace: (.spec.targetNamespace // "")}]')
          '';
        }
        .${engine} or "live='[]'"
      }
      apps=$(jq -nc --argjson r ${json rendered.apps} --argjson l "$live" '$r + [$l[].name] | unique')
      namespaces=$(jq -nc --argjson r ${json rendered.namespaces} --argjson s ${json marks.systemNamespaces} --argjson l "$live" \
        '$r + $s + [$l[].namespace] | unique')
      # Volumes a pod uses ("<namespace>/<claim>"); namespaces with a pod or
      # a volume. (Read whole, passed on in short: a cluster's pods are more
      # than a command line takes.)
      pods=$(kubectl get pods -A -o json | jq -c '{
        used: ([.items[] | .metadata.namespace as $n | .spec.volumes[]?
          | .persistentVolumeClaim.claimName // empty | "\($n)/\(.)"] | unique),
        namespaces: ([.items[].metadata.namespace] | unique)}')
      pvcs=$(kubectl get persistentvolumeclaims -A -o json)
      used=$(jq -c .used <<<"$pods")
      busy=$(jq -c --argjson p "$(jq -c .namespaces <<<"$pods")" '$p + [.items[].metadata.namespace] | unique' <<<"$pvcs")

      numeric() { [[ "$1" =~ ^[0-9]+$ ]]; }

      # Namespaces: nixlab's (the label), no app's, empty, a day on.
      list=$(kubectl get namespaces -l ${e nsSelector} -o json | jq -r \
        --argjson keep "$namespaces" --argjson busy "$busy" '
        .items[] | select(.metadata.deletionTimestamp == null) | .metadata.name as $n
        | [$n, (${ann marks.sinceAnnotation} // "-"),
           (if any($keep[]; . == $n) or any($busy[]; . == $n) or ${ann marks.keepAnnotation} == "true"
            then "used" else "unused" end)] | @tsv')
      while IFS=$'\t' read -r ns since state; do
        [[ -n "$ns" ]] || continue
        if [[ $state == used ]]; then
          [[ $since == - ]] || kubectl annotate namespace "$ns" ${e marks.sinceAnnotation}- >/dev/null
        elif ! numeric "$since"; then
          kubectl annotate --overwrite namespace "$ns" ${e marks.sinceAnnotation}="$now" >/dev/null
          echo "namespace $ns: no app has it and it's empty; it goes in $((${toString namespaceGrace} / 3600)) hours unless that changes"
        elif ((now - since >= ${toString namespaceGrace})); then
          kubectl delete namespace "$ns" --wait=false >/dev/null
          echo "namespace $ns: deleted (no app has had it, and it's been empty, since $(date -ud "@$since" +%FT%TZ))"
        fi
      done <<<"$list"

      # Volumes: those with an app (the label) that no longer exists, which
      # no pod uses.
      list=$(jq -r --argjson apps "$apps" --argjson used "$used" '
        .items[] | select(.metadata.deletionTimestamp == null) | select(${label marks.appLabel} != null)
        | .metadata as $m | "\($m.namespace)/\($m.name)" as $id
        | [$m.namespace, $m.name, ${label marks.appLabel},
           (.status.capacity.storage // .spec.resources.requests.storage // "unknown"),
           (${ann marks.sinceAnnotation} // "-"),
           (if any($apps[]; . == $m.labels["${marks.appLabel}"]) or any($used[]; . == $id) or ${ann marks.keepAnnotation} == "true"
            then "used" else "orphaned" end)] | @tsv' <<<"$pvcs")
      ${lib.optionalString (finalBackup != null) ''
        # final <namespace> <claim>: its final backup (VolSync, into its own
        # repository, with the cluster's per-app credentials), then the
        # volume; one step a run.
        final() {
          local ns=$1 claim=$2 name="nixlab-final-$2" rs result src
          if ((''${#name} > 63)); then
            echo "volume $ns/$claim: its name is too long for a final backup's; kept"; return
          fi
          rs=$(kubectl -n "$ns" get replicationsources.volsync.backube "$name" -o json 2>/dev/null || true)
          if [[ -z "$rs" ]]; then
            src=$(kubectl get secrets -A -o json | jq -c 'first(.items[]
              | select((.metadata.name | startswith("volsync-")) and .data.RESTIC_PASSWORD != null and .data.AWS_ACCESS_KEY_ID != null)) // empty')
            if [[ -z "$src" ]]; then
              echo "volume $ns/$claim: no per-app backup credentials in the cluster for its final backup; kept"; return
            fi
            jq -c --arg ns "$ns" --arg name "$name" --arg claim "$claim" \
              --arg repo "$(printf '%s' ${e (finalBackup.repoBase or "")}/"$ns-$claim" | base64 -w0)" '
              {apiVersion: "v1", kind: "Secret", type: "Opaque",
               metadata: {name: $name, namespace: $ns, labels: {"nixlab.dev/final-backup": $claim}},
               data: (.data + {RESTIC_REPOSITORY: $repo})}' <<<"$src" | kubectl apply -f - >/dev/null
            jq -nc --arg ns "$ns" --arg name "$name" --arg claim "$claim" --argjson mover ${
              json (finalBackup.mover or { })
            } '
              {apiVersion: "volsync.backube/v1alpha1", kind: "ReplicationSource",
               metadata: {name: $name, namespace: $ns, labels: {"nixlab.dev/final-backup": $claim}},
               spec: {sourcePVC: $claim, trigger: {manual: "final"}, restic: ($mover + {repository: $name})}}' \
              | kubectl apply -f - >/dev/null
            echo "volume $ns/$claim: final backup started"
            return
          fi
          result=$(jq -r 'if .status.lastManualSync == "final" then (.status.latestMoverStatus.result // "")
            else (.status.latestMoverStatus.result // "" | select(. == "Failed")) // "" end' <<<"$rs")
          case "$result" in
            Successful)
              kubectl -n "$ns" delete persistentvolumeclaim "$claim" --wait=false >/dev/null
              kubectl -n "$ns" delete replicationsources.volsync.backube,secrets -l "nixlab.dev/final-backup=$claim" --ignore-not-found >/dev/null
              echo "volume $ns/$claim: deleted, after its final backup ($(jq -r '.status.lastSyncTime // "?"' <<<"$rs")); restore it with nixlab restore $ns/$claim once an app has it again"
              ;;
            Failed)
              kubectl -n "$ns" delete replicationsources.volsync.backube,secrets -l "nixlab.dev/final-backup=$claim" --ignore-not-found >/dev/null
              lines+=("nixlab_orphaned_volume_final_backup_failed{namespace=\"$ns\",persistentvolumeclaim=\"$claim\"} 1")
              echo "volume $ns/$claim: its final backup failed, so it stays; tried again in an hour" >&2
              ;;
            *) echo "volume $ns/$claim: final backup running" ;;
          esac
        }
      ''}
      while IFS=$'\t' read -r ns claim app size since state; do
        [[ -n "$ns" ]] || continue
        if [[ $state == used ]]; then
          if [[ $since != - ]]; then
            kubectl -n "$ns" annotate persistentvolumeclaim "$claim" ${e marks.sinceAnnotation}- >/dev/null
            ${lib.optionalString (finalBackup != null) ''
              kubectl -n "$ns" delete replicationsources.volsync.backube,secrets -l "nixlab.dev/final-backup=$claim" --ignore-not-found >/dev/null
            ''}
          fi
          continue
        fi
        if ! numeric "$since"; then
          since=$now
          kubectl -n "$ns" annotate --overwrite persistentvolumeclaim "$claim" ${e marks.sinceAnnotation}="$since" >/dev/null
          echo "volume $ns/$claim ($size): its app $app is gone"
        fi
        lines+=("nixlab_orphaned_volume_since_seconds{namespace=\"$ns\",persistentvolumeclaim=\"$claim\",app=\"$app\",size=\"$size\"} $since")
        ${
          if !volumes.delete then
            ":"
          else if finalBackup == null then
            ''
              if ((now - since >= ${toString (volumes.afterDays * 86400)})); then
                echo "volume $ns/$claim: not deleted: there are no per-app backups (backups.apps) to take its final backup with"
              fi
            ''
          else
            ''
              if ((now - since >= ${toString (volumes.afterDays * 86400)})); then final "$ns" "$claim"; fi
            ''
        }
      done <<<"$list"

      ${lib.optionalString (longhornBackups != null) ''
        # Longhorn's backups of volumes that no longer exist (a BackupVolume is
        # named <volume>-<hash>), whose newest backup is afterDays old, and
        # whose namespace no app has.
        lh=longhorn-system
        live=$(kubectl -n "$lh" get volumes.longhorn.io -o json | jq -c '[.items[].metadata.name]')
        list=$(kubectl -n "$lh" get backupvolumes.longhorn.io -o json | jq -r \
          --argjson live "$live" --argjson keep "$namespaces" \
          --argjson cutoff "$((now - ${toString (longhornBackups.afterDays * 86400)}))" '
          .items[]
          | select(.metadata.deletionTimestamp == null)
          | .metadata.name as $n
          | select(any($live[]; . as $v | $n | startswith($v + "-")) | not)
          | ((.status.labels.KubernetesStatus // "{}") | (try fromjson catch {}) | .namespace // "") as $ns
          | select(any($keep[]; . == $ns) | not)
          | ((.status.lastBackupAt // "") | if . == "" then 0 else (sub("\\.[0-9]+"; "") | fromdateiso8601) end) as $at
          | select($at < $cutoff)
          | "\($n)\t\($at)"')
        while IFS=$'\t' read -r name at; do
          [[ -n "$name" ]] || continue
          ${
            if !longhornBackups.delete then
              ''lines+=("nixlab_removed_app_longhorn_backup_seconds{name=\"$name\"} $at")''
            else if longhornBackups.immutable then
              ''
                lines+=("nixlab_removed_app_longhorn_backup_seconds{name=\"$name\"} $at")
                echo "Longhorn backups $name: kept: backups.immutable (Object Lock) forbids deleting them"
              ''
            else
              ''
                if kubectl -n "$lh" delete backupvolumes.longhorn.io "$name" --wait=false >/dev/null; then
                  echo "Longhorn backups $name: deleted (their volume is gone; newest backup $(date -ud "@$at" +%FT%TZ))"
                else
                  lines+=("nixlab_removed_app_longhorn_backup_seconds{name=\"$name\"} $at")
                  echo "Longhorn backups $name: couldn't be deleted; kept" >&2
                fi
              ''
          }
        done <<<"$list"
      ''}

      {
        for l in "''${lines[@]}"; do echo "$l"; done | sort
        echo "nixlab_leftovers_success 1"
        echo "nixlab_leftovers_last_run_timestamp_seconds $now"
      } | write leftovers
    '';
  };

  dnsRecords = pkgs.writeShellApplication {
    name = "nixlab-dns-records";
    runtimeInputs = [
      kubectl
      pkgs.jq
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
      now=''${NIXLAB_NOW:-$(date +%s)}
      state=''${NIXLAB_STATE_DIR:-${stateDir}}/dns-records
      mkdir -p "$(dirname "$state")"; touch "$state"
      ns=${e dnsArgs.namespace}
      domains=${json dnsArgs.domains}
      addresses=${json dnsArgs.addresses}
      keep=${json (map lib.toLower dnsArgs.keep)}
      adoptedState=$state-adopted
      touch "$adoptedState"

      # Pi-hole's records are read from a Ready pod only (Ready: it answers;
      # a fresh one building its blocklists for long isn't). None Ready: no
      # decision at all, the state untouched (its records are unknown then,
      # never "none").
      pods=$(kubectl -n "$ns" get pods -l app=pihole -o json | jq -r '[.items[]
        | select(.status.phase == "Running" and any(.status.conditions[]?; .type == "Ready" and .status == "True"))
        | .metadata.name] | join(" ")')
      if [[ -z "$pods" ]]; then
        echo "Pi-hole isn't ready yet; next run"; exit 0
      fi

      # The names ExternalDNS publishes now: the routes', LoadBalancer
      # Services' (their external-dns hostname), Ingress hosts.
      # (Each read on its own: a failed one stops the run.)
      routes=""
      ${lib.optionalString dnsArgs.routes ''
        # (A fresh cluster, the Gateway API not there yet: wait for it.)
        if ! kubectl get crd httproutes.gateway.networking.k8s.io >/dev/null 2>&1; then
          echo "the gateway's routes can't be read yet: nothing removed"; exit 0
        fi
        routes=$(kubectl get httproutes.gateway.networking.k8s.io -A -o json | jq -r '.items[].spec.hostnames[]?')
      ''}
      services=$(kubectl get services -A -o json | jq -r '.items[]
        | .metadata.annotations["external-dns.alpha.kubernetes.io/hostname"] // empty | split(",")[] | gsub(" "; "")')
      ingresses=$(kubectl get ingresses.networking.k8s.io -A -o json | jq -r '.items[].spec.rules[]?.host // empty')
      desired=$(printf '%s\n%s\n%s\n' "$routes" "$services" "$ingresses" | jq -Rnc --argjson d "$domains" '
        [inputs | select(. != "") | ascii_downcase | select(. as $n | any($d[]; . as $x | $n == $x or ($n | endswith("." + $x))))]
        | unique')
      # Every name nixlab published, and when last (one "<name> <time>" a
      # line): only those are ever removed.
      seen=$(jq -Rnc --argjson d "$desired" --argjson now "$now" '
        ([inputs | split(" ") | select(length == 2) | {(.[0]): (.[1] | tonumber)}] | add // {})
        + ([$d[] | {(.): $now}] | add // {})' <"$state")

      api() {
        # api <pod> <method> <path>...: Pi-hole's API, from inside its pod
        # (its admin password is in its environment).
        local pod=$1; shift
        # shellcheck disable=SC2016 # (expanded in the pod)
        kubectl -n "$ns" exec "$pod" -c pihole -- sh -c '
          m=$1; shift; rc=0
          sid=$(curl -sf -X POST http://localhost/api/auth --data "{\"password\":\"$FTLCONF_webserver_api_password\"}" \
            | sed -n "s/.*\"sid\":\"\([^\"]*\)\".*/\1/p")
          for p in "$@"; do curl -sf -X "$m" -H "X-FTL-SID: $sid" "http://localhost/api$p" || rc=1; done
          curl -s -X DELETE -H "X-FTL-SID: $sid" http://localhost/api/auth >/dev/null || true
          exit $rc' sh "$@"
      }

      # Records of names nixlab never published (here: from before it
      # remembered them) that point at an address only nixlab serves, and
      # since when ("<name> <time>" a line): they go once no route has had
      # the name for an hour either.
      adopted=$(jq -Rnc '[inputs | split(" ") | select(length == 2) | {(.[0]): (.[1] | tonumber)}] | add // {}' <"$adoptedState")

      remaining='[]'
      waiting='[]'
      for pod in $pods; do
        config=$(api "$pod" GET /config/dns)
        # Each record ExternalDNS writes: "<address> <name>" (A, AAAA),
        # "<name>,<target>[,<ttl>]" (CNAME). Out: "<remove|wait>\t<path>\t<name>\t<why>".
        stale=$(jq -r --argjson seen "$seen" --argjson d "$desired" --argjson now "$now" --argjson domains "$domains" \
          --argjson addrs "$addresses" --argjson keep "$keep" --argjson adopted "$adopted" '
          def ours($n): any($domains[]; . as $x | $n == $x or ($n | endswith("." + $x)));
          def elem($l; $n): any($l[]; . == $n);
          def gone($n): ours($n) and ($seen[$n] != null) and (elem($d; $n) | not) and ($now - $seen[$n] >= ${toString recordGrace});
          # Not one nixlab remembers, publishes or serves without a route.
          def unknown($n): ours($n) and ($seen[$n] == null) and (elem($d; $n) | not) and (elem($keep; $n) | not);
          def adopt($why): if $now - ($adopted[.n] // $now) >= ${toString recordGrace} then "remove\t\(.p)\t\(.n)\tadopted: \($why)" else "wait\t\(.p)\t\(.n)\t" end;
          [.config.dns.hosts // [] | .[] | . as $r | split(" ") | map(select(. != ""))
            | {p: "/config/dns/hosts/\($r | @uri)", a: (.[0] // ""), n: (.[1] // "" | ascii_downcase)}] as $hosts
          | [.config.dns.cnameRecords // [] | .[] | . as $r | split(",")
            | {p: "/config/dns/cnameRecords/\($r | @uri)", n: (.[0] | ascii_downcase), t: (.[1] // "" | ascii_downcase | rtrimstr("."))}] as $cnames
          # nixlab hosts: the names it publishes or published, and those at its addresses.
          | ($d + ($seen | keys) + [$hosts[] | select($addrs[.a] != null) | .n]) as $nix
          | (($hosts[], $cnames[]) | select(gone(.n)) | "remove\t\(.p)\t\(.n)\tno route has it any more"),
            ($hosts[] | select(unknown(.n) and $addrs[.a] != null) | adopt("points at \($addrs[.a])")),
            ($cnames[] | select(unknown(.n) and ours(.t) and elem($nix; .t)) | adopt("an alias of \(.t), a nixlab host"))' <<<"$config")
        remaining=$(jq -c --argjson r "$remaining" '$r + [(.config.dns.hosts // [] | .[] | split(" ") | map(select(. != "")) | .[1] // "" | ascii_downcase),
          (.config.dns.cnameRecords // [] | .[] | split(",")[0] | ascii_downcase)] | unique' <<<"$config")
        while IFS=$'\t' read -r kind path name why; do
          [[ -n "$path" ]] || continue
          if [[ "$kind" == wait ]]; then
            waiting=$(jq -c --arg n "$name" '. + [$n] | unique' <<<"$waiting")
          elif api "$pod" DELETE "$path" >/dev/null; then
            echo "Pi-hole ($pod): removed the record of $name: $why"
          else
            echo "Pi-hole ($pod): couldn't remove the record of $name" >&2
            # (Tried again next time.)
            [[ "$why" != adopted:* ]] || waiting=$(jq -c --arg n "$name" '. + [$n] | unique' <<<"$waiting")
          fi
        done <<<"$stale"
      done

      # The adopted names still waiting, since when.
      jq -r --argjson w "$waiting" --argjson now "$now" '$w[] as $n | "\($n) \(.[$n] // $now)"' <<<"$adopted" > "$adoptedState.tmp"
      mv "$adoptedState.tmp" "$adoptedState"

      # Names no route has and no record has any more are forgotten: a record
      # you add for one later is yours.
      jq -r --argjson d "$desired" --argjson r "$remaining" --argjson now "$now" '
        to_entries[] | .key as $k
        | select(any($d[]; . == $k) or ($now - .value < ${toString recordGrace}) or any($r[]; . == $k))
        | "\(.key) \(.value)"' <<<"$seen" > "$state.tmp"
      mv "$state.tmp" "$state"
    '';
  };
}
