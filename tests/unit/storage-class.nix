# A volume whose storage class the render changes (longhorn.enable turned
# on or off): Kubernetes can't change a bound claim's class, so its app
# can't sync. The masters' nixlab-changed-storage-classes says so, with how
# to move it, in the journal and as a metric (VolumeStorageClassChanged);
# `nixlab restore <claim> --storage-class <class>` moves it (backed up with
# its apps stopped, recreated on the class, restored). Run against stand-in
# kubectls; the alert with promtool.
{
  expect,
  is,
  labs,
  lib,
  master,
  pkgs,
  testLib,
}:

let
  pvc = ns: name: class: {
    apiVersion = "v1";
    kind = "PersistentVolumeClaim";
    metadata = {
      inherit name;
      namespace = ns;
    };
    spec = {
      accessModes = [ "ReadWriteOnce" ];
      storageClassName = class;
      resources.requests.storage = "1Gi";
    };
  };
  # The render: every claim on longhorn now.
  render = pkgs.linkFarm "render" (
    map
      (o: {
        name = "${o.metadata.namespace}/PersistentVolumeClaim-${o.metadata.name}.yaml";
        path = pkgs.writeText "${o.metadata.name}.yaml" (builtins.toJSON o);
      })
      [
        (pvc "myapp" "myapp-data" "longhorn")
        (pvc "myapp" "myapp-db-dumps" "longhorn")
        (pvc "same" "same-data" "longhorn")
        (pvc "new" "new-data" "longhorn")
        (pvc "down" "down-data" "longhorn")
      ]
  );
  # The cluster: myapp's two on local-path (its data backed up, its dumps
  # not), one already on longhorn, one not there yet, one not answering.
  checkKubectl = pkgs.writeShellScriptBin "kubectl" ''
    case "$*" in
      "get --raw /readyz") [ ! -e "$HOME/api-down" ] ;;
      *"-n myapp get persistentvolumeclaim "*) echo local-path ;;
      *"-n same get persistentvolumeclaim "*) echo longhorn ;;
      *"-n new get persistentvolumeclaim "*) ;;
      *"-n down get persistentvolumeclaim "*) echo "connection refused" >&2; exit 1 ;;
      "-n myapp get replicationsource myapp-data") ;;
      *"get replicationsource"*) exit 1 ;;
      *) echo "$*" >> "$HOME/unexpected" ;;
    esac
  '';
  check =
    metricsDir:
    import ../../modules/nixos/cluster/changed-storage-classes.nix {
      inherit pkgs render metricsDir;
      kubectl = checkKubectl;
    };

  # nixlab restore --storage-class's cluster: myapp/myapp-data on
  # local-path ($HOME/class), used by the Deployment myapp (Argo CD's).
  # Every call goes to $HOME/calls; created objects to $HOME/created.
  restoreKubectl = pkgs.writeShellScriptBin "kubectl" ''
    k=$HOME
    echo "$*" >> "$k/calls"
    case "$*" in
      "-n myapp get replicationsource myapp-data") ;;
      *"get persistentvolumeclaim myapp-data -o jsonpath={.spec.storageClassName}") cat "$k/class" ;;
      *"get persistentvolumeclaim myapp-data -o json") cat <<'J'
    {"apiVersion": "v1", "kind": "PersistentVolumeClaim",
     "metadata": {"name": "myapp-data", "namespace": "myapp", "uid": "u1", "resourceVersion": "7", "creationTimestamp": "2026-01-01T00:00:00Z",
       "finalizers": ["kubernetes.io/pvc-protection"],
       "labels": {"app.kubernetes.io/name": "myapp"},
       "annotations": {"argocd.argoproj.io/tracking-id": "myapp:/PersistentVolumeClaim:myapp/myapp-data", "pv.kubernetes.io/bind-completed": "yes", "volume.kubernetes.io/selected-node": "n1", "volume.kubernetes.io/storage-provisioner": "rancher.io/local-path"}},
     "spec": {"accessModes": ["ReadWriteOnce"], "storageClassName": "local-path", "volumeName": "pvc-1", "resources": {"requests": {"storage": "1Gi"}}},
     "status": {"phase": "Bound"}}
    J
        ;;
      "-n myapp get deployments,statefulsets,replicasets,pods -o json") cat <<'J'
    {"items": [
      {"kind": "Deployment", "metadata": {"name": "myapp", "annotations": {"argocd.argoproj.io/tracking-id": "myapp:apps/Deployment:myapp/myapp"}},
       "spec": {"replicas": 1, "template": {"spec": {"volumes": [{"name": "d", "persistentVolumeClaim": {"claimName": "myapp-data"}}]}}}}
    ]}
    J
        ;;
      *"get pods -o json"*) echo '{"items": []}' ;;
      *"get application myapp -o jsonpath"*) ;;
      *"get application myapp"*) ;;
      # The backup: the trigger it's given is the one it reports done.
      *"patch replicationsource myapp-data --type merge -p {\"spec\":{\"trigger\""*)
        echo "$*" | sed -n 's/.*"manual":"\([^"]*\)".*/\1/p' > "$k/backup-trigger" ;;
      *"get replicationsource myapp-data -o jsonpath={.status.lastManualSync}") cat "$k/backup-trigger" ;;
      *"jsonpath={.status.lastSyncStartTime}") echo 2999-01-01T00:00:00Z ;;
      *"jsonpath={.status.latestMoverStatus.result}") echo Successful ;;
      *"get replicationdestination restore-myapp-data -o jsonpath={.status.lastManualSync}") sed -n 's/.*manual: "\(.*\)".*/\1/p' "$k/applied" ;;
      "create -f -") cat > "$k/created" ;;
      "apply -f -") cat >> "$k/applied" ;;
      *jsonpath*) ;;
    esac
    exit 0
  '';
  inherit
    (import ../../modules/nixos/cluster/app-backups-tools.nix {
      inherit pkgs;
      kubectl = restoreKubectl;
    })
    restore
    ;

  unitOf = lab: (master lab).systemd.services.nixlab-changed-storage-classes or null;
  timerOf = lab: (master lab).systemd.timers.nixlab-changed-storage-classes or null;
