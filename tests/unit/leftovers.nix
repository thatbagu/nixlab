# What a removed app leaves behind (docs/troubleshooting.md, "After removing
# an app"): the render's marks (Argo CD's IgnoreExtraneous next to every
# Prune=false, nixlab's labels on namespaces and volumes), the primary
# master's tidying up (modules/nixos/cluster/leftovers.nix) against a
# stand-in cluster, the backup maintenance's removed apps' repositories,
# Pi-hole's stale records, and the alerts.
{
  pkgs,
  lib,
  labs,
  master,
  typedVars,
  expect,
  is,
  promtoolRules,
  testLib,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  marks = import ../../lib/cluster/leftovers.nix;
  now = 1000000000;
  day = 86400;

  # A stand-in kubectl over JSON files ($HOME/cluster/<kind>.json): get
  # (namespace, label selector, name; -o json or jsonpath names), and every
  # other verb logged to $HOME/calls (apply's input to $HOME/applied).
  # $HOME/fail-<kind> makes a get of that kind fail. exec: Pi-hole's API
  # ($HOME/pihole.json for GET; a DELETE logged with its path).
  kubectl = pkgs.writeShellScriptBin "kubectl" ''
    echo "kubectl $*" >> "$HOME/calls"
    ns="" all=0 sel="" out="" args=() rest=()
    while [ $# -gt 0 ]; do
      case "$1" in
        -n) ns=$2; shift ;;
        -A) all=1 ;;
        -l) sel=$2; shift ;;
        -o) out=$2; shift ;;
        -c|--field-selector) shift ;;
        --field-selector=*|--wait=*|--ignore-not-found|--overwrite) ;;
        -f) shift ;;
        --) shift; rest=("$@"); break ;;
        *) args+=("$1") ;;
      esac
      shift
    done
    case "''${args[0]}" in
      get)
        kind=''${args[1]%%.*} name=''${args[2]:-}
        [ ! -e "$HOME/fail-$kind" ] || exit 1
        src=$(cat "$HOME/cluster/$kind.json" 2>/dev/null || echo '{"items": []}')
        items=$(${pkgs.jq}/bin/jq -c --arg ns "$ns" --argjson all "$all" --arg sel "$sel" '
          [.items[] | select($all == 1 or $ns == "" or .metadata.namespace == $ns)
           | select($sel == "" or (($sel | split("=")) as [$k, $v] | .metadata.labels[$k] == $v))]' <<<"$src")
        if [ -n "$name" ]; then
          ${pkgs.jq}/bin/jq -e --arg n "$name" 'first(.[] | select(.metadata.name == $n))' <<<"$items" || exit 1
        elif [[ "$out" == jsonpath* ]]; then
          ${pkgs.jq}/bin/jq -r '[.[].metadata.name] | join(" ")' <<<"$items"
        else
          ${pkgs.jq}/bin/jq -c '{items: .}' <<<"$items"
        fi
        ;;
      apply) cat >> "$HOME/applied" ;;
      exec)
        # sh -c <script> sh <method> <path>...
        method=''${rest[4]}
        if [ "$method" = GET ]; then cat "$HOME/pihole.json"; else
          for p in "''${rest[@]:5}"; do echo "$method $p" >> "$HOME/pihole-calls"; done
        fi
        ;;
    esac
    exit 0
  '';

  # Pi-hole's pod, Running; ready: "True" or "False" (a fresh one building
  # its blocklists).
  piholePod =
    ready:
    builtins.toJSON {
      items = [
        {
          metadata = {
            namespace = "pihole-system";
            name = "pihole-0";
            labels.app = "pihole";
          };
          status = {
            phase = "Running";
            conditions = [
              {
                type = "Ready";
                status = ready;
              }
            ];
          };
        }
      ];
    };

  toolsWith =
    args:
    import ../../modules/nixos/cluster/leftovers-tool.nix (
      {
        inherit pkgs lib kubectl;
        nixlab = import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        };
        rendered = {
          apps = [
            "pihole"
            "nixlab-secrets"
          ];
          namespaces = [
            "pihole-system"
            "rendered-ns"
          ];
        };
        engine = "argocd";
        volumes = {
          delete = false;
          afterDays = 14;
        };
      }
      // args
    );
  plain = toolsWith { };
  deleting = toolsWith {
    volumes = {
      delete = true;
      afterDays = 14;
    };
    finalBackup = {
      repoBase = "s3:s3.example/bucket/volsync";
      mover = {
        copyMethod = "Clone";
        retain.daily = 7;
      };
    };
  };
  noBackups = toolsWith {
    volumes = {
      delete = true;
      afterDays = 14;
    };
  };
  longhornWith =
    delete: immutable:
    toolsWith {
      longhornBackups = {
        inherit delete immutable;
        afterDays = 30;
      };
    };

  ns = name: labels: annotations: {
    metadata = { inherit name labels annotations; };
  };
  ours = marks.namespaceLabels;
  since = t: { ${marks.sinceAnnotation} = toString t; };
  pvc = namespace: name: app: annotations: {
    metadata = {
      inherit namespace name annotations;
      labels = lib.optionalAttrs (app != null) { ${marks.appLabel} = app; };
    };
    status.capacity.storage = "5Gi";
  };
  pod = namespace: claims: {
    metadata = {
      inherit namespace;
      name = "p";
    };
    spec.volumes = map (c: { persistentVolumeClaim.claimName = c; }) claims;
  };
  cluster = {
    namespaces.items = [
      # Unused, seen for the first time; unused for two days; with a pod;
      # with a volume; kept by its owner; rendered; an app the GitOps
      # controller still runs; Kubernetes' own (Argo CD may label one); not
      # nixlab's.
      (ns "gone-ns" ours { })
      (ns "old-ns" ours (since (now - 2 * day)))
      (ns "busy-ns" ours (since (now - 2 * day)))
      (ns "pvc-ns" ours (since (now - 2 * day)))
      (ns "kept-ns" ours (since (now - 2 * day) // { ${marks.keepAnnotation} = "true"; }))
      (ns "rendered-ns" ours (since (now - 2 * day)))
      (ns "newer-ns" ours (since (now - 2 * day)))
      (ns "kube-system" ours (since (now - 2 * day)))
      (ns "foreign-ns" { } (since (now - 2 * day)))
    ];
    crd.items = [ { metadata.name = "applications.argoproj.io"; } ];
    applications.items = [
      {
        metadata = {
          namespace = "argocd";
          name = "newer-app";
        };
        spec.destination.namespace = "newer-ns";
      }
    ];
    pods.items = [
      (pod "busy-ns" [ ])
      (pod "used" [ "data" ])
    ];
    persistentvolumeclaims.items = [
      # A removed app's, 15 days on; seen for the first time; with a pod;
      # an app that's rendered; one the GitOps controller still runs; kept;
      # not nixlab's.
      (pvc "pvc-ns" "data" "removed" (since (now - 15 * day)))
      (pvc "gone" "fresh" "removed" { })
      (pvc "used" "data" "removed" (since (now - 15 * day)))
      (pvc "pihole-system" "pihole" "pihole" (since (now - 15 * day)))
      (pvc "newer-ns" "data" "newer-app" { })
      (pvc "kept" "data" "removed" (since (now - 15 * day) // { ${marks.keepAnnotation} = "true"; }))
      (pvc "foreign" "data" null (since (now - 15 * day)))
    ];
    secrets.items = [
      {
        metadata = {
          namespace = "pihole-system";
          name = "volsync-pihole";
        };
        data = {
          RESTIC_REPOSITORY = "x";
          RESTIC_PASSWORD = "cA==";
          AWS_ACCESS_KEY_ID = "aw==";
        };
      }
    ];
    volumes.items = [
      {
        metadata = {
          namespace = "longhorn-system";
          name = "pvc-live";
        };
      }
    ];
    backupvolumes.items =
      map
        (b: {
          metadata = {
            namespace = "longhorn-system";
            inherit (b) name;
          };
          status = {
            lastBackupAt = b.at;
            labels.KubernetesStatus = builtins.toJSON { namespace = b.ns; };
          };
        })
        [
          # Its volume gone, old; its volume there; recent; its namespace an
          # app's.
          {
            name = "pvc-gone-1a2b";
            at = "2001-01-01T00:00:00.123Z";
            ns = "gone";
          }
          {
            name = "pvc-live-1a2b";
            at = "2001-01-01T00:00:00Z";
            ns = "gone";
          }
          {
            name = "pvc-recent-1a2b";
            at = "2001-09-08T00:00:00Z";
            ns = "gone";
          }
          {
            name = "pvc-appns-1a2b";
            at = "2001-01-01T00:00:00Z";
            ns = "pihole-system";
          }
        ];
  };
  clusterFiles = lib.concatStrings (
    lib.mapAttrsToList (kind: v: ''
      cp ${pkgs.writeText "${kind}.json" (builtins.toJSON v)} cluster/${kind}.json
    '') cluster
  );
  setup = ''
    cd $HOME
    mkdir cluster
    ${clusterFiles}
    chmod -R u+w cluster
    export NIXLAB_NOW=${toString now} NIXLAB_METRICS_DIR=$HOME/metrics
  '';
  prom = "metrics/leftovers.prom";
  run = t: "rm -f calls applied; ${lib.getExe t.leftovers} > out 2>&1";
  called = s: "grep -qF -- ${lib.escapeShellArg s} calls";
  notCalled = s: "! grep -qF -- ${lib.escapeShellArg s} calls";
  # Setting a RS's status: the final backup's outcome.
  finalRs = result: lastManualSync: {
    metadata = {
      namespace = "pvc-ns";
      name = "nixlab-final-data";
    };
    status = {
      inherit lastManualSync;
      latestMoverStatus.result = result;
      lastSyncTime = "2001-09-09T00:00:00Z";
    };
  };
  withRs =
    rs:
    "echo ${
      lib.escapeShellArg (builtins.toJSON { items = [ rs ]; })
    } > cluster/replicationsources.json";

  # The render, as Argo CD gets it: every object (YAML documents).
  renderCheck =
    name: lab:
    pkgs.runCommand "leftovers-render-${name}"
      {
        nativeBuildInputs = [ pkgs.yq-go ];
        r = lab.nixidyEnv.environmentPackage;
      }
      ''
        files=$(find -L "$r" -name '*.yaml' | sort)
        # Every object Argo CD keeps (Prune=false) is out of the sync status
        # once it's no longer rendered.
        bad=$(yq ea -N '
          select((.metadata.annotations["argocd.argoproj.io/sync-options"] // "") | test("Prune=false"))
          | select((.metadata.annotations["argocd.argoproj.io/compare-options"] // "") | test("IgnoreExtraneous") | not)
          | .kind + "/" + .metadata.name' $files)
        [ -z "$bad" ] || { echo "Prune=false without IgnoreExtraneous: $bad"; exit 1; }
        # Every namespace object and volume carries nixlab's mark.
        bad=$(yq ea -N '
          select(.kind == "Namespace" and .metadata.labels["app.kubernetes.io/managed-by"] != "nixlab")
          | .metadata.name' $files)
        [ -z "$bad" ] || { echo "namespaces without app.kubernetes.io/managed-by=nixlab: $bad"; exit 1; }
        bad=$(yq ea -N 'select(.kind == "PersistentVolumeClaim" and .metadata.labels["${marks.appLabel}"] == null) | .metadata.name' $files)
        [ -z "$bad" ] || { echo "volumes without ${marks.appLabel}: $bad"; exit 1; }
        touch $out
      '';

  appOf = lab: name: lab.nixidyEnv.config.applications.${name};
  adoption = lib.mapAttrs (_: lab: (master lab).nixlab.dnsAdoption) {
    inherit (labs)
      default
      cilium-gateway
      single
      edge
      ;
  };
in
{
  leftovers-render-default = renderCheck "default" labs.default;
  leftovers-render-flux = renderCheck "flux" labs.flux;
  leftovers-render-app-backups = renderCheck "app-backups" labs.app-backups;

  leftovers-settings =
    let
      m = master labs.default;
      appBackups = labs.app-backups.nixidyEnv.config;
      rs =
        lib.findFirst (o: o.kind == "ReplicationSource") null
          (appOf labs.app-backups "app-backups").objects;
    in
    expect "leftovers-settings" [
      (is
        ((appOf labs.default "metallb").syncPolicy.managedNamespaceMetadata.labels == marks.namespaceLabels)
        "Argo CD labels the namespaces it creates for an app as nixlab's (one no app declares: tests/unit/namespaces.nix)"
      )
      (is (lib.all (
        a: a.syncPolicy.managedNamespaceMetadata == null || !lib.elem a.namespace marks.systemNamespaces
      ) (lib.attrValues labs.default.nixidyEnv.config.applications)) "never Kubernetes' own")
      (is (
        m.systemd.timers ? nixlab-leftovers && m.systemd.timers ? nixlab-dns-records
      ) "the primary master tidies up hourly, Pi-hole's records too")
      (is (
        !((master labs.minimal).systemd.services ? nixlab-dns-records)
      ) "no Pi-hole, no records to tidy")
      (is (
        lib.sort lib.lessThan (lib.attrValues adoption.default.addresses) == [
          "the VPN's proxy"
          "the gateway"
        ]
      ) "Pi-hole's older records at the gateway's or the VPN proxy's address are nixlab's")
      (is (
        adoption.cilium-gateway.addresses."192.168.1.195" or null == "the lan apps' gateway"
      ) "and at the lan apps' gateway's")
      (is (
        lib.attrValues adoption.single.addresses == [ "the VPN's proxy" ]
      ) "never at a node's own address (one machine: the gateway's)")
      (is (
        lib.attrValues adoption.edge.addresses == [ "the VPN's proxy" ]
        && lib.all (n: lib.elem "${n}.yourdomain.example.com" adoption.edge.keep) [
          "signal"
          "telegram"
          "vpn"
        ]
      ) "nor the edge proxy's while it forwards TCP ports; a name served without a route is never taken")
      (is (
        !(labs.default.nixosConfigurations.tworker.config.systemd.services ? nixlab-leftovers)
      ) "only on the primary master")
      (is (
        removeAttrs rs.spec.restic [ "repository" ] == appBackups.nixlab.backupMover
      ) "a final backup uses every backup's restic settings (retention included)")
      (is (
        (typedVars (import ../../template/vars.nix)).cleanup == {
          volumes = {
            delete = false;
            afterDays = 14;
          };
          backups = {
            delete = false;
            afterDays = 30;
          };
        }
      ) "nothing a removed app left is deleted unless you ask: volumes after 14 days, backups after 30")
    ];

  # The master's scripts as each kind of lab builds them (shellcheck runs
  # at build time, on what each lab's settings leave in).
  leftovers-scripts = pkgs.writeText "leftovers-scripts" (
    lib.concatStringsSep "\n" (
      lib.concatMap
        (
          lab:
          let
            s = (master lab).systemd.services;
          in
          map (u: s.${u}.serviceConfig.ExecStart) (
            lib.filter (u: s ? ${u}) [
              "nixlab-leftovers"
              "nixlab-dns-records"
              "nixlab-backup-maintenance"
            ]
          )
        )
        [
          labs.default
          labs.flux
          labs.no-gitops
          labs.minimal
          labs.app-backups
          labs.backups-nfs-offsite
          labs.backups-s3
        ]
    )
  );

  # Without GitOps, k3s' manifests declare each namespace exactly once (two
  # manifests with one Namespace overwrite each other in turn: a bare one
  # dropped VolSync's privileged-movers annotation), every app's namespace
  # is declared, and every one carries nixlab's label.
  leftovers-no-gitops-namespace =
    let
      manifests =
        lab:
        lib.concatStringsSep " " (
          map (m: "${m.source}") (lib.attrValues (master lab).services.k3s.manifests)
        );
      namespaces =
        lab:
        lib.concatStringsSep " " (
          lib.unique (
            map (a: a.namespace) (
              lib.attrValues (
                removeAttrs lab.nixidyEnv.config.applications [
                  "apps"
                  "__bootstrap"
                ]
              )
            )
          )
        );
    in
    pkgs.runCommand "leftovers-no-gitops-namespace"
      {
        nativeBuildInputs = [ pkgs.yq-go ];
        noGitops = manifests labs.no-gitops;
        noGitopsNs = namespaces labs.no-gitops;
        backups = manifests labs.app-backups-vm;
        backupsNs = namespaces labs.app-backups-vm;
      }
      ''
        check() {
          files=$1 want=$2
          # shellcheck disable=SC2086
          yq ea -N 'select(.kind == "Namespace") | .metadata.name' $files | sort > declared
          dups=$(uniq -d declared)
          if [ -n "$dups" ]; then echo "declared more than once: $dups"; exit 1; fi
          for ns in $want; do
            grep -qx "$ns" declared || { echo "never declared: $ns (declared: $(tr "\n" " " < declared)) in: $files"; exit 1; }
          done
          # shellcheck disable=SC2086
          yq ea -N 'select(.kind == "Namespace" and (.metadata.name | test("^kube-|^default$") | not)) | select(.metadata.labels["app.kubernetes.io/managed-by"] != "nixlab") | .metadata.name' $files > unlabelled
          if [ -s unlabelled ]; then echo "without nixlab's label:"; cat unlabelled; exit 1; fi
        }
        check "$noGitops" "$noGitopsNs"
        check "$backups" "$backupsNs"
        # The case that broke: VolSync's annotation survives on a namespace
        # whose app has a volume with per-app backups.
        # shellcheck disable=SC2086
        yq ea -N 'select(.kind == "Namespace" and .metadata.annotations["volsync.backube/privileged-movers"] == "true") | .metadata.name' $backups | grep -q . \
          || { echo "no namespace keeps VolSync's privileged-movers annotation"; exit 1; }
        touch $out
      '';

  leftovers-tool = testLib.mkSandboxTest {
    name = "leftovers-tool";
    runtimeInputs = [ pkgs.jq ];
    inherit setup;
    steps = [
      {
        desc = "a run succeeds and says so";
        succeed = "${run plain} && grep -qx 'nixlab_leftovers_success 1' ${prom}";
      }
      {
        desc = "an unused namespace of nixlab's is marked the first time";
        succeed = called "annotate --overwrite namespace gone-ns ${marks.sinceAnnotation}=${toString now}";
      }
      {
        desc = "and deleted a day later";
        succeed = called "delete namespace old-ns";
      }
      {
        desc = "never one with a pod or a volume, kept, rendered, an app's the GitOps controller runs, or Kubernetes' own";
        succeed = lib.concatMapStringsSep " && " (n: notCalled "delete namespace ${n}") [
          "busy-ns"
          "pvc-ns"
          "kept-ns"
          "rendered-ns"
          "newer-ns"
          "kube-system"
        ];
      }
      {
        desc = "nor one nixlab didn't make (the label)";
        succeed = notCalled "foreign-ns";
      }
      {
        desc = "a used namespace loses the mark";
        succeed = called "annotate namespace busy-ns ${marks.sinceAnnotation}-";
      }
      {
        desc = "a removed app's volume is reported, with its size and since when";
        succeed = ''grep -qx 'nixlab_orphaned_volume_since_seconds{namespace="pvc-ns",persistentvolumeclaim="data",app="removed",size="5Gi"} ${toString (now - 15 * day)}' ${prom} && grep -q 'persistentvolumeclaim="fresh".* ${toString now}$' ${prom}'';
      }
      {
        desc = "not one a pod uses, a rendered app's, an app's the GitOps controller runs, a kept one, or one without nixlab's label";
        succeed = "[ $(grep -c '^nixlab_orphaned_volume_since_seconds' ${prom}) = 2 ]";
      }
      {
        desc = "nothing deleted without cleanup.volumes.delete";
        succeed = notCalled "delete persistentvolumeclaim" + " && [ ! -e applied ]";
      }
      {
        desc = "with it but no per-app backups: never deleted";
        succeed = "${run noBackups} && ${notCalled "delete persistentvolumeclaim"} && grep -q 'pvc-ns/data: not deleted: there are no per-app backups' out";
      }
      {
        desc = "with per-app backups: a final backup first, into its own repository, with the backups' retention";
        succeed = ''
          ${run deleting} && ${notCalled "delete persistentvolumeclaim"} \
            && jq -se 'map(select(.kind == "ReplicationSource"))[0] | .spec.sourcePVC == "data" and .spec.trigger.manual == "final"
                 and .spec.restic.retain.daily == 7 and .spec.restic.repository == "nixlab-final-data"' applied >/dev/null \
            && jq -se 'map(select(.kind == "Secret"))[0] | (.data.RESTIC_REPOSITORY | @base64d) == "s3:s3.example/bucket/volsync/pvc-ns-data"
                 and .data.RESTIC_PASSWORD == "cA==" and .metadata.namespace == "pvc-ns"' applied >/dev/null
        '';
      }
      {
        desc = "only for volumes afterDays on (not one first seen now)";
        succeed = "! grep -q fresh applied";
      }
      {
        desc = "while it runs, nothing is deleted";
        succeed = "${withRs (finalRs "" null)} && ${run deleting} && ${notCalled "delete persistentvolumeclaim"} && grep -q 'final backup running' out";
      }
      {
        desc = "a failed final backup keeps the volume, and is reported";
        succeed = ''${withRs (finalRs "Failed" null)} && ${run deleting} && ${notCalled "delete persistentvolumeclaim"} && grep -qx 'nixlab_orphaned_volume_final_backup_failed{namespace="pvc-ns",persistentvolumeclaim="data"} 1' ${prom}'';
      }
      {
        desc = "once it succeeded, the volume goes (and the backup's objects)";
        succeed = "${withRs (finalRs "Successful" "final")} && ${run deleting} && ${called "-n pvc-ns delete persistentvolumeclaim data"} && ${called "delete replicationsources.volsync.backube,secrets -l nixlab.dev/final-backup=data"} && ${notCalled "delete persistentvolumeclaim fresh"}";
      }
      {
        desc = "Argo CD not there yet (a fresh cluster): nothing is touched, and that's no failure";
        succeed = "mv cluster/crd.json crd.json; ${run deleting}; mv crd.json cluster/crd.json; ${notCalled "delete"} && ${notCalled "annotate"} && grep -q \"Argo CD isn't running yet\" out";
      }
      {
        desc = "a GitOps controller that can't be asked: nothing is touched";
        succeed = "touch fail-applications; ! (${run deleting}); rm fail-applications; ${notCalled "delete"} && ${notCalled "annotate"} && grep -qx 'nixlab_leftovers_success 0' ${prom}";
      }
      {
        desc = "Longhorn's backups of a deleted volume, old and of no app's namespace, are reported";
        succeed = ''${run (longhornWith false false)} && grep -qx 'nixlab_removed_app_longhorn_backup_seconds{name="pvc-gone-1a2b"} 978307200' ${prom} && [ $(grep -c longhorn_backup ${prom}) = 1 ] && ${notCalled "delete backupvolumes"}'';
      }
      {
        desc = "with cleanup.backups.delete, deleted";
        succeed = "${run (longhornWith true false)} && ${called "delete backupvolumes.longhorn.io pvc-gone-1a2b"} && ${notCalled "pvc-live-1a2b"} && ! grep -q longhorn_backup ${prom}";
      }
      {
        desc = "never under Object Lock (backups.immutable): kept, with a word";
        succeed = "${run (longhornWith true true)} && ${notCalled "delete backupvolumes"} && grep -q 'pvc-gone-1a2b: kept: backups.immutable' out";
      }
    ];
  };

  # Pi-hole's records: those of names nixlab published that no route has
  # any more go (after an hour); yours, others and current ones stay.
  leftovers-dns = testLib.mkSandboxTest {
    name = "leftovers-dns";
    setup = ''
      cd $HOME
      mkdir cluster
      echo '${
        builtins.toJSON {
          items = [
            {
              metadata = {
                namespace = "apps";
                name = "app";
              };
              spec.hostnames = [ "app.example.org" ];
            }
          ];
        }
      }' > cluster/httproutes.json
      echo '{"items": [{"metadata": {"name": "httproutes.gateway.networking.k8s.io"}}]}' > cluster/crd.json
      echo '${piholePod "True"}' > cluster/pods.json
      echo '${
        builtins.toJSON {
          config.dns = {
            hosts = [
              "10.0.0.1 app.example.org"
              "10.0.0.1 old.example.org"
              "10.0.0.1 recent.example.org"
              "10.0.0.9 nas.example.org"
              "10.0.0.1 old.other.net"
            ];
            cnameRecords = [ "oldcname.example.org,app.example.org" ];
          };
        }
      }' > pihole.json
      mkdir state
      printf 'old.example.org %s\nrecent.example.org %s\noldcname.example.org %s\nold.other.net %s\nforgotten.example.org %s\n' \
        ${toString (now - 7200)} ${toString (now - 600)} ${toString (now - 7200)} ${toString (now - 7200)} ${toString (now - 7200)} > state/dns-records
      export NIXLAB_NOW=${toString now} NIXLAB_STATE_DIR=$HOME/state
    '';
    steps =
      let
        dns =
          (toolsWith {
            dns = {
              namespace = "pihole-system";
              domains = [ "example.org" ];
              routes = true;
            };
          }).dnsRecords;
      in
      [
        {
          desc = "Pi-hole Running but not Ready: nothing removed, nothing forgotten, no failure";
          succeed = ''
            echo '${piholePod "False"}' > cluster/pods.json
            cp state/dns-records before
            ${lib.getExe dns} > out 2>&1
            [ ! -e pihole-calls ]
            [ -z "$(grep ' exec ' calls)" ]
            cmp state/dns-records before
            grep -qx "Pi-hole isn't ready yet; next run" out
            echo '${piholePod "True"}' > cluster/pods.json
          '';
        }
        {
          desc = "a run succeeds";
          succeed = "${lib.getExe dns} > out 2>&1";
        }
        {
          desc = "the record of a name nixlab published and no route has goes";
          succeed = "grep -qx 'DELETE /config/dns/hosts/10.0.0.1%20old.example.org' pihole-calls && grep -qx 'DELETE /config/dns/cnameRecords/oldcname.example.org%2Capp.example.org' pihole-calls";
        }
        {
          desc = "not within the hour, nor one you added, nor a route's, nor one outside the lab's domains";
          succeed = "[ $(wc -l < pihole-calls) = 2 ]";
        }
        {
          desc = "the routes' names are remembered as nixlab's; one no record has any more is forgotten";
          succeed = "grep -qx 'app.example.org ${toString now}' state/dns-records && grep -q '^recent.example.org ' state/dns-records && ! grep -q forgotten state/dns-records";
        }
        {
          desc = "no Gateway API yet (a fresh cluster): nothing removed, and that's no failure";
          succeed = "rm pihole-calls; mv cluster/crd.json crd.json; ${lib.getExe dns} > out 2>&1; mv crd.json cluster/crd.json; [ ! -e pihole-calls ] && grep -q \"can't be read yet\" out";
        }
        {
          desc = "the routes can't be read: nothing is removed";
          succeed = "rm -f pihole-calls; touch fail-httproutes; ! ${lib.getExe dns} >/dev/null 2>&1; [ ! -e pihole-calls ]";
        }
      ];
  };

  # Records from before nixlab remembered its names (none in the state):
  # one of a name no route has that points at an address only nixlab
  # serves, or an alias of a nixlab host, goes an hour after it was first
  # seen; one elsewhere, a route's, one served without a route, one outside
  # the lab's domains, never.
  leftovers-dns-adopt = testLib.mkSandboxTest {
    name = "leftovers-dns-adopt";
    setup = ''
      cd $HOME
      mkdir cluster state
      echo '${
        builtins.toJSON {
          items = [
            {
              metadata = {
                namespace = "apps";
                name = "app";
              };
              spec.hostnames = [ "app.example.org" ];
            }
          ];
        }
      }' > cluster/httproutes.json
      echo '{"items": [{"metadata": {"name": "httproutes.gateway.networking.k8s.io"}}]}' > cluster/crd.json
      echo '${piholePod "True"}' > cluster/pods.json
      echo '${
        builtins.toJSON {
          config.dns = {
            hosts = [
              "10.0.0.1 app.example.org"
              "10.0.0.1 old.example.org"
              "10.0.0.2 oldvpn.example.org"
              "10.0.0.1 moved.example.org"
              "10.0.0.9 nas.example.org"
              "10.0.0.1 vault.example.org"
              "10.0.0.1 old.other.net"
            ];
            cnameRecords = [
              "alias.example.org,old.example.org"
              "nasalias.example.org,nas.example.org"
            ];
          };
        }
      }' > pihole.json
    '';
    steps =
      let
        dns =
          lib.getExe
            (toolsWith {
              dns = {
                namespace = "pihole-system";
                domains = [ "example.org" ];
                routes = true;
                addresses = {
                  "10.0.0.1" = "the gateway";
                  "10.0.0.2" = "the VPN's proxy";
                };
                keep = [ "Vault.example.org" ];
              };
            }).dnsRecords;
        at = t: "NIXLAB_NOW=${toString t} NIXLAB_STATE_DIR=$HOME/state ${dns} > out 2>&1";
        removed = lib.concatMapStringsSep " " (c: "'DELETE /config/dns/${c}'") [
          "cnameRecords/alias.example.org%2Cold.example.org"
          "hosts/10.0.0.1%20old.example.org"
          "hosts/10.0.0.2%20oldvpn.example.org"
        ];
      in
      [
        {
          desc = "Pi-hole Running but not Ready: nothing noted, nothing removed, no failure";
          succeed = ''
            echo '${piholePod "False"}' > cluster/pods.json
            ${at now}
            [ ! -e pihole-calls ]
            [ ! -s state/dns-records-adopted ]
            [ ! -s state/dns-records ]
            grep -qx "Pi-hole isn't ready yet; next run" out
            echo '${piholePod "True"}' > cluster/pods.json
          '';
        }
        {
          desc = "first seen: nothing removed yet, each noted since now";
          succeed = "${at now} && [ ! -e pihole-calls ] && [ \"$(sort state/dns-records-adopted)\" = \"$(printf 'alias.example.org ${toString now}\nmoved.example.org ${toString now}\nold.example.org ${toString now}\noldvpn.example.org ${toString now}')\" ]";
        }
        {
          desc = "within the hour: still nothing, and the time first seen is kept";
          succeed = "${at (now + 1800)} && [ ! -e pihole-calls ] && grep -qx 'old.example.org ${toString now}' state/dns-records-adopted";
        }
        {
          desc = "an hour on: those at nixlab's addresses, and the alias of one, go, each with why";
          succeed = "sed -i 's/10.0.0.1 moved/10.0.0.9 moved/' pihole.json && ${at (now + 3600)} && [ \"$(sort pihole-calls)\" = \"$(printf '%s\\n' ${removed})\" ] && grep -q 'old.example.org: adopted: points at the gateway' out && grep -q 'oldvpn.example.org: adopted: points at the VPN.s proxy' out && grep -q 'alias.example.org: adopted: an alias of old.example.org, a nixlab host' out";
        }
        {
          desc = "not one moved elsewhere within the hour, a route's, one served without a route, one elsewhere or an alias of it, or one outside the lab's domains; and the removed are forgotten";
          succeed = "! grep -Eq 'moved|app.example|vault|nas|other.net' pihole-calls && [ ! -s state/dns-records-adopted ]";
        }
      ];
  };

  # A removed app's per-app backups, in the backup maintenance.
  leftovers-repositories =
    let
      rclone = pkgs.writeShellScriptBin "rclone" ''
        echo "rclone $*" >> "$HOME/calls"
        case "$*" in
          "lsf --dirs-only backup:bucket/path/volsync/") printf 'gone-data/\nlive-data/\nother-data/\nfresh-data/\n.marker/\n' ;;
          size*) echo '{"count": 1, "bytes": 1}' ;;
        esac
      '';
      restic = pkgs.writeShellScriptBin "restic" ''
        echo "restic $*" >> "$HOME/calls"
        case "$*" in
          *fresh-data*"snapshots --json"*) echo "[{\"time\": \"$(date -u +%FT%T.123456789Z)\"}]" ;;
          *"snapshots --json"*) echo '[{"time": "2001-01-01T00:00:00.5Z"}, {"time": "2000-01-01T00:00:00Z"}]' ;;
        esac
      '';
      tools =
        args:
        import ../../modules/nixos/cluster/backup-safety-tools.nix (
          {
            inherit
              pkgs
              lib
              rclone
              restic
              kubectl
              ;
            s3 = {
              root = "bucket/path";
              region = "auto";
              endpoint = "https://s3.example";
            };
            envFile = pkgs.writeText "env" "AWS_ACCESS_KEY_ID=k\nAWS_SECRET_ACCESS_KEY=s\n";
            resticPasswordFile = "/build/pw";
            reposBase = "s3:s3.example/bucket/path/volsync";
            removed = {
              delete = false;
              afterDays = 30;
            };
            inUseNamespaces = [ "live" ];
            liveNamespaces = true;
          }
          // args
        );
      maintenance = args: lib.getExe (tools args).maintenance;
      deleting = {
        removed = {
          delete = true;
          afterDays = 30;
        };
      };
      m = "metrics/backup-maintenance.prom";
    in
    testLib.mkSandboxTest {
      name = "leftovers-repositories";
      setup = ''
        cd $HOME
        mkdir cluster
        echo '{"items": [{"metadata": {"name": "other"}}]}' > cluster/namespaces.json
        export NIXLAB_METRICS_DIR=$HOME/metrics RESTIC_CACHE_DIR=$HOME/cache
      '';
      steps = [
        {
          desc = "a removed app's repository, its newest backup old, is reported";
          succeed = ''${maintenance { }} > out 2>&1 && grep -qx 'nixlab_removed_app_repository_seconds{repository="gone-data"} 978307200' ${m}'';
        }
        {
          desc = "not one of a namespace the render or the cluster has, a recent one, or a marker";
          succeed = "[ $(grep -c removed_app ${m}) = 1 ]";
        }
        {
          desc = "nothing deleted without cleanup.backups.delete";
          succeed = "! grep -q purge calls";
        }
        {
          desc = "with it, deleted (and not checked any more)";
          succeed = "rm calls; ${maintenance deleting} > out 2>&1 && grep -qx 'rclone purge backup:bucket/path/volsync/gone-data' calls && [ $(grep -c purge calls) = 1 ] && ! grep -q 'gone-data --retry-lock 1h check' calls && grep -q 'gone-data: deleted' out";
        }
        {
          desc = "never under Object Lock (backups.immutable): kept, with a word, and the run still succeeds";
          succeed = "rm calls; ${
            maintenance (deleting // { lockDays = 30; })
          } > out 2>&1 && ! grep -q purge calls && grep -q 'gone-data: a removed app.s backups, kept: backups.immutable' out";
        }
        {
          desc = "the cluster's namespaces unknown: no repository is a removed app's";
          succeed = "rm calls; touch fail-namespaces; ${maintenance deleting} > out 2>&1; ! grep -q purge calls && ! grep -q removed_app ${m}";
        }
      ];
    };

  leftovers-rules = promtoolRules "leftovers-rules" {
    check = true;
    suites = [
      {
        rules = import ../../modules/core/monitoring/rules-leftovers.nix;
        tests = import ../promtool/leftovers-rules-test.nix;
      }
    ];
  };
}
