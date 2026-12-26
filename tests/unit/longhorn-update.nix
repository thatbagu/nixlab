# Longhorn's gated sync (storage.longhorn.autoUpdate): which master runs it, what
# the render tells it, the decision and the sync (run in the sandbox
# against a stand-in kubectl), its alerts (promtool), and the bootstraps'
# checked first Longhorn sync.
{
  expect,
  haOverrides,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  pkgs,
  promtoolRules,
  testLib,
}:

let
  # The pinned chart's version, as the render labels it (the test follows
  # the pin, so a Longhorn bump doesn't need this file changed).
  longhornVersion = "v" + (import ../../pins/default.nix).charts."longhorn/longhorn".version;
  cfgOf = lab: name: lab.nixosConfigurations.${name}.config;
  hasTimer = cfg: cfg.systemd.timers ? nixlab-longhorn-update;
  off = mkTestLab { overrides.storage.longhorn.autoUpdate = false; };
  # Three masters, with Argo CD and Longhorn.
  ha = mkTestLab {
    overrides = haOverrides // {
      gitops.enable = true;
      storage.enable = true;
    };
  };
  annotations = lab: lab.nixidyEnv.config.applications.longhorn.annotations;
  fluxFile =
    name: labs.flux.nixidyEnv.config.nixidy.extraFiles."flux-apps/Kustomization-${name}.yaml";
  fluxKustomization = builtins.fromJSON (fluxFile "longhorn").text;
  fluxOther = builtins.fromJSON (fluxFile "metallb").text;

  # A stand-in kubectl. Its answers come from $HOME/k: longhorn.json and
  # apps.json (Argo CD's Applications), ks.json, ks-apps.json and repo.json
  # (Flux), setting.json, volumes.json and engines.json (Longhorn). A patch
  # goes to $HOME/k/log; after one, Argo CD's Application is after.json
  # (the sync's outcome), and Flux's Kustomization has handled the request
  # with the outcome in $HOME/k/ready (True, or False: it never answers
  # without it).
  kubectl = pkgs.writeShellScriptBin "kubectl" ''
    k=$HOME/k
    case "$*" in
      "get --raw /readyz") exit 0 ;;
      "-n argocd get applications.argoproj.io longhorn -o json")
        if [ -e "$k/patched" ] && [ -e "$k/after.json" ]; then cat "$k/after.json"; else cat "$k/longhorn.json"; fi ;;
      "-n argocd get applications.argoproj.io apps -o json") cat "$k/apps.json" ;;
      "-n argocd patch applications.argoproj.io longhorn "*)
        echo "patch $(cat)" >>"$k/log"; touch "$k/patched" ;;
      "-n longhorn-system get settings.longhorn.io current-longhorn-version -o json")
        [ -e "$k/setting.json" ] && cat "$k/setting.json" ;;
      "-n longhorn-system get volumes.longhorn.io -o json") cat "$k/volumes.json" ;;
      "-n longhorn-system get engines.longhorn.io -o json") cat "$k/engines.json" ;;
      "-n flux-system get kustomizations.kustomize.toolkit.fluxcd.io longhorn -o json")
        if [ -e "$k/requested" ] && [ -e "$k/ready" ]; then
          jq --arg req "$(cat "$k/requested")" --arg ready "$(cat "$k/ready")" \
            '.status.lastHandledReconcileAt = $req | .status.observedGeneration = .metadata.generation
              | .status.conditions = [{type: "Ready", status: $ready, message: "applied"}]
              | .status.lastAppliedRevision = "k8s-rendered@sha1:new"' "$k/ks.json"
        else cat "$k/ks.json"; fi ;;
      "-n flux-system get kustomizations.kustomize.toolkit.fluxcd.io apps -o json") cat "$k/ks-apps.json" ;;
      "-n flux-system get gitrepositories.source.toolkit.fluxcd.io nixlab -o json") cat "$k/repo.json" ;;
      "-n flux-system patch kustomizations.kustomize.toolkit.fluxcd.io longhorn "*)
        p=''${*: -1}
        echo "patch $p" >>"$k/log"
        req=$(echo "$p" | jq -r '.metadata.annotations["reconcile.fluxcd.io/requestedAt"] // empty')
        [ -z "$req" ] || echo "$req" >"$k/requested" ;;
      *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
    esac
  '';

  tool =
    engine:
    import ../../modules/nixos/cluster/longhorn-update-tool.nix {
      inherit pkgs engine kubectl;
      stateDir = "state";
      metricsDir = "metrics";
      poll = 0;
      timeout = 2;
    };

  # The scenarios: the cluster (a running version, volumes, engines) and the
  # render (a target version) as files for the stand-in.
  setup = ''
    # scenario <running> <target> [<engine>]: a fresh directory, an
    # OutOfSync Longhorn with this target, healthy volumes, nothing running.
    scenario() {
      cd "$TMPDIR"; rm -rf run; mkdir -p run/k; cd run; export HOME=$PWD
      echo "{\"value\": \"$1\"}" >k/setting.json
      ann="{\"nixlab.dev/longhorn-version\": \"$2\", \"nixlab.dev/longhorn-render\": \"digest-$2\"}"
      echo "{\"metadata\": {\"annotations\": $ann}, \"spec\": {\"syncPolicy\": {\"syncOptions\": [\"CreateNamespace=true\"], \"retry\": {\"limit\": -1}}},
        \"status\": {\"sync\": {\"status\": \"OutOfSync\"}, \"operationState\": {\"phase\": \"Succeeded\", \"operation\": {\"initiatedBy\": {\"username\": \"nixlab-bootstrap\"}}}}}" >k/longhorn.json
      jq '.status.sync.status = "Synced" | .status.operationState = {phase: "Succeeded", operation: {initiatedBy: {username: "nixlab-longhorn-update"}}}' \
        k/longhorn.json >k/after.json
      echo '{"status": {"sync": {"status": "Synced", "revision": "abc123"}}}' >k/apps.json
      echo "{\"metadata\": {\"generation\": 3, \"annotations\": $ann}, \"spec\": {\"suspend\": true}, \"status\": {}}" >k/ks.json
      echo '{"status": {"lastAppliedRevision": "k8s-rendered@sha1:abc", "conditions": [{"type": "Ready", "status": "True"}]}}' >k/ks-apps.json
      echo '{"status": {"artifact": {"revision": "k8s-rendered@sha1:abc"}}}' >k/repo.json
      echo True >k/ready
      volumes healthy healthy
      echo '{"items": [{"spec": {"volumeName": "v1", "image": "e:1"}, "status": {"currentImage": "e:1", "rebuildStatus": {}}}]}' >k/engines.json
    }
    # volumes <robustness>...: one attached volume each.
    volumes() {
      local i=0 items=""
      for r in "$@"; do
        i=$((i + 1)); items="$items''${items:+,}{\"metadata\": {\"name\": \"v$i\"}, \"status\": {\"state\": \"attached\", \"robustness\": \"$r\"}}"
      done
      echo "{\"items\": [$items]}" >k/volumes.json
    }
    argocd() { timeout 60 ${lib.getExe (tool "argocd")} >out 2>&1; }
    flux() { timeout 60 ${lib.getExe (tool "flux")} >out 2>&1; }
    # (Each step runs in a subshell: a follow-up step goes back to it.)
    again() { cd "$TMPDIR/run"; export HOME=$PWD; }
    status() { cat state/status; }
    synced() { grep -q '^patch .*"revision":"abc123"' k/log; }
    metric() { grep -qF "nixlab_longhorn_update{state=\"$1\",reason=\"$2\"} 1" metrics/longhorn-update.prom; }
  '';