in
{
  changed-storage-classes = testLib.mkSandboxTest {
    name = "changed-storage-classes";
    runtimeInputs = [
      (check "metrics")
      pkgs.coreutils
      pkgs.gnugrep
    ];
    setup = "cd $HOME";
    steps = [
      {
        desc = "it runs, and explains each claim on another class than the render's";
        succeed = "nixlab-changed-storage-classes > out && grep -q 'PersistentVolumeClaim myapp/myapp-data is on local-path, the render says longhorn' out && grep -q 'myapp/myapp-db-dumps is on local-path' out";
      }
      {
        desc = "a backed-up one: move it with nixlab restore --storage-class";
        succeed = "grep 'myapp/myapp-data is' out | grep -q 'from your machine: nixlab restore --storage-class longhorn myapp/myapp-data'";
      }
      {
        desc = "one without backups: turn them on first, or delete it if its data doesn't matter";
        succeed = "grep 'myapp/myapp-db-dumps is' out | grep -q 'no per-app backups' && grep 'myapp/myapp-db-dumps is' out | grep -q 'kubectl -n myapp delete persistentvolumeclaim myapp-db-dumps'";
      }
      {
        desc = "nothing about one on the render's class, one not there yet, one not answering; it never changes anything";
        succeed = "[ \"$(grep -c '^PersistentVolumeClaim' out)\" = 2 ] && ! grep -q 'same/\\|new/\\|down/' out && [ ! -e unexpected ]";
      }
      {
        desc = "the metric: one series per moved claim, whether it's backed up";
        succeed = ''
          grep -qx 'nixlab_volume_storage_class_changed{pvc_namespace="myapp",pvc="myapp-data",have="local-path",want="longhorn",backed_up="true"} 1' metrics/storage-classes.prom &&
          grep -qx 'nixlab_volume_storage_class_changed{pvc_namespace="myapp",pvc="myapp-db-dumps",have="local-path",want="longhorn",backed_up="false"} 1' metrics/storage-classes.prom &&
          [ "$(grep -c '^nixlab_' metrics/storage-classes.prom)" = 2 ]
        '';
      }
      {
        desc = "the API down: the last answer is kept";
        succeed = "touch api-down && cp metrics/storage-classes.prom before && nixlab-changed-storage-classes > out-down && grep -q \"isn't answering\" out-down && cmp before metrics/storage-classes.prom && rm api-down";
      }
    ];
  };

  # Without monitoring, no metrics: the journal only.
  changed-storage-classes-no-metrics = testLib.mkSandboxTest {
    name = "changed-storage-classes-no-metrics";
    runtimeInputs = [
      (check "")
      pkgs.coreutils
      pkgs.gnugrep
    ];
    setup = "cd $HOME";
    steps = [
      {
        desc = "it explains, and writes no metrics";
        succeed = "nixlab-changed-storage-classes > $TMPDIR/out && grep -q 'myapp/myapp-data is on local-path' $TMPDIR/out && [ -z \"$(ls -A)\" ]";
      }
    ];
  };

  changed-storage-classes-unit = expect "changed-storage-classes-unit" [
    (is (
      unitOf labs.default != null
      && lib.hasInfix "nixlab-changed-storage-classes" (unitOf labs.default).serviceConfig.ExecStart
      && lib.elem "timers.target" (timerOf labs.default).wantedBy
      && (timerOf labs.default).timerConfig.OnUnitInactiveSec == "15min"
    ) "on the master: at boot and every 15 minutes, so a moved volume clears")
  ];

  storage-class-restore = testLib.mkSandboxTest {
    name = "storage-class-restore";
    runtimeInputs = [
      restore
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
    ];
    setup = "cd $HOME; echo local-path > class; touch calls applied";
    steps = [
      {
        desc = "not with --as-of (it moves the volume as it is now)";
        succeed = "! nixlab-restore myapp/myapp-data --storage-class longhorn --as-of 2026-01-01T00:00:00Z --yes 2>err && grep -q 'not with --as-of' err";
      }
      {
        desc = "it moves the volume";
        succeed = ": > calls; nixlab-restore myapp/myapp-data --storage-class longhorn --yes > out && grep -q 'Moving myapp/myapp-data from local-path to longhorn' out";
      }
      {
        desc = "in order: its app stopped (Argo CD paused), backed up, deleted, created anew, restored, its app started again";
        succeed = ''
          line() { grep -n -- "$1" calls | head -1 | cut -d: -f1; }
          stop=$(line '^-n myapp scale deployment/myapp --replicas=0$')
          backup=$(line 'patch replicationsource myapp-data --type merge -p {"spec":{"trigger"')
          delete=$(line '^-n myapp delete persistentvolumeclaim myapp-data --wait=true')
          create=$(line '^create -f -$')
          rd=$(line '^apply -f -$')
          start=$(line '^-n myapp scale deployment/myapp --replicas=1$')
          [ -n "$stop" ] && [ -n "$start" ] && grep -q 'annotate application myapp argocd.argoproj.io/skip-reconcile=true' calls &&
          [ "$stop" -lt "$backup" ] && [ "$backup" -lt "$delete" ] && [ "$delete" -lt "$create" ] && [ "$create" -lt "$rd" ] && [ "$rd" -lt "$start" ]
        '';
      }
      {
        desc = "the new claim: the same, on longhorn, without what binding added";
        succeed = ''
          [ "$(jq -r .spec.storageClassName created)" = longhorn ] &&
          [ "$(jq -r '.metadata.annotations["argocd.argoproj.io/tracking-id"]' created)" = "myapp:/PersistentVolumeClaim:myapp/myapp-data" ] &&
          [ "$(jq -r '.metadata.labels["app.kubernetes.io/name"]' created)" = myapp ] &&
          [ "$(jq -c '[.status, .spec.volumeName, .metadata.uid, .metadata.resourceVersion, .metadata.finalizers, .metadata.annotations["pv.kubernetes.io/bind-completed"], .metadata.annotations["volume.kubernetes.io/selected-node"]] | map(select(. != null))' created)" = "[]" ]
        '';
      }
      {
        desc = "restored into it from that backup (the latest), replacing";
        succeed = "grep -q 'destinationPVC: myapp-data' applied && grep -q 'enableFileDeletion: true' applied && ! grep -q restoreAsOf applied";
      }
      {
        desc = "already on that class: nothing to move, nothing stopped";
        succeed = "echo longhorn > class; : > calls; nixlab-restore myapp/myapp-data --storage-class longhorn --yes > out2 && grep -q 'on longhorn already' out2 && ! grep -q 'scale\\|delete\\|create' calls";
      }
    ];
  };

  storage-class-rules =
    pkgs.runCommand "storage-class-rules"
      {
        nativeBuildInputs = [ pkgs.prometheus.cli ];
        rules = builtins.toJSON (import ../../modules/core/monitoring/rules.nix);
        tests = builtins.toJSON (import ../promtool/storage-class-rules-test.nix);
        passAsFile = [
          "rules"
          "tests"
        ];
      }
      ''
        cp "$rulesPath" rules.yaml; cp "$testsPath" tests.yaml
        promtool test rules tests.yaml
        touch $out
      '';
}
