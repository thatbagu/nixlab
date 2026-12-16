# nixidyEnv and userVars are special arguments from mkNixlab
# (lib/build/mk-nixlab.nix).
{
  config,
  lib,
  pkgs,
  nixidyEnv,
  userVars,
  derived,
  secretsFile,
  # The shared library (lib/).
  nixlab,
  ...
}:

# Workloads are deployed by Argo CD from the rendered branch (see
# modules/k8s/nixidy.nix), their Secrets included (decrypted in the cluster,
# see modules/k8s/platform/core/secrets.nix). The host places the age key in
# the cluster and, on a fresh cluster, installs Argo CD once. With
# gitops.enable = false there's no Argo CD: k3s applies the rendered
# manifests itself.
with lib;
let
  cfg = config.modules.k8s;
  gitops = import ../../k8s/backends/gitops { inherit lib; };
  engine = gitops.selected derived;
  network = (import ../../k8s/backends/network { inherit lib; }).selected derived;
  inherit (nixlab) leftovers;
  # The Kubernetes Secrets (platform/core/secrets.nix), encrypted.
  hasSecrets = lib.any (s: !s.nodeOnly) nixidyEnv.config.nixlab.secrets.declared;
  secretFiles = nixidyEnv.config.nixlab.secrets.files;
  # The cluster's own age key (secrets.yaml: cluster_age_key), for
  # secrets/k8s/ only: what the cluster gets (Argo CD's or Flux's sops-age)
  # and what the master decrypts them with. Never the nodes' key, which also
  # opens secrets.yaml (the disk passphrase, the k3s token, every WireGuard
  # private key, ...). Labs from before it (no cluster_age_key) keep the
  # nodes' key, with a warning. Its name is plaintext in the encrypted file:
  # `nixlab secrets split-key` adds it, `nixlab init` too.
  hasClusterKey =
    builtins.pathExists secretsFile
    && any (hasPrefix "cluster_age_key:") (splitString "\n" (builtins.readFile secretsFile));
  sopsKeyFile =
    if hasClusterKey then config.sops.secrets.cluster_age_key.path else config.sops.age.keyFile;

  # Without Argo CD: one manifest per app for k3s' auto-deploy directory, in
  # the order Argo CD would apply it (namespace, CRDs, the rest). k3s applies
  # them, re-applies on change and retries until what they need exists.
  # An app with a takeover (its data restored before its workload exists:
  # <app>-handover, modules/k8s/handover.nix) isn't among them: its manifest
  # is written by nixlab-handover-gate-<app> once that's done (gated), and
  # neither is its takeover's: the gate applies it itself, so a takeover
  # deleted while the app ran natively is made again (k3s doesn't apply a
  # manifest again whose content it has applied before).
  renderedApps = removeAttrs nixidyEnv.config.applications [
    "apps"
    "__bootstrap"
  ];
  deployed = attrNames renderedApps;
  # The first app, by name, of those in namespace `ns` (it writes the
  # namespace when no app declares it as an object): a gated app's takeover
  # (applied first, by the gate below, before the app's own manifest exists)
  # before any other app of its namespace, so the namespace is there when
  # the gate applies it.
  ownerOf =
    ns:
    let
      inNs = filter (n: renderedApps.${n}.namespace == ns) deployed;
      takeovers = filter (n: hasSuffix "-handover" n) inNs;
    in
    head (sort lessThan (if takeovers != [ ] then takeovers else inNs));
  gated = filterAttrs (n: _: renderedApps ? "${n}-handover") renderedApps;
  # Every Namespace a deployed app declares as an object (nixlab-secrets',
  # with VolSync's privileged-movers annotation, say): evaluated straight
  # from the render's own objects (nixidy.nix's declaredNamespaces does the
  # same), not read back off the rendered files - `ls` over several apps'
  # directories isn't a reliable way to ask this inside the Nix sandbox.
  declaredNamespaces = unique (
    concatMap (app: map (o: o.metadata.name) (filter (o: o.kind == "Namespace") app.objects)) (
      attrValues renderedApps
    )
  );
  manifestOf =
    name: app:
    pkgs.runCommand "nixlab-${name}.yaml" { } ''
      dir=${nixidyEnv.environmentPackage}/${name}
      {
        # The namespace, unless an app of the render declares it as an
        # object (nixlab-secrets', with VolSync's privileged-movers
        # annotation, say): then that app's manifest is its one owner.
        # Two manifests with one Namespace would overwrite each other,
        # the last applied winning, and a bare one drops the annotation.
        # A namespace several apps share (metallb and metallb-config) is
        # written by the first of them only, by name.
        ${optionalString (ownerOf app.namespace == name && !elem app.namespace declaredNamespaces) ''
          printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: %s\n' ${escapeShellArg app.namespace}
          # nixlab's (leftovers.nix), unless it's one of Kubernetes' own.
          ${optionalString (!elem app.namespace leftovers.systemNamespaces) (
            "echo '  labels:'\n"
            + concatStrings (mapAttrsToList (k: v: "echo '    ${k}: ${v}'\n") leftovers.namespaceLabels)
          )}
        ''}
        for f in "$dir"/CustomResourceDefinition-*.yaml; do [ -e "$f" ] && { echo ---; cat "$f"; }; done
        for f in "$dir"/*.yaml; do
          [ -e "$f" ] || continue
          case "$f" in */CustomResourceDefinition-*) continue ;; esac
          # Charts' test hooks (helm test): Argo CD skips them, so does this.
          grep -q 'helm.sh/hook: test' "$f" && continue
          echo ---; cat "$f"
        done
      } > $out
      ${optionalString cfg.stripImageDigests "sed -i -E 's/@sha256:[0-9a-f]{64}//' $out"}
    '';
  # (nixidy's own entries, the app-of-apps and its bootstrap, aren't apps.)
  appManifests = mapAttrs' (
    name: app: nameValuePair "nixlab-${name}" { source = manifestOf name app; }
  ) (removeAttrs renderedApps (attrNames gated ++ map (n: "${n}-handover") (attrNames gated)));
  manifestDir = "/var/lib/rancher/k3s/server/manifests";
  # A gated app's takeover Job (its <app>-handover app's).
  restoreJobOf =
    name:
    let
      h = renderedApps."${name}-handover";
      job = findFirst (o: o.kind == "Job") null h.objects;
    in
    {
      inherit (h) namespace;
      inherit (job.metadata) name;
    };
  # The node's tools (nixlab <command>, or nixlab-<command>).
  appBackupTools = import ./app-backups-tools.nix { inherit pkgs; };
  nodeCommands =
    optionals derived.backups.apps.enable [
      {
        name = "backup-now";
        package = appBackupTools.backupNow;
        usage = "nixlab backup-now <namespace>/<claim>";
        about = "Back one volume up now (per-app backups)";
      }
      {
        name = "restore";
        package = appBackupTools.restore;
        usage = "nixlab restore <namespace>/<claim> [--as-of <time> | --storage-class <class>] [--yes]";
        about = "Restore one volume from its backups";
        details = "Replaces its contents (newer files go); stops its apps meanwhile, pausing Argo CD or Flux, and starts them again; --as-of: the last backup before that time; --storage-class: moves it to that class (backed up now, recreated there, restored), for a volume whose class the render changed.";
      }
      {
        name = "restore-all";
        package = appBackupTools.restoreAll;
        usage = "nixlab restore-all --as-of <time> [--yes]";
        about = "Restore every volume as it was at one moment";
        details = "After a new cluster: its first backups are of empty volumes, so a time is needed.";
      }
      {
        name = "restore-db";
        package = appBackupTools.restoreDb;
        usage = "nixlab restore-db <namespace>/<name> [<dump file>] [--yes]";
        about = "Restore a nixlab.database from a dump";
        details = "The newest dump by default; stops the apps reading its Secret meanwhile. Restore its <name>-dumps volume first for an older one.";
      }
    ]
    ++ optional derived.layers.longhorn {
      name = "longhorn-reset-node";
      package = import ./longhorn-tools.nix { inherit pkgs; };
      usage = "nixlab longhorn-reset-node <node> [--yes]";
      about = "Forget a reinstalled node's old Longhorn disk";
      details = "Its degraded volumes then rebuild onto the new disk; nixlab reinstall runs it.";
    }
    ++ optional (config.nixlab.backupTools ? restoreEtcd) {
      name = "restore-etcd";
      package = config.nixlab.backupTools.restoreEtcd;
      usage = "nixlab restore-etcd [<snapshot>] [--yes]";
      about = "Restore the control plane from an off-site etcd snapshot";
      details = "The newest by default; replaces every Kubernetes object (not the volumes' data). k3s stops meanwhile (docs/backups.md).";
    }
    ++ optional (derived.layers.longhorn && derived.backups.enable) {
      name = "longhorn-prune-backups";
      package = import ./longhorn-prune.nix { inherit pkgs; };
      usage = "nixlab longhorn-prune-backups [--older-than <days>] [--yes]";
      about = "Delete backups of volumes that no longer exist";
      details = "Lists them and asks first; keeps ones newer than 7 days (--older-than).";
    };
