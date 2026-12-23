# nixlab status: the whole lab on one screen, from your machine over SSH:
# every node (reachable, Ready, its NixOS generation, its last nightly
# upgrade, failed units, and with continuous deploys the commit it last
# deployed), the GitOps controller's apps, certificates, backups (Longhorn's
# nightly one, database dumps, the off-site copy, per-app backups) and
# Longhorn's volumes. Read-only. A node with wakeOnLan that doesn't answer
# is woken first (and waited for). --offline (or --routes): the routes
# table instead (tools/ops/routes-table.nix), from the render, without SSH.
{
  pkgs,
  lib,
  vars,
  mkTool,
  wakeHelpers,
  extraCatalog,
  catalogApps,
  # The shared library (lib/): the core services' interfaces.
  nixlab,
  appsData ? null,
  # Reaching the nodes and the cluster (tools/nodes/cluster.nix, built once
  # by tools/default.nix: shared with ca, backup, restore and logs).
  cluster,
  ...
}:

let
  inherit (cluster) addressOf nodes;
  routes = import ./routes-table.nix { inherit pkgs appsData; };
  # The catalog's apps and where each runs (from vars.nix: shown even when no
  # node answers): the lab's (mkNixlab's catalogApps), else evaluated here
  # for a standalone mkTools.
  catalog =
    if catalogApps != null then
      catalogApps
    else
      import ../../modules/apps/catalog.nix {
        inherit lib extraCatalog;
        userVars = vars;
      };
  # What to do about a NixOS image not on its node yet: the nodes switch by
  # themselves (continuous deploys, or nightly with autoUpgrade.imageSwitch:
  # modules/nixos/base/auto-upgrade), else nixlab upgrade.
  au = vars.autoUpgrade;
  imageHint =
    if au.enable && (au.mode == "continuous" || au.imageSwitch) then
      "its node switches by itself within minutes (nixlab upgrade does it at once)"
    else
      "run nixlab upgrade (or wait for the nightly upgrade)";
  # Who reaches each (exposure): its own setting, else the entry's default.
  exposureOf = vars._nixlab.derived.exposure.of;
  catalogLines = lib.mapAttrsToList (
    name: p:
    let
      a = vars.apps.${name};
      host = toString (a.host or "${name}.${vars.domain}");
    in
    "${name}|${p.runtime}${
      if p.runtime == "native" then
        " on ${toString (a.node or catalog.defaultNode)}"
      else
        lib.optionalString (p.kind != "module") " (${p.label})"
    }|${host}|${
      exposureOf host (a.exposure or catalog.catalog.${name}.meta.exposure or null)
    }|${lib.optionalString p.fallback "native only: no failover"}"
  ) catalog.placement;
  # Without Kubernetes, which node runs each core service (gateway.node,
  # pihole.node, vpn.node, monitoring.node): from vars.nix.
  inherit (vars._nixlab.derived) core;
  coreLines =
    let
      on = s: if core.${s}.node == null then "off" else core.${s}.node;
    in
    lib.optionals (!vars.kubernetes.enable) [
      "gateway (Caddy)|${on "gateway"}"
      "status page|${
        if vars.statusPage.enable && vars.statusPage.exposure != "none" then on "gateway" else "off"
      }"
      # The lab's DNS server, whichever it is (core/dns title).
      "${nixlab.interfaces.modules.core-dns.providers.${derived.dnsProvider}.title}|${on "pihole"}"
      "VPN (WireGuard)|${on "vpn"}"
      "monitoring|${on "monitoring"}"
    ];
  # The connections apps' isolation refused, per node. flannel: in the last
  # hour, kube-router's log read by ulogd (modules/nixos/cluster/
  # isolation-drops.nix; not refusals: kube-router's per-policy notes).
  # Cilium, with monitoring: since its agent started, the agent's metrics
  # (network/stacks/cilium/cilium-app.nix); nothing if they don't answer.
  inherit (vars._nixlab) derived;
  cilium = derived.networkStack == "cilium";
  dropsCommand =
    if derived.networkPolicies && derived.networkStack == "flannel" then
      "; printf \"blocked \"; journalctl -t ulogd --since -1h -o cat 2>/dev/null | grep -vc \"^DROP by policy\" || true"
    else if derived.networkPolicies && cilium && derived.monitoring.enable then
      ''; printf "blocked "; curl -sf --max-time 5 http://127.0.0.1:9962/metrics 2>/dev/null | awk "/^cilium_drop_count_total/ && /reason=\"(Policy denied|POLICY_DENIED)\"/ { n += \$NF } END { print n + 0 }" || true''
    else
      "";
  dropsSeen =
    if cilium then
      "since Cilium started on it: kubectl -n kube-system exec <its cilium pod> -- hubble observe --verdict DROPPED shows them"
    else
      "in the last hour: journalctl -t ulogd on it shows them";
  coreSection = lib.optionalString (coreLines != [ ]) ''
    section "Core services"
    printf '%-18s %s\n' SERVICE NODE
    while IFS='|' read -r service node; do printf '%-18s %s\n' "$service" "$node"; done <<'CORE'
    ${lib.concatStringsSep "\n" coreLines}
    CORE
  '';