in
{
  # Which master runs it, and what the render says.
  longhorn-update-placement = expect "longhorn-update-placement" [
    (is (hasTimer (master labs.default)) "the master runs the gated sync (timer)")
    (is (
      (master labs.default).systemd.services.nixlab-longhorn-update.environment.KUBECONFIG
      == "/etc/rancher/k3s/k3s.yaml"
    ) "with the master's kubeconfig")
    (is (!(hasTimer (cfgOf labs.default "tworker"))) "not a worker")
    (is (hasTimer (master labs.flux)) "with Flux too")
    (is (!(hasTimer (master off))) "storage.longhorn.autoUpdate = false: none")
    (is (!(hasTimer (master labs.local-storage))) "without Longhorn: none")
    (is (
      lib.length (lib.filter (n: hasTimer (cfgOf ha n)) (lib.attrNames ha.nixosConfigurations)) == 1
    ) "three masters: only one runs it (the primary)")
    (is (lib.elem "/var/lib/nixlab-longhorn-update" (
      map (d: d.directory or d) (master labs.default).environment.persistence."/persist".directories
    )) "its state survives reboots (impermanence)")
    (is (
      (annotations labs.default)."nixlab.dev/longhorn-version" == longhornVersion
    ) "the render says Longhorn's version (the manager's chart label)")
    (is (
      builtins.stringLength (annotations labs.default)."nixlab.dev/longhorn-render" == 16
    ) "and a digest of its objects")
    (is (
      annotations off == annotations labs.default
    ) "the same with autoUpdate off (the render doesn't change)")
    (is
      (
        let
          images = import ../../lib/images.nix { inherit lib; };
          inherit (labs.default.nixidyEnv.config.applications.longhorn) objects;
          digestOf = os: builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON os));
          pinned = map (o: if images.hasImages o then images.pinChartImages o else o) objects;
        in
        (annotations labs.default)."nixlab.dev/longhorn-render" == digestOf pinned && pinned != objects
      )
      "the digest is of the objects with their images as deployed (pinned by digest): a change to the pinning alone is a new render"
    )
    (is (
      fluxKustomization.metadata.annotations."nixlab.dev/longhorn-version" == longhornVersion
      && fluxKustomization.spec.suspend
    ) "Flux: on the suspended Kustomization")
    (is (!(fluxOther.metadata ? annotations)) "Flux: other Kustomizations get none")
  ];

  # The decision and the sync, against the stand-in.
  longhorn-update-gate = testLib.mkSandboxTest {
    name = "longhorn-update-gate";
    runtimeInputs = [
      kubectl
      pkgs.jq
    ];
    inherit setup;
    steps = [
      {
        desc = "healthy volumes, one minor version up: it syncs, to the revision of \"apps\"";
        succeed = ''
          scenario v1.12.2 v1.13.0; argocd || { cat out; false; }
          synced && grep -q '"username":"nixlab-longhorn-update"' k/log
          status | grep -q '^applied synced' && metric applied synced
        '';
      }
      {
        desc = "...with the app's sync options, a few retries (not its endless ones)";
        succeed = ''again; grep -q '"syncOptions":\["CreateNamespace=true"\]' k/log && grep -q '"limit":3' k/log'';
      }
      {
        desc = "...and not again for the same render";
        succeed = ''
          again; rm k/log k/patched; argocd; [ ! -e k/log ] && status | grep -q '^applied synced'
        '';
      }
      {
        desc = "a patch release: it syncs";
        succeed = "scenario v1.13.0 v1.13.1; argocd; synced && metric applied synced";
      }
      {
        desc = "the same version (changed settings): it syncs";
        succeed = "scenario v1.13.0 v1.13.0; argocd; synced";
      }
      {
        desc = "two minor versions up: held (minor-skip), no sync";
        succeed = ''
          scenario v1.11.3 v1.13.0; argocd; [ ! -e k/log ]
          status | grep -q '^held minor-skip v1.11.3 is running' && metric held minor-skip
        '';
      }
      {
        desc = "a major version change: held";
        succeed = "scenario v1.13.0 v2.0.0; argocd; [ ! -e k/log ] && metric held major";
      }
      {
        desc = "a downgrade: held";
        succeed = "scenario v1.13.1 v1.13.0; argocd; [ ! -e k/log ] && metric held downgrade";
      }
      {
        desc = "a degraded volume: held, naming it";
        succeed = ''
          scenario v1.12.0 v1.13.0; volumes healthy degraded; argocd; [ ! -e k/log ]
          status | grep -q '^held volumes-degraded v2 (degraded)' && metric held volumes-degraded
        '';
      }
      {
        desc = "a detached volume (robustness unknown) doesn't hold it";
        succeed = ''
          scenario v1.12.0 v1.13.0
          echo '{"items": [{"metadata": {"name": "v1"}, "status": {"state": "detached", "robustness": "unknown"}}]}' >k/volumes.json
          argocd; synced
        '';
      }
      {
        desc = "a rebuild running: held";
        succeed = ''
          scenario v1.12.0 v1.13.0
          echo '{"items": [{"spec": {"volumeName": "v1", "image": "e:1"}, "status": {"currentImage": "e:1", "rebuildStatus": {"r": {"progress": 40}}}}]}' >k/engines.json
          argocd; [ ! -e k/log ] && metric held rebuilding
        '';
      }
      {
        desc = "an engine upgrade running: held";
        succeed = ''
          scenario v1.12.0 v1.13.0
          echo '{"items": [{"spec": {"volumeName": "v1", "image": "e:2"}, "status": {"currentImage": "e:1"}}]}' >k/engines.json
          argocd; [ ! -e k/log ] && metric held engine-upgrade
        '';
      }
      {
        desc = "Longhorn's volumes can't be read: held, never taken for healthy";
        succeed = "scenario v1.12.0 v1.13.0; rm k/volumes.json; argocd; [ ! -e k/log ] && metric held unreadable";
      }
      {
        desc = "no running version (Longhorn not installed): held";
        succeed = "scenario v1.12.0 v1.13.0; rm k/setting.json; argocd; [ ! -e k/log ] && metric held not-installed";
      }
      {
        desc = "in sync: nothing to do (applied in-sync)";
        succeed = ''
          scenario v1.13.0 v1.13.0; jq '.status.sync.status = "Synced"' k/longhorn.json >k/l && mv k/l k/longhorn.json
          argocd; [ ! -e k/log ] && metric applied in-sync
        '';
      }
      {
        desc = "\"apps\" not synced yet: pending, no sync (its annotations may be old)";
        succeed = ''
          scenario v1.12.0 v1.13.0; echo '{"status": {"sync": {"status": "OutOfSync"}}}' >k/apps.json
          argocd; [ ! -e k/log ] && metric pending waiting-for-apps
        '';
      }
      {
        desc = "a sync already running: pending, left alone";
        succeed = ''
          scenario v1.12.0 v1.13.0; jq '.status.operationState.phase = "Running"' k/longhorn.json >k/l && mv k/l k/longhorn.json
          argocd; [ ! -e k/log ] && metric pending operation-running
        '';
      }
      {
        desc = "a render from before the annotations: pending";
        succeed = ''
          scenario v1.12.0 v1.13.0; jq '.metadata.annotations = {}' k/longhorn.json >k/l && mv k/l k/longhorn.json
          argocd; [ ! -e k/log ] && metric pending waiting-for-render
        '';
      }
      {
        desc = "a failed sync: failed, with Argo CD's message";
        succeed = ''
          scenario v1.12.0 v1.13.0
          jq '.status.operationState.phase = "Failed" | .status.operationState.message = "one or more objects failed"' k/after.json >k/a && mv k/a k/after.json
          argocd; synced && metric failed sync-failed && status | grep -q 'one or more objects failed'
        '';
      }
      {
        desc = "...not retried for the same render";
        succeed = "again; rm k/log k/patched; argocd; [ ! -e k/log ] && metric failed sync-failed";
      }
      {
        desc = "...but for a new one";
        succeed = ''
          again; rm k/after.json
          jq '.metadata.annotations["nixlab.dev/longhorn-render"] = "digest-2"' k/longhorn.json >k/l && mv k/l k/longhorn.json
          jq '.status.sync.status = "Synced" | .status.operationState = {phase: "Succeeded", operation: {initiatedBy: {username: "nixlab-longhorn-update"}}}' \
            k/longhorn.json >k/after.json
          argocd; synced && metric applied synced
        '';
      }
      {
        desc = "a sync that never finishes: failed (timeout)";
        succeed = "scenario v1.12.0 v1.13.0; rm k/after.json; argocd; metric failed timeout";
      }
      {
        desc = "held since: kept while held (a new reason too), reset by another state";
        succeed = ''
          scenario v1.11.0 v1.13.0; mkdir -p state; echo "held 1000" >state/since
          argocd; grep -q '^nixlab_longhorn_update_since_timestamp_seconds 1000$' metrics/longhorn-update.prom
          volumes degraded; echo '{"value": "v1.12.0"}' >k/setting.json; argocd
          metric held volumes-degraded && grep -q ' 1000$' state/since
          volumes healthy; argocd; metric applied synced && ! grep -q ' 1000$' state/since
        '';
      }
      {
        desc = "Flux: one minor version up: resumed for one reconcile, then suspended again";
        succeed = ''
          scenario v1.12.0 v1.13.0; flux || { cat out; false; }
          head -1 k/log | grep -q '"suspend":false' && head -1 k/log | grep -q 'reconcile.fluxcd.io/requestedAt'
          tail -1 k/log | grep -q '"suspend":true' && metric applied synced
        '';
      }
      {
        desc = "...and not again for the same render (applied)";
        succeed = "again; rm k/log; flux; [ ! -e k/log ] && metric applied in-sync";
      }
      {
        desc = "Flux: the bootstrap's record of the render it applied counts as applied";
        succeed = ''
          scenario v1.12.0 v1.13.0; mkdir -p state; echo "digest-v1.13.0 applied bootstrap" >state/last
          flux; [ ! -e k/log ] && metric applied in-sync
        '';
      }
      {
        desc = "Flux: two minor versions up: held, never resumed";
        succeed = "scenario v1.11.0 v1.13.0; flux; [ ! -e k/log ] && metric held minor-skip";
      }
      {
        desc = "Flux: \"apps\" hasn't applied the source's revision: pending";
        succeed = ''
          scenario v1.12.0 v1.13.0; echo '{"status": {"artifact": {"revision": "k8s-rendered@sha1:newer"}}}' >k/repo.json
          flux; [ ! -e k/log ] && metric pending waiting-for-apps
        '';
      }
      {
        desc = "Flux: a reconcile that fails: failed, suspended again";
        succeed = ''
          scenario v1.12.0 v1.13.0; echo False >k/ready
          flux; metric failed sync-failed && tail -1 k/log | grep -q '"suspend":true'
        '';
      }
      {
        desc = "Flux: a reconcile Flux never takes up: pending (tried again), suspended again";
        succeed = ''
          scenario v1.12.0 v1.13.0; rm k/ready
          flux; metric pending interrupted && tail -1 k/log | grep -q '"suspend":true' && [ ! -e state/last ]
        '';
      }
    ];
  };

  # Its alerts, with promtool.
  longhorn-update-rules = promtoolRules "longhorn-update-rules" {
    suites = [
      {
        rules = import ../../modules/core/monitoring/rules.nix;
        tests = import ../promtool/longhorn-update-rules-test.nix;
      }
    ];
  };

  # The bootstraps' first Longhorn sync: checked, retried, and finished by a
  # later run when an earlier one stopped before it. A stand-in kubectl:
  # $HOME/k/apps-exists (the root object is there), app-<n>.json (Argo CD's
  # Longhorn Application at its n-th read; the last one keeps answering),
  # running-before (Longhorn's manager ran before this run), starts (it
  # starts once applied).
  longhorn-first-sync =
    let
      kube = pkgs.writeShellScriptBin "kubectl" ''
        k=$HOME/k
        echo "$*" >>"$k/log"
        nth() { n=$2; while [ "$n" -gt 1 ] && [ ! -e "$k/$1-$n.json" ]; do n=$((n - 1)); done; cat "$k/$1-$n.json"; }
        case "$*" in
          *"get --raw /readyz"*) exit 0 ;;
          *"get applications.argoproj.io apps"* | *"get kustomizations.kustomize.toolkit.fluxcd.io apps"*)
            [ -e "$k/apps-exists" ] ;;
          *"get applications.argoproj.io longhorn -o json"*)
            n=$(( $(cat "$k/reads" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$k/reads"
            nth app "$n" ;;
          *"patch applications.argoproj.io longhorn"*) cat >/dev/null; echo patched >>"$k/patches" ;;
          *"get settings.longhorn.io current-longhorn-version"*) [ -e "$k/running-before" ] ;;
          *"wait --for=create settings.longhorn.io/current-longhorn-version"*) [ -e "$k/starts" ] ;;
          wait*) exit 0 ;;
          *"create namespace"*) echo "apiVersion: v1" ;;
          *" -f -"* | *"/dev/stdin"*) cat >/dev/null ;;
        esac
        # (Exits with the answer's status: 0 for what isn't listed.)
      '';
      scriptOf =
        lab: service:
        pkgs.writeText service (
          # (Without its waits: the stand-in answers at once.)
          lib.replaceStrings [ "sleep 10" "sleep 5" ] [ "sleep 0" "sleep 0" ]
            (master lab).systemd.services.${service}.script
        );
      argocd = scriptOf labs.default "argocd-bootstrap";
      flux = scriptOf labs.flux "flux-bootstrap";
      synced = ''{"status": {"sync": {"status": "Synced"}, "health": {"status": "Progressing"}, "history": [{"id": 0}]}}'';
      outOfSync = ''{"status": {"sync": {"status": "OutOfSync"}, "health": {"status": "Missing"}}}'';
      failed = ''{"status": {"sync": {"status": "OutOfSync"}, "health": {"status": "Missing"}, "operationState": {"phase": "Failed"}}}'';
      running = ''{"status": {"sync": {"status": "OutOfSync"}, "health": {"status": "Missing"}, "operationState": {"phase": "Running"}}}'';
    in
    testLib.mkSandboxTest {
      name = "longhorn-first-sync";
      runtimeInputs = [
        kube
        pkgs.jq
      ];
      setup = ''
        fresh() { cd "$TMPDIR"; rm -rf b; mkdir -p b/k; cd b; export HOME=$PWD; }
        boot() { timeout 120 bash -e "$1" >out 2>&1; }
      '';
      steps = [
        {
          desc = "Argo CD: a fresh cluster: syncs Longhorn, and waits until it's synced";
          succeed = ''
            fresh
            echo '${outOfSync}' >k/app-1.json; echo '${running}' >k/app-2.json; echo '${synced}' >k/app-3.json
            boot ${argocd} || { cat out; false; }
            [ "$(wc -l <k/patches)" = 1 ] && grep -q 'Longhorn is synced' out && grep -q '^Done' out
          '';
        }
        {
          desc = "Argo CD: a failed sync is started again";
          succeed = ''
            fresh
            echo '${outOfSync}' >k/app-1.json; echo '${failed}' >k/app-2.json; echo '${synced}' >k/app-3.json
            boot ${argocd} || { cat out; false; }
            [ "$(wc -l <k/patches)" = 2 ]
          '';
        }
        {
          desc = "Argo CD: \"apps\" there but Longhorn never synced (a bootstrap that stopped): syncs it now";
          succeed = ''
            fresh; touch k/apps-exists
            echo '${outOfSync}' >k/app-1.json; echo '${outOfSync}' >k/app-2.json; echo '${synced}' >k/app-3.json
            boot ${argocd} || { cat out; false; }
            [ "$(wc -l <k/patches)" -ge 1 ] && grep -q 'Syncing Longhorn for the first time' out && grep -q 'already bootstrapped' out
            ! grep -q 'Installing Argo CD' out
          '';
        }
        {
          desc = "Argo CD: \"apps\" there and Longhorn synced before: nothing to do";
          succeed = ''
            fresh; touch k/apps-exists; echo '${synced}' >k/app-1.json
            boot ${argocd} || { cat out; false; }
            [ ! -e k/patches ] && ! grep -q 'Syncing Longhorn' out && grep -q 'already bootstrapped' out
          '';
        }
        {
          desc = "Flux: a fresh cluster: applies Longhorn, and waits for its manager";
          succeed = ''
            fresh; touch k/starts
            boot ${flux} || { cat out; false; }
            grep -q 'Longhorn is running' out && grep -q '^Done' out
            grep -q 'wait --for=create settings.longhorn.io/current-longhorn-version' k/log
          '';
        }
        {
          desc = "Flux: a manager that never starts: the bootstrap fails (the unit tries again)";
          succeed = ''
            fresh
            if boot ${flux}; then false; fi
            grep -q "manager hasn't started" out && ! grep -q '^Done' out
          '';
        }
        {
          desc = "Flux: \"apps\" there but Longhorn never ran: applies it now";
          succeed = ''
            fresh; touch k/apps-exists k/starts
            boot ${flux} || { cat out; false; }
            grep -q 'Installing Longhorn for the first time' out && grep -q 'Longhorn is running' out
            ! grep -q 'Installing Flux' out
          '';
        }
        {
          desc = "Flux: \"apps\" there and Longhorn running: nothing to do";
          succeed = ''
            fresh; touch k/apps-exists k/running-before
            boot ${flux} || { cat out; false; }
            ! grep -q 'Installing Longhorn' out && grep -q 'already bootstrapped' out
          '';
        }
      ];
    };
}