in
{
  options.modules.k8s = {
    enable = mkEnableOption "the master's part of the cluster setup (age key, Argo CD bootstrap)";
    stripImageDigests = mkOption {
      type = types.bool;
      default = false;
      internal = true;
      description = ''
        Only for offline VM tests: drop the registry digests from the
        manifests the master applies itself (k3s' auto-deploy directory, the
        pod network's and the GitOps controller's bootstraps), so images
        preloaded into k3s (which keep only their tag) match. Real nodes keep
        the digests.
      '';
    };
    bootstrap = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Install the GitOps engine (gitops.engine: Argo CD and its parent "apps"
        Application, or Flux and its Kustomizations) on a fresh cluster. Runs
        once: as soon as the root "apps" object exists, the engine manages
        everything (itself included) and this does nothing.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      environment.systemPackages =
        with pkgs;
        [
          kubectl
          kubernetes-helm
        ]
        # `flux get kustomizations`, `flux resume kustomization longhorn`, ...
        # The GitOps engine's CLI (flux, ...).
        ++ optionals (engine != null) (engine.cli pkgs)
        ++ map (c: c.package) nodeCommands
        # `nixlab <command>` for them (each nixlab-<command> works too).
        ++ optional (nodeCommands != [ ]) (
          (import ../../../tools/cli.nix { inherit pkgs; }).mkCli {
            where = "on this node; most need sudo";
            commands = nodeCommands;
          }
        );

      # Finished pods their controller already replaced (after a node restart).
      systemd.services.nixlab-gc-failed-pods = {
        description = "Delete finished pods that were replaced";
        after = [ "k3s.service" ];
        serviceConfig.Type = "oneshot";
        serviceConfig.ExecStart = getExe (import ./failed-pods.nix { inherit pkgs; });
        serviceConfig.TimeoutStartSec = "10min";
      };
      systemd.timers.nixlab-gc-failed-pods = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "15min";
          OnUnitActiveSec = "1h";
        };
      };

      # A workload whose selector the render changed is deleted once, to be
      # created anew (Kubernetes can't update a selector; the GitOps
      # controller would retry forever). At boot and when the render changes.
      systemd.services.nixlab-changed-selectors = {
        description = "Recreate workloads whose selector the render changed";
        after = [ "k3s.service" ];
        wants = [ "k3s.service" ];
        wantedBy = [ "multi-user.target" ];
        restartTriggers = [ nixidyEnv.environmentPackage ];
        environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        script = ''
          until ${pkgs.kubectl}/bin/kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
          exec ${
            getExe (
              import ./changed-selectors.nix {
                inherit pkgs;
                render = nixidyEnv.environmentPackage;
              }
            )
          }
        '';
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # (A switch waits for it: not forever for an API that's down.)
          TimeoutStartSec = "10min";
        };
      };

      # A volume claim whose storage class the render changed can't sync
      # (Kubernetes can't change it, and deleting it would delete its
      # data): said, with how to move it, in the journal and as a metric
      # (VolumeStorageClassChanged). At boot and every 15 minutes, so a
      # moved one clears.
      systemd.services.nixlab-changed-storage-classes = {
        description = "Explain volumes whose storage class the render changed";
        after = [ "k3s.service" ];
        wants = [ "k3s.service" ];
        environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = getExe (
            import ./changed-storage-classes.nix {
              inherit pkgs;
              render = nixidyEnv.environmentPackage;
              metricsDir = lib.optionalString derived.monitoring.enable "/var/lib/nixlab-metrics";
            }
          );
          TimeoutStartSec = "10min";
        };
      };
      systemd.timers.nixlab-changed-storage-classes = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitInactiveSec = "15min";
        };
      };

      sops.secrets.cluster_age_key = mkIf (hasClusterKey && hasSecrets) { };
      warnings =
        optional (derived.layers.gitops && hasSecrets && !hasClusterKey)
          "nixlab: the cluster decrypts its Secrets with the nodes' age key (secrets.yaml has no cluster_age_key), so anyone who can read the Secret sops-age in ${engine.sopsKey.namespace}, or who takes over the GitOps controller, can also decrypt secrets.yaml: the disk passphrase, the k3s token, the cluster SSH key, every WireGuard private key. Give the cluster its own key: nixlab secrets split-key, then commit and push (docs/secrets.md, \"The cluster's key\").";

      # The cluster's age key into the cluster, for the GitOps controller to
      # decrypt the Secrets with (platform/core/secrets.nix): Argo CD's KSOPS
      # reads it as keys.txt, Flux as a *.agekey entry. Only the key: the
      # Secrets themselves come through git. Runs at every boot; idempotent.
      systemd.services.nixlab-age-key = mkIf (derived.layers.gitops && hasSecrets) {
        description = "Place the SOPS age key in the cluster (for decrypting Secrets)";
        after = [ "k3s.service" ];
        wants = [ "k3s.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ pkgs.kubectl ];
        environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 30;
        };
        script =
          let
            inherit (engine.sopsKey) namespace entry;
            ns = namespace;
          in
          ''
            set -o pipefail
            until kubectl get --raw /readyz >/dev/null 2>&1; do
              echo "Waiting for the Kubernetes API..."
              sleep 5
            done
            kubectl get namespace ${ns} >/dev/null 2>&1 || kubectl create namespace ${ns}
            kubectl -n ${ns} create secret generic sops-age \
              --from-file=${entry}=${sopsKeyFile} --dry-run=client -o yaml \
              | kubectl apply --server-side --field-manager=nixlab-age-key --force-conflicts -f - >/dev/null
            echo "age key in place"
          '';
      };

      # Without GitOps: the master decrypts the Secrets with the cluster's key and
      # applies them (again whenever they change), once their namespaces exist
      # (k3s creates them from the auto-deploy directory).
      systemd.services.nixlab-k8s-secrets = mkIf (!derived.layers.gitops && hasSecrets) {
        description = "Decrypt and apply the Kubernetes Secrets";
        after = [ "k3s.service" ];
        wants = [ "k3s.service" ];
        wantedBy = [ "multi-user.target" ];
        restartTriggers = [ secretFiles ];
        path = with pkgs; [
          kubectl
          sops
          yq-go
        ];
        environment = {
          KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
          SOPS_AGE_KEY_FILE = sopsKeyFile;
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 30;
        };
        script = ''
          set -o pipefail
          until kubectl get --raw /readyz >/dev/null 2>&1; do
            echo "Waiting for the Kubernetes API..."
            sleep 5
          done
          for f in ${secretFiles}/*/*.yaml; do
            ns=$(basename "$(dirname "$f")")
            for _ in $(seq 120); do kubectl get namespace "$ns" >/dev/null 2>&1 && break; sleep 5; done
            # (Plaintext only in the tests.) Nothing decrypted touches a disk.
            if yq -e '.sops' "$f" >/dev/null 2>&1; then sops -d "$f"; else cat "$f"; fi \
              | kubectl apply --server-side --field-manager=nixlab-secrets --force-conflicts -f - >/dev/null
            echo "applied $ns/$(basename "$f" .yaml)"
          done
        '';
      };

      # No GitOps: k3s deploys nixlab's manifests from its auto-deploy directory.
      services.k3s.manifests = mkIf (!derived.layers.gitops) appManifests;
    }

    {
      # ... but a gated app's (above): its gate applies its takeover's
      # manifest, and puts its own there once the takeover's Job is complete, so its
      # workload never starts before its data is in place (and never empty
      # while it's elsewhere). Until then k3s keeps the manifest it had
      # (e.g. the retire step's, while it ran natively). A new manifest
      # (restartTriggers) waits for its Job again; a done one goes at once.
      # (Not a oneshot: a switch doesn't wait for it.)
      systemd.services = mkIf (!derived.layers.gitops) (
        mapAttrs' (
          name: app:
          let
            job = restoreJobOf name;
            manifest = manifestOf name app;
            takeover = manifestOf "${name}-handover" renderedApps."${name}-handover";
          in
          nameValuePair "nixlab-handover-gate-${name}" {
            description = "nixlab: deploy ${name} once its data is taken over";
            after = [ "k3s.service" ];
            wants = [ "k3s.service" ];
            wantedBy = [ "multi-user.target" ];
            restartTriggers = [
              manifest
              takeover
            ];
            path = [ pkgs.kubectl ];
            environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
            serviceConfig = {
              Type = "simple";
              RemainAfterExit = true;
              Restart = "on-failure";
              RestartSec = 30;
            };
            script = ''
              until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
              # (Server-side, as k3s applies: its claims and Job.)
              until kubectl apply --server-side --field-manager=nixlab-handover --force-conflicts -f ${takeover} >/dev/null; do sleep 10; done
              until [ "$(kubectl -n ${escapeShellArg job.namespace} get job ${escapeShellArg job.name} -o jsonpath='{.status.succeeded}' 2>/dev/null)" = 1 ]; do
                sleep 10
              done
              ln -sfn ${manifest} ${manifestDir}/nixlab-${name}.yaml
              echo "${name}'s data is taken over: its manifest is in place"
            '';
          }
        ) gated
        # An app now native whose takeover's manifest is still there (k3s
        # doesn't delete what a removed manifest made): it goes, and its
        # Job with it (not its claims), so a later switch back runs a new
        # takeover instead of finding the old one done.
        // mapAttrs' (
          name: e:
          nameValuePair "nixlab-handover-ungate-${name}" {
            description = "nixlab: forget ${name}'s takeover on Kubernetes (it runs natively)";
            after = [ "k3s.service" ];
            wants = [ "k3s.service" ];
            wantedBy = [ "multi-user.target" ];
            path = [ pkgs.kubectl ];
            environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              Restart = "on-failure";
              RestartSec = 30;
            };
            script = ''
              rm -f ${manifestDir}/nixlab-${name}-handover.yaml
              until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
              kubectl -n ${escapeShellArg e.namespace} delete job -l nixlab.dev/app=${escapeShellArg name},nixlab.dev/handover=take-over --ignore-not-found
            '';
          }
        ) (filterAttrs (_: e: e.runtime == "native") (nixidyEnv.config.nixlab.handovers or { }))
      );
    }

    # The pod network, if k3s doesn't bring its own (Cilium, k8s/backends/network/):
    # nothing runs without it, the GitOps controller included, so the master
    # installs it once, from the render; the controller then takes it over.
    # (Without GitOps, k3s' auto-deploy directory has it like every app.)
    (mkIf (network.bootstrap != null && engine != null) {
      systemd.services.nixlab-network-bootstrap = {
        description = "Install the pod network (${network.name}) on a fresh cluster";
        after = [ "k3s.service" ];
        wants = [ "k3s.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ pkgs.kubectl ];
        environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 30;
        };
        script = ''
          set -o pipefail
          until kubectl get --raw /readyz >/dev/null 2>&1; do
            echo "Waiting for the Kubernetes API..."
            sleep 5
          done
          cd ${nixidyEnv.environmentPackage}/${network.bootstrap}
          # Installed already (its DaemonSets exist): the GitOps controller
          # manages it from here.
          installed=1
          for f in DaemonSet-*.yaml; do kubectl get -f "$f" >/dev/null 2>&1 || installed=0; done
          if [ "$installed" = 1 ]; then echo "${network.name} is installed; the GitOps controller manages it."; exit 0; fi
          echo "Installing ${network.name}..."
          ${
            if cfg.stripImageDigests then
              ''
                # (Offline VM tests: images preloaded by tag.)
                tmp=$(mktemp -d); cp ./*.yaml "$tmp"/; chmod u+w "$tmp"/*.yaml
                sed -i -E 's/@sha256:[0-9a-f]{64}//' "$tmp"/*.yaml; cd "$tmp"
              ''
            else
              ""
          }kubectl apply --server-side --force-conflicts -f .
        '';
      };
    })

    # Switching the gateway back from Cilium's (ingress.implementation): Cilium
    # made a LoadBalancer Service for the Gateway, holding its address, and
    # leaves it once the Gateway isn't its class anymore; the Gateway stays (it's
    # protected), so nothing else removes it. Once the Gateway is on Traefik's
    # class, the master deletes it, freeing the address for Traefik's Service.
    # Cilium also leaves its status on routes: one created while its operator
    # still ran with the Gateway API (Argo CD's UI route, back with Traefik)
    # keeps Cilium's "Accepted=False NoMatchingParent" for good, which Argo CD
    # reads as Degraded: the app-of-apps then never prunes the old app. Once
    # the operator runs without the Gateway API, the master removes Cilium's
    # entries from the routes' status. And its Envoy config for the Gateway
    # (CiliumEnvoyConfig cilium-gateway-<name>), which nothing else removes
    # either. Traefik's pod, created while Cilium's agent restarted, can lose
    # its network for good (never Ready: its Service has no backend, and its
    # app never syncs): once Cilium has settled, a Traefik pod that isn't
    # Ready, or is older than the agent, is deleted once, to start anew.
    {
      systemd.services.nixlab-gateway-handover =
        mkIf
          (
            derived.layers.ingress
            && derived.networkStack == "cilium"
            && derived.ingressImplementation == "traefik"
          )
          {
            description = "Free the gateway's address and routes from what Cilium left";
            after = [ "k3s.service" ];
            wants = [ "k3s.service" ];
            wantedBy = [ "multi-user.target" ];
            path = [
              pkgs.kubectl
              pkgs.jq
            ];
            environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
            script = ''
              until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
              svc=cilium-gateway-${derived.gateway.name}
              ns=${derived.gateway.namespace}
              cilium=io.cilium/gateway-controller
              # The routes with a status entry of Cilium's, one JSON per line.
              stale() {
                kubectl get httproutes.gateway.networking.k8s.io -A -o json 2>/dev/null \
                  | jq -c --arg c "$cilium" '.items[]? | select(any(.status.parents[]?; .controllerName == $c))'
              }
              # Cilium's Envoy configs for nixlab's Gateways, by name.
              envoyConfigs() {
                kubectl -n "$ns" get ciliumenvoyconfigs.cilium.io -o name 2>/dev/null | grep '/cilium-gateway-' || true
              }
              # Kept until Traefik is Ready (across failed runs and reboots):
              # "pending", a handover whose Traefik check hasn't passed yet
              # (so a rerun checks it again, even with nothing of Cilium's
              # left); "restarted", the Traefik pods it deleted (name, UID),
              # so none is ever deleted a second time.
              state=''${STATE_DIRECTORY:-/var/lib/nixlab-gateway-handover}
              mkdir -p "$state"
              if [ ! -e "$state/pending" ] && ! kubectl -n "$ns" get service "$svc" >/dev/null 2>&1 \
                && [ -z "$(stale)" ] && [ -z "$(envoyConfigs)" ]; then
                exit 0
              fi
              touch "$state/pending"
              # Wait for the Gateway to be Traefik's (the new render applied).
              for _ in $(seq 360); do
                class=$(kubectl -n "$ns" get gateway ${derived.gateway.name} -o jsonpath='{.spec.gatewayClassName}' 2>/dev/null || true)
                [ "$class" = traefik ] && break
                sleep 10
              done
              [ "$class" = traefik ] || { echo "The Gateway isn't Traefik's yet"; exit 1; }
              kubectl -n "$ns" delete service "$svc" --ignore-not-found
              echo "Removed Cilium's leftover Service $svc."
              # Cilium's operator without the Gateway API: its settings changed
              # and it restarted on them (backends/network/cilium-app.nix). Its
              # settings unreadable: unknown, so waited for, never taken as off.
              # (Without the key, the chart leaves the Gateway API off.)
              for _ in $(seq 180); do
                api=$(
                  set -o pipefail
                  kubectl -n kube-system get configmap cilium-config -o json 2>/dev/null | jq -r '.data["enable-gateway-api"] // "false"'
                ) || api=unknown
                [ "$api" = false ] && break
                sleep 10
              done
              [ "$api" = false ] || { echo "Cilium's Gateway API isn't off (enable-gateway-api: $api)"; exit 1; }
              kubectl -n kube-system rollout status deployment/cilium-operator --timeout=15m
              kubectl -n kube-system rollout status daemonset/cilium --timeout=15m
              # Its Envoy config for the Gateway: without the Gateway API, no
              # one removes it.
              for c in $(envoyConfigs); do
                kubectl -n "$ns" delete "$c" --ignore-not-found
                echo "Removed Cilium's leftover Envoy config $c."
              done
              # Its entries, removed until none comes back (an operator on its
              # way out may still write one). Once per activation is enough:
              # from here on the operator runs without the Gateway API, so
              # nothing writes Cilium's status on a route again.
              for _ in $(seq 10); do
                routes=$(stale)
                [ -z "$routes" ] && break
                while read -r r; do
                  parents=$(jq -c --arg c "$cilium" '[.status.parents[] | select(.controllerName != $c)]' <<<"$r")
                  kubectl -n "$(jq -r .metadata.namespace <<<"$r")" patch httproute "$(jq -r .metadata.name <<<"$r")" \
                    --subresource=status --type=merge -p "{\"status\":{\"parents\":$parents}}"
                  echo "Removed Cilium's status from route $(jq -r '.metadata.namespace + "/" + .metadata.name' <<<"$r")."
                done <<<"$routes"
                sleep 30
              done
              [ -z "$(stale)" ] || { echo "Cilium's status keeps coming back on routes"; exit 1; }
              # Traefik's pods Ready. One created before Cilium's agent was
              # Ready again, or Running but not Ready for 5 minutes, lost its
              # network across the agent's restart: deleted once (its
              # Deployment starts a new one), then waited for again. Bounded:
              # once per handover, reruns included; still not Ready, the unit
              # fails, saying so (systemd reruns it: the check, no more restarts).
              traefik() {
                kubectl -n "$ns" get pods -l app.kubernetes.io/name=traefik \
                  --field-selector=status.phase!=Succeeded,status.phase!=Failed -o json
              }
              isReady='any(.status.conditions[]?; .type == "Ready" and .status == "True")'
              traefikReady() {
                for _ in $(seq "$1"); do
                  [ "$(traefik | jq -r "(.items | length > 0) and all(.items[]; $isReady)")" = true ] && return 0
                  sleep 10
                done
                return 1
              }
              # $1: "<name> <uid>" lines.
              restart() {
                while read -r p uid; do
                  echo "$p $uid" >>"$state/restarted"
                  kubectl -n "$ns" delete pod "$p" --ignore-not-found --wait=false
                  echo "Restarted Traefik's pod $p ($2)."
                done <<<"$1"
              }
              restarted() { [ -s "$state/restarted" ]; }
              pods='.metadata.name + " " + .metadata.uid'
              agent=$(
                kubectl -n kube-system get pods -l k8s-app=cilium -o json \
                  | jq -r "[.items[] | .status.conditions[]? | select(.type == \"Ready\" and .status == \"True\") | .lastTransitionTime] | max // empty"
              )
              if [ -n "$agent" ] && ! restarted; then
                old=$(traefik | jq -r --arg t "$agent" ".items[] | select(.metadata.creationTimestamp < \$t) | $pods")
                if [ -n "$old" ]; then
                  restart "$old" "created before Cilium's agent was Ready again, at $agent"
                fi
              fi
              if ! traefikReady 30; then
                stuck=$(traefik | jq -r ".items[] | select(.status.phase == \"Running\" and ($isReady | not)) | $pods")
                if restarted || [ -z "$stuck" ]; then
                  echo "Traefik isn't Ready: kubectl -n $ns get pods -l app.kubernetes.io/name=traefik"
                  exit 1
                fi
                restart "$stuck" "Running but not Ready"
                traefikReady 60 || { echo "Traefik isn't Ready, even restarted: kubectl -n $ns get pods -l app.kubernetes.io/name=traefik"; exit 1; }
              fi
              rm -f "$state/pending" "$state/restarted"
              echo "Traefik is Ready."
            '';
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              Restart = "on-failure";
              RestartSec = 60;
              StateDirectory = "nixlab-gateway-handover";
            };
          };
    }

    # Switching engines (or turning GitOps off) on a running cluster: the
    # engines not in use are removed first, leaving what they deployed for the
    # one in use (or k3s' auto-deploy) to take over. A no-op on every other
    # boot.
    {
      systemd.services.nixlab-gitops-handover =
        let
          others = lib.filterAttrs (key: _: engine == null || key != derived.gitopsEngine) gitops.engines;
          steps = lib.mapAttrsToList (_: e: e.uninstall { inherit pkgs; }) others;
        in
        mkIf (others != { }) {
          description = "Remove the GitOps engines not in use, keeping what they deployed";
          after = [ "k3s.service" ];
          wants = [ "k3s.service" ];
          before =
            lib.optional (engine != null)
              "${
                (engine.bootstrap {
                  inherit pkgs nixidyEnv;
                  k8sVars = derived;
                }).name
              }.service";
          wantedBy = [ "multi-user.target" ];
          path = lib.unique (lib.concatMap (s: s.path) steps);
          environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
          script = ''
            until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
            ${lib.concatMapStrings (s: "(\n${s.script}\n)\n") steps}
          '';
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = 30;
          };
        };
    }

    # Zero-touch bootstrap: the GitOps engine (gitops/<engine>) installs
    # itself from the same render CI produces, once, on a fresh cluster.
    (mkIf (engine != null && cfg.bootstrap) (
      let
        # (Offline VM tests: the render without image digests, see stripImageDigests.)
        env =
          if cfg.stripImageDigests then
            nixidyEnv
            // {
              environmentPackage = pkgs.runCommand "nixlab-render-by-tag" { } ''
                cp -rL ${nixidyEnv.environmentPackage} $out; chmod -R u+w $out
                find $out -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
              '';
            }
          else
            nixidyEnv;
        b = engine.bootstrap {
          inherit pkgs;
          k8sVars = derived;
          nixidyEnv = env;
        };
      in
      {
        systemd.services.${b.name} = {
          inherit (b) description path script;
          after = [
            "k3s.service"
            "nixlab-age-key.service"
          ]
          ++ optional (network.bootstrap != null) "nixlab-network-bootstrap.service";
          wants = [
            "k3s.service"
            "nixlab-age-key.service"
          ]
          ++ optional (network.bootstrap != null) "nixlab-network-bootstrap.service";
          wantedBy = [ "multi-user.target" ];
          environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = 30;
          };
        };
      }
    ))
  ]);
}
