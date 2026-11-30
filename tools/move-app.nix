# nixlab move-app <app> native|kubernetes [--node <hostname>] [--dry-run]:
# move an app (nixlab.app) between Kubernetes and running natively on a node,
# with its data. The data is copied before the switch, so the app starts with
# it either way:
# - to native: the app stops on Kubernetes (Argo CD or Flux paused for it,
#   so they don't start it again), then a helper pod mounts each of its
#   volumes and streams it into the node's directory (under /persist on
#   nodes whose root is wiped at boot, where the deploy's mount reads it
#   from: a NixOS-module app's as its node keeps it, lib/native-state.nix);
#   with GitOps its old volume stays, as nixlab never prunes volumes, and
#   without it k3s removes it with the app;
# - to Kubernetes: the native service stops, each volume is created, and a
#   helper pod streams the node's directory into it.
# Then it sets `runtime` (and `node`) in the app's file (a catalog app's:
# it prints what to set in vars.nix): commit and push. Compose apps
# (nixlab.composeApp) are refused: their named volumes map differently; so
# are catalog apps with a Kubernetes side of their own (their data is where
# their stateMap and claims say: the declarative runtime switch carries it).
{
  pkgs,
  lib,
  nixlab,
  vars,
  mkTool,
  varsPath,
  varsFormat,
  appsData ? null,
  extraCatalog ? null,
  ...
}:

let
  addressOf = nixlab.nodes.sshAddress;
  masters = lib.filter (n: n.master or false) (lib.attrValues vars.nodes);
  k8sVars = import ../modules/vars/derive.nix vars;
  # nixlab's pinned alpine (platform/vpn/wireguard.nix): tar in the helper pod.
  helperImage = "docker.io/library/alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf";
  # The catalog's apps turned on (yours too: extraCatalog): their runtime
  # is in vars.nix, not apps/. Only those whose NixOS module runs as an
  # image on Kubernetes (translated) move here: one with a Kubernetes side
  # of its own keeps its data elsewhere there (stateMap, its claims), which
  # the declarative runtime switch will carry.
  inherit
    (import ../modules/k8s/catalog.nix {
      inherit lib extraCatalog;
      userVars = vars;
    })
    placement
    ;
  catalogApps = lib.attrNames (lib.filterAttrs (_: p: p.kind == "translated") placement);
  ownSide = lib.attrNames (lib.filterAttrs (_: p: p.kind != "translated") placement);
  # What resumes the GitOps engine for the app, once the move is pushed.
  resumeHint =
    if k8sVars.argocd then
      "kubectl -n argocd annotate application $app argocd.argoproj.io/skip-reconcile-"
    else if k8sVars.flux then
      "kubectl -n flux-system patch kustomization $app --field-manager=nixlab-move-app --type merge -p '{\"spec\":{\"suspend\":false}}'"
    else
      "";