in
mkTool {
  name = "status";
  runtimeInputs =
    with pkgs;
    [
      openssh
      coreutils
    ]
    ++ routes.runtimeInputs;
  text = ''
    ${routes.shell}
    usage() { echo "usage: nixlab status [--offline [--json]]" >&2; exit 2; }
    offline=0 json=""
    for a in "$@"; do
      case "$a" in
        --offline|--routes) offline=1 ;;
        --json) json=--json ;;
        *) usage ;;
      esac
    done
    # From the render, without SSH.
    if [[ $offline == 1 ]]; then routes_table ''${json:+"$json"}; exit; fi
    [[ -z $json ]] || { echo "--json goes with --offline." >&2; exit 2; }
    ${cluster.shell}
    ${wakeHelpers}
    section() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
    [[ ''${#masters[@]} -gt 0 ]] || { echo "No masters in vars.nix: set master = true on a node (nodes.<name>.master)." >&2; exit 1; }

    ${lib.optionalString (catalogLines != [ ]) ''
        section "Catalog apps"
        printf '%-18s %-24s %-36s %-7s %s\n' APP RUNS HOST REACH NOTE
        while IFS='|' read -r app runs host reach note; do printf '%-18s %-24s %-36s %-7s %s\n' "$app" "$runs" "$host" "$reach" "$note"; done <<'APPS'
      ${lib.concatStringsSep "
" catalogLines}
      APPS
    ''}
    ${coreSection}section "Nodes"
    # Sleeping nodes first (Wake-on-LAN), together.
    ${
      lib.optionalString (nodes != [ ]) ''
        awake ${lib.concatMapStringsSep " " (n: lib.escapeShellArg (addressOf n)) nodes} || true
      ''
    }    printf '%-14s %-16s %-11s %-30s %s\n' NODE ADDRESS REACHABLE "LAST UPGRADE" "FAILED UNITS"
    ${lib.concatMapStrings (n: ''
      ${lib.optionalString (lib.hasInfix "awk" dropsCommand) "# shellcheck disable=SC2016 # the node's awk's $NF
"}if out=$(on ${lib.escapeShellArg (addressOf n)} 'systemctl show nixos-upgrade -p Result -p ExecMainExitTimestamp --value | paste -sd" "; systemctl --failed --no-legend --plain | wc -l; { readlink /nix/var/nix/profiles/system || echo "?"; readlink /run/current-system || echo "?"; nixos-version || echo "?"; } 2>/dev/null | paste -sd" "; cat /var/lib/nixlab/deployed 2>/dev/null || true; cat /run/nixlab/handover/* 2>/dev/null | sed "s/^/handover /" || true${dropsCommand}' 2>/dev/null); then
        upgrade=$(sed -n 1p <<<"$out"); failed=$(sed -n 2p <<<"$out"); generation=$(sed -n 3p <<<"$out"); deployed=$(sed -n '4{/^\(handover\|blocked\) /!p}' <<<"$out"); blocked=$(sed -n 's/^blocked //p' <<<"$out")
        printf '%-14s %-16s %-11s %-30s %s\n' ${lib.escapeShellArg n.hostname} ${lib.escapeShellArg (addressOf n)} yes "''${upgrade:--}" "$failed"
        # Its NixOS generation: the system profile's generation number, the
        # running system (/run/current-system) and its version.
        if [[ -n "$generation" ]]; then
          read -r profile current version <<<"$generation"
          gen=''${profile#system-}; gen=''${gen%-link}
          printf '%-14s NixOS %s, generation %s, running %s\n' "" "$version" "$gen" "$(basename "$current")"
        fi
        # Continuous deploys (comin) record the commit and its result.
        if [[ -n "$deployed" ]]; then
          read -r sha result <<<"$deployed"
          printf '%-14s deployed %s (%s)\n' "" "''${sha:0:7}" "$result"
        fi
        # Connections apps' isolation refused on it (dropsCommand).
        if [[ -n "$blocked" && "$blocked" != 0 ]]; then
          printf '%-14s isolation refused %s connection(s) %s\n' "" "$blocked" ${lib.escapeShellArg dropsSeen}
        fi
        # The runtime switch's last word on this node, per app and step
        # (modules/apps/handover): waiting, held, failed, conflict, retired, ...
        while read -r _ app role state detail; do
          if [[ -n "$app" && "$state" != ok ]]; then printf '%-14s handover: %s %s %s %s\n' "" "$app" "$role" "$state" "$detail"; fi
        done < <(grep '^handover ' <<<"$out" || true)
      else
        printf '%-14s %-16s %-11s\n' ${lib.escapeShellArg n.hostname} ${lib.escapeShellArg (addressOf n)} NO
      fi
    '') nodes}

    # The cluster's view, from the first master that answers. A kubectl
    # query that fails is an error (and the exit status), not "none".
    for m in "''${masters[@]}"; do
      on "$m" true 2>/dev/null || continue
      on "$m" 'bash -s' <<'REMOTE'
    export KUBECONFIG=${cluster.kubeconfig}
    rc=0
    # kubectl's output, or its error (on stderr, marked as one).
    k() { local out; if out=$(kubectl "$@" 2>&1); then [ -z "$out" ] || printf '%s\n' "$out"; else printf 'ERROR: kubectl %s: %s\n' "$*" "$out" >&2; rc=1; return 1; fi; }
    # The rows an awk filter keeps, or $2 when there are none (nothing, when
    # the query failed).
    rows() { local out; out=$(k "''${@:3}") || { rc=1; return 0; }; awk "$1" <<<"$out" | grep . || echo "$2"; }
    has() { local out; out=$(k get crd "$1" -o name --ignore-not-found) || { rc=1; return 1; }; [ -n "$out" ]; }
    section() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
    section "Kubernetes nodes"
    k get nodes -o custom-columns='NODE:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,VERSION:.status.nodeInfo.kubeletVersion,OS:.status.nodeInfo.osImage'
    if has applications.argoproj.io; then
      section "Apps (Argo CD): not Synced and Healthy"
      rows '!/Synced +Healthy/' "all Synced and Healthy" -n argocd get applications --no-headers -o custom-columns='A:.metadata.name,S:.status.sync.status,H:.status.health.status'
    fi
    if has kustomizations.kustomize.toolkit.fluxcd.io; then
      section "Apps (Flux): not Ready"
      rows '$2 != "True" && $3 != "true"' "all Ready (suspended ones aside)" -n flux-system get kustomizations --no-headers -o custom-columns='A:.metadata.name,R:.status.conditions[?(@.type=="Ready")].status,S:.spec.suspend'
    fi
    if has certificates.cert-manager.io; then
      section "Certificates: not ready, or expiring within 14 days"
      soon=$(date -u -d '+14 days' +%Y-%m-%dT%H:%M:%SZ); export soon
      rows '$3 != "True" || $4 < ENVIRON["soon"]' "all ready" get certificates -A --no-headers -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,EXPIRES:.status.notAfter'
    fi
    # Longhorn's nightly backup (its RecurringJob runs as the CronJob
    # backup-daily), the database dumps (<name>-dump) and the off-site copy.
    section "Backups (last success)"
    rows '$2 ~ /^(backup-daily|backup-offsite-copy)$|-dump$/' "no backup jobs" get cronjobs -A --no-headers -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,LAST-SUCCESS:.status.lastSuccessfulTime,SCHEDULE:.spec.schedule'
    if has replicationsources.volsync.backube; then
      section "Per-app backups (last run)"
      k get replicationsources -A --no-headers -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,LAST:.status.lastSyncTime,RESULT:.status.latestMoverStatus.result'
    fi
    if has volumes.longhorn.io; then
      section "Longhorn volumes: not healthy"
      rows '!/healthy|detached +unknown/' "all healthy" -n longhorn-system get volumes.longhorn.io --no-headers -o custom-columns='NAME:.metadata.name,STATE:.status.state,ROBUSTNESS:.status.robustness'
    fi
    # The runtime switch (modules/apps/handover): a takeover waiting or failing
    # in an app's pod, a retire Job not done.
    section "Handovers in progress"
    rows '$3 != "<none>" || $4 != "<none>" { print "takeover " $1 "/" $2 ": " ($3 != "<none>" ? "waiting for its data since " $3 : $4) }' "no takeover waiting" get pods -A -l nixlab.dev/handover=take-over --no-headers -o custom-columns='NS:.metadata.namespace,POD:.metadata.name,RUNNING:.status.initContainerStatuses[?(@.name=="nixlab-handover")].state.running.startedAt,WAITING:.status.initContainerStatuses[?(@.name=="nixlab-handover")].state.waiting.reason'
    rows '$3 != "1" { print "retire job " $1 "/" $2 ($4 != "<none>" ? ": failed " $4 " times" : ": running") }' "no retire job running" get jobs -A -l nixlab.dev/handover=retire --no-headers -o custom-columns='NS:.metadata.namespace,JOB:.metadata.name,DONE:.status.succeeded,FAILED:.status.failed'
    section "Pods not running"
    rows '!/Running|Completed/' "none" get pods -A --no-headers
    # A catalog app's NixOS image is built by the nodes, at their switch:
    # the render can deploy it before (ErrImageNeverPull).
    section "NixOS images not on their node yet"
    rows '$3 == "ErrImageNeverPull" { img = $4; sub(/.*\//, "", img); print "catalog image " img " (" $1 "/" $2 ") is not on its node yet: ${imageHint}" }' "none" get pods -A -l nixlab.dev/kind=nixos-image --no-headers -o custom-columns='NS:.metadata.namespace,POD:.metadata.name,REASON:.status.containerStatuses[0].state.waiting.reason,IMAGE:.spec.containers[0].image'
    exit $rc
    REMOTE
      exit $?
    done
    echo; echo "No master answered over SSH: the cluster's view is unavailable." >&2
    exit 1
  '';
}