in
mkTool {
  name = "move-app";
  runtimeInputs = with pkgs; [
    jq
    openssh
    gnused
    gnugrep
    coreutils
  ];
  text = ''
    usage() { echo "usage: nixlab move-app <app> native|kubernetes [--node <hostname>] [--dry-run]" >&2; exit 2; }
    app=''${1:-}; to=''${2:-}; [[ -n "$app" && ( "$to" == native || "$to" == kubernetes ) ]] || usage
    shift 2
    node="" dry=0
    while [[ $# -gt 0 ]]; do
      case "$1" in --node) node=''${2:?}; shift ;; --dry-run) dry=1 ;; *) usage ;; esac
      shift
    done
    SSH=''${NIXLAB_SSH:-ssh}
    helper=''${NIXLAB_HELPER_IMAGE:-${helperImage}}
    user=${lib.escapeShellArg vars.username}
    master=${lib.escapeShellArg (if masters == [ ] then "" else addressOf (lib.head masters))}
    on() { $SSH -o BatchMode=yes "$user@$1" "$2"; }
    k() { on "$master" "KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl $*"; }
    addr() { jq -r --arg n "$1" '.[$n] // $n' <<<${
      lib.escapeShellArg (
        builtins.toJSON (
          lib.listToAttrs (map (n: lib.nameValuePair n.hostname (addressOf n)) (lib.attrValues vars.nodes))
        )
      )
    }; }
    # The helper pod copying the data: a new name for each volume of each run
    # (the one before may still be terminating; its sleep ignores SIGTERM).
    stamp=$(date +%s) n=0 pairs=()
    next_pod() { n=$((n + 1)); pod="move-$app-$stamp-$n"; }
    run() { if [[ $dry == 1 ]]; then echo "  would: $*"; else eval "$*"; fi; }

    # A catalog app with a Kubernetes side of its own (its image or chart, or
    # a platform module): not moved here.
    if [[ ${lib.escapeShellArg " ${lib.concatStringsSep " " ownSide} "} == *" $app "* ]]; then
      echo "$app runs its own Kubernetes side; moving it between runtimes comes with the declarative runtime switch." >&2
      exit 1
    fi

    # What the render knows about the app (baked in: nix run builds this tool
    # from your current checkout). NIXLAB_APPS_DATA overrides it (tests).
    data=''${NIXLAB_APPS_DATA:-${
      if appsData == null then "" else pkgs.writeText "nixlab-apps.json" (builtins.toJSON appsData)
    }}
    [[ -n "$data" ]] || { echo "move-app needs your lab's render (run it from your homelab repo)." >&2; exit 1; }
    info=$(jq --arg a "$app" '{ native: .native[$a], k8s: .kubernetes[$a] }' "$data")
    if jq -e --arg a "$app" '(.compose // []) | index($a) != null' "$data" >/dev/null; then
      echo "$app is a Compose app (nixlab.composeApp): move-app doesn't move those yet (their named volumes, <name>-<volume> on Kubernetes, are /var/lib/nixlab/$app/<volume> natively). By hand: stop it, copy each volume across, then set runtime in its file." >&2
      exit 1
    fi
    catalog=0
    catalogApps=${lib.escapeShellArg " ${lib.concatStringsSep " " catalogApps} "}
    if [[ "$catalogApps" == *" $app "* ]]; then catalog=1; fi
    file=""
    if [[ $catalog == 0 ]]; then
      file=$(grep -rlE "name = \"$app\";" apps/ 2>/dev/null | head -1 || true)
      [[ -n "$file" ]] || { echo "No app file in apps/ names $app, and it isn't a catalog app turned on in ${varsPath} (apps.$app.enable)." >&2; exit 1; }
    fi
    from=kubernetes; jq -e '.native != null' <<<"$info" >/dev/null && from=native
    [[ "$from" != "$to" ]] || { echo "$app already runs on $to." >&2; exit 1; }
    if jq -e '.native.stateOn == "nas"' <<<"$info" >/dev/null; then
      echo "$app keeps its data on the NAS (stateOn = \"nas\"): to move it to another node, change node in its file. Moving it to Kubernetes needs stateOn = \"node\" first." >&2
      exit 1
    fi

    # Its data: (mount path in the container, claim) pairs on Kubernetes; the
    # node's directory per path natively: a NixOS-module app's as its node
    # keeps it (nativeDirs: DynamicUser services under /var/lib/private),
    # Podman apps' /var/lib/nixlab/<app>/...
    nativeDir() {
      local p=''${1#/} d
      d=$(jq -r --arg p "$1" '(.native.nativeDirs // .k8s.nativeDirs // {})[$p] // empty' <<<"$info")
      if [[ -n "$d" ]]; then echo "$d"
      elif jq -e '.native.module == true' <<<"$info" >/dev/null; then echo "$1"
      else echo "/var/lib/nixlab/$app/''${p//\//-}"; fi
    }

    if [[ "$to" == native ]]; then
      [[ -n "$node" ]] || { echo "Moving to native needs --node <hostname>." >&2; exit 1; }
      jq -e '.k8s != null' <<<"$info" >/dev/null || { echo "$app has no volumes on Kubernetes: only its file changes." >&2; }
      ns=$(jq -r '.k8s.namespace // empty' <<<"$info")
      mapfile -t pairs < <(jq -r '.k8s.volumes[]? | "\(.path) \(.claim)"' <<<"$info")
      echo "Moving $app ($ns) to native on $node: ''${#pairs[@]} volume(s)."
      podNode=$(k "-n $ns get pods -l app.kubernetes.io/name=$app -o jsonpath='{.items[0].spec.nodeName}'" 2>/dev/null || true)
      # Stopped first: what it writes after the copy would be lost. It stays
      # stopped (the deploy moves it); GitOps would start it again, so it's
      # paused for the app until you've pushed.
      if [[ ''${#pairs[@]} -gt 0 ]]; then
        echo "Stopping $app on Kubernetes before copying its data${
          if k8sVars.argocd then
            " (pausing Argo CD for it)"
          else if k8sVars.flux then
            " (suspending its Flux Kustomization)"
          else
            ""
        }."
        ${
          if k8sVars.argocd then
            ''run "k \"-n argocd annotate application $app argocd.argoproj.io/skip-reconcile=true --overwrite\" >/dev/null"''
          else if k8sVars.flux then
            ''run "k \"-n flux-system patch kustomization $app --field-manager=nixlab-move-app --type merge -p '{\\\"spec\\\":{\\\"suspend\\\":true}}'\" >/dev/null"''
          else
            ""
        }
        run "k \"-n $ns scale deployment,statefulset -l app.kubernetes.io/name=$app --replicas=0\" >/dev/null"
        run "k \"-n $ns wait --for=delete pod -l app.kubernetes.io/name=$app --timeout=300s\" >/dev/null 2>&1 || true"
      fi
      for pair in "''${pairs[@]}"; do
        path=''${pair% *} claim=''${pair#* } dir=$(nativeDir "$path")
        echo "  $claim ($path) -> $node:$dir"
        next_pod
        run "k \"-n $ns run $pod --image=$helper --restart=Never --overrides='{\\\"spec\\\":{\\\"nodeName\\\":\\\"''${podNode}\\\",\\\"volumes\\\":[{\\\"name\\\":\\\"d\\\",\\\"persistentVolumeClaim\\\":{\\\"claimName\\\":\\\"$claim\\\",\\\"readOnly\\\":true}}],\\\"containers\\\":[{\\\"name\\\":\\\"m\\\",\\\"image\\\":\\\"$helper\\\",\\\"command\\\":[\\\"sleep\\\",\\\"3600\\\"],\\\"volumeMounts\\\":[{\\\"name\\\":\\\"d\\\",\\\"mountPath\\\":\\\"/d\\\"}]}]}}'\" >/dev/null"
        run "k \"-n $ns wait --for=condition=Ready pod/$pod --timeout=120s\" >/dev/null"
        run "k \"-n $ns exec $pod -- tar -C /d -cf - .\" | on \"$(addr "$node")\" \"d=$dir; [ -d /persist ] && d=/persist$dir; sudo mkdir -p \\\$d && sudo tar -C \\\$d -xpf -\""
        run "k \"-n $ns delete pod $pod --wait=false\" >/dev/null"
      done
    else
      ns=$(jq -r '.native.namespace' <<<"$info"); node=$(jq -r '.native.node' <<<"$info")
      nodeAddr=$(addr "$node")
      unit=$(jq -r 'if .native.module then .native.name else "podman-\(.native.name)" end' <<<"$info")
      echo "Moving $app ($ns) from $node to Kubernetes."
      run "on \"$nodeAddr\" \"sudo systemctl stop $unit\""
      for path in $(jq -r '.native.state[]' <<<"$info"); do
        p=''${path#/}; claim="$app-''${p//\//-}" dir=$(nativeDir "$path")
        echo "  $node:$dir -> $claim ($path)"
        next_pod
        run "k \"-n $ns create namespace $ns\" >/dev/null 2>&1 || true"
        size=$(jq -r --arg p "$path" '.native.stateSizes[$p] // "5Gi"' <<<"$info")
        run "k \"-n $ns get pvc $claim\" >/dev/null 2>&1 || printf '%s' '{\"apiVersion\":\"v1\",\"kind\":\"PersistentVolumeClaim\",\"metadata\":{\"name\":\"$claim\",\"namespace\":\"$ns\"},\"spec\":{\"accessModes\":[\"ReadWriteOnce\"],\"storageClassName\":\"${k8sVars.storageClass}\",\"resources\":{\"requests\":{\"storage\":\"$size\"}}}}' | on \"$master\" \"KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl apply -f -\" >/dev/null"
        run "k \"-n $ns run $pod --image=$helper --restart=Never --overrides='{\\\"spec\\\":{\\\"volumes\\\":[{\\\"name\\\":\\\"d\\\",\\\"persistentVolumeClaim\\\":{\\\"claimName\\\":\\\"$claim\\\"}}],\\\"containers\\\":[{\\\"name\\\":\\\"m\\\",\\\"image\\\":\\\"$helper\\\",\\\"command\\\":[\\\"sleep\\\",\\\"3600\\\"],\\\"stdin\\\":true,\\\"volumeMounts\\\":[{\\\"name\\\":\\\"d\\\",\\\"mountPath\\\":\\\"/d\\\"}]}]}}'\" >/dev/null"
        run "k \"-n $ns wait --for=condition=Ready pod/$pod --timeout=300s\" >/dev/null"
        run "on \"$nodeAddr\" \"sudo tar -C $dir -cf - .\" | k \"-n $ns exec -i $pod -- tar -C /d -xpf -\""
        run "k \"-n $ns delete pod $pod --wait=false\" >/dev/null"
      done
    fi

    # The switch: a catalog app's in vars.nix, by you (a nested setting in
    # one of three formats: printed rather than edited blindly).
    if [[ $catalog == 1 ]]; then
      echo "Done: $app's data is in place for $to. Now set, in ${varsPath}:"
      ${
        {
          nix = ''echo "  apps.$app = { ...; runtime = \"$to\";$([[ $to == native ]] && echo " node = \"$node\";") };"'';
          toml = ''printf '  [apps.%s]\n  runtime = "%s"\n' "$app" "$to"; [[ $to == native ]] && printf '  node = "%s"\n' "$node"'';
          yaml = ''printf '  apps:\n    %s:\n      runtime: %s\n' "$app" "$to"; [[ $to == native ]] && printf '      node: %s\n' "$node"'';
        }
        .${varsFormat}
      }
      echo "then commit and push; the app starts there with its data.${
        if k8sVars.layers.gitops then "" else " (Without GitOps: colmena apply.)"
      }"
      ${lib.optionalString (resumeHint != "") ''
        if [[ "$to" == native && ''${#pairs[@]} -gt 0 ]]; then echo "Once pushed, on a master: ${lib.escape [ "\"" ] resumeHint} (until then $app stays stopped on Kubernetes)."; fi
      ''}
      exit 0
    fi
    if grep -qE 'runtime = "(native|kubernetes)";' "$file"; then
      run "sed -i -E 's/runtime = \"(native|kubernetes)\";/runtime = \"$to\";/' $file"
    else
      run "sed -i -E '0,/name = \"$app\";/s//name = \"$app\"; runtime = \"$to\";/' $file"
    fi
    if [[ "$to" == native ]]; then
      if grep -qE 'node = "[^"]*";' "$file"; then run "sed -i -E 's/node = \"[^\"]*\";/node = \"$node\";/' $file"
      else run "sed -i -E '0,/runtime = \"native\";/s//runtime = \"native\"; node = \"$node\";/' $file"; fi
    fi
    echo "Done: $app's data is in place for $to, and $file says runtime = \"$to\"."
    echo "Commit and push it; the app starts there with its data.${
      if k8sVars.layers.gitops then "" else " (Without GitOps: colmena apply.)"
    }"
    ${lib.optionalString (resumeHint != "") ''
      if [[ "$to" == native && ''${#pairs[@]} -gt 0 ]]; then
        echo "Once pushed, on a master: ${lib.escape [ "\"" ] resumeHint} (until then $app stays stopped on Kubernetes, and ${
          if k8sVars.argocd then "Argo CD" else "Flux"
        } won't deploy it)."
      fi
    ''}
  '';
}
