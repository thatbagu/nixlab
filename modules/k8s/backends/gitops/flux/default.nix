# Flux as nixlab's GitOps engine: the interface is in ../default.nix.
{ lib }:

{
  name = "Flux";
  # For the website's Apps page and docs/catalog.md's "Built in" table
  # (lib/build/catalog-site.nix).
  description = "Deploys everything from Git, lighter than Argo CD, with no web UI of its own.";
  homepage = "https://fluxcd.io/";
  # homarr-labs/dashboard-icons' svg/flux-cd.svg (pins/default.nix icons).
  icon = "flux-cd";
  # standard (docs/catalog-entries.md, "Core provider tiers"): Argo CD is
  # GitOps' core engine.
  tier = "standard";
  # Flux itself and flux-apps/, as a nixidy module (self-gated on vars.flux).
  module = ./app.nix;

  # Never let Flux delete storage, CRDs or namespaces: not by pruning, and
  # not when their Kustomization goes.
  protect = _obj: { "kustomize.toolkit.fluxcd.io/prune" = "disabled"; };

  # The master's one-time install on a fresh cluster
  # (modules/nixos/cluster/bootstrap/gitops.nix).
  bootstrap =
    {
      pkgs,
      nixidyEnv,
      k8sVars,
    }:
    {
      name = "flux-bootstrap";
      description = "Install Flux on a fresh cluster";
      path = [
        pkgs.kubectl
        pkgs.coreutils
      ];
      script =
        let
          env = nixidyEnv.environmentPackage;
        in
        ''
          set -eo pipefail
          ${import ../wait-crds.nix}

          # CRDs first, and established, before what uses them.
          apply_dir() {
            (
              cd "$1"
              shopt -s nullglob
              crds=(CustomResourceDefinition-*.yaml)
              if [ ''${#crds[@]} -gt 0 ]; then
                kubectl apply --server-side --force-conflicts $(printf -- '-f %s ' "''${crds[@]}")
                wait_established 120 $(printf -- '-f %s ' "''${crds[@]}")
              fi
              kubectl apply --server-side --force-conflicts -f .
            )
          }
          ${lib.optionalString k8sVars.layers.storage ''
            # Longhorn's Kustomization is suspended (the master applies new
            # versions when that's safe, storage.longhorn.autoUpdate, or you do), but
            # on a fresh cluster nothing has applied it, and apps with volumes
            # wait for it: apply it this once, and check it came up. Its
            # manager records the version it runs (the Setting
            # current-longhorn-version) once it has started.
            longhorn_installed() {
              kubectl -n longhorn-system get settings.longhorn.io current-longhorn-version >/dev/null 2>&1
            }
            install_longhorn() {
              echo "Installing Longhorn for the first time..."
              for attempt in $(seq 5); do
                apply_dir ${env}/longhorn && break
                [ "$attempt" -lt 5 ] || exit 1
                sleep 10
              done
              # Until its manager runs; the unit retries after 30 minutes.
              if kubectl -n longhorn-system wait --for=create \
                settings.longhorn.io/current-longhorn-version --timeout=1800s >/dev/null; then
                echo "Longhorn is running."
                # The master's gated sync (storage.longhorn.autoUpdate) needn't
                # apply this render again: it was applied here.
                { mkdir -p /var/lib/nixlab-longhorn-update \
                  && echo "${
                    nixidyEnv.config.applications.longhorn.annotations."nixlab.dev/longhorn-render"
                  } applied bootstrap" >/var/lib/nixlab-longhorn-update/last; } 2>/dev/null || true
                return 0
              fi
              echo "Longhorn's manager hasn't started after 30 minutes: kubectl -n longhorn-system get pods" >&2
              exit 1
            }
          ''}

          wait_api

          if kubectl -n flux-system get kustomizations.kustomize.toolkit.fluxcd.io apps >/dev/null 2>&1; then
            ${lib.optionalString k8sVars.layers.storage ''
              # A bootstrap that stopped before Longhorn came up finishes that.
              if ! longhorn_installed; then install_longhorn; fi
            ''}
            echo "Flux is already bootstrapped; it manages itself from here."
            exit 0
          fi

          echo "Installing Flux..."
          kubectl create namespace flux-system --dry-run=client -o yaml | kubectl apply -f -
          apply_dir ${env}/flux

          echo "Creating the Kustomizations..."
          kubectl apply --server-side --force-conflicts -f ${env}/flux-apps
          ${lib.optionalString k8sVars.layers.storage "install_longhorn"}
          echo "Done. Watch it converge: kubectl -n flux-system get kustomizations"
        '';
    };

  # Removing Flux from a running cluster when another engine takes over (or
  # GitOps is turned off), leaving everything it deployed in place: its
  # Kustomizations stop pruning and reconciling before they go (deleting one
  # that prunes deletes what it deployed), then the controllers, then Flux.
  uninstall =
    { pkgs }:
    {
      path = [
        pkgs.kubectl
        pkgs.gnugrep
        pkgs.coreutils
      ];
      script = ''
        if ! kubectl get crd kustomizations.kustomize.toolkit.fluxcd.io >/dev/null 2>&1; then exit 0; fi
        echo "Removing Flux; what it deployed stays."
        kubectl get kustomizations.kustomize.toolkit.fluxcd.io -A -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}' \
          | while read -r ns n; do kubectl -n "$ns" patch kustomizations.kustomize.toolkit.fluxcd.io "$n" --type merge -p '{"spec":{"prune":false,"suspend":true}}'; done
        kubectl -n flux-system scale deployment --all --replicas=0 || true
        kubectl -n flux-system wait --for=delete pod --all --timeout=120s || true
        for crd in $(kubectl get crd -o name | grep '\.toolkit\.fluxcd\.io$'); do
          r=''${crd#*/}
          kubectl get "$r" -A -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}' \
            | while read -r ns n; do kubectl -n "$ns" patch "$r" "$n" --type merge -p '{"metadata":{"finalizers":null}}' >/dev/null; done
          kubectl delete "$r" -A --all --wait=false >/dev/null
        done
        kubectl delete namespace flux-system --ignore-not-found --timeout=300s
        kubectl get crd -o name | grep '\.toolkit\.fluxcd\.io$' | xargs -r kubectl delete --ignore-not-found
        kubectl delete clusterrole,clusterrolebinding -l app.kubernetes.io/instance=flux --ignore-not-found
        echo "Flux removed."
      '';
    };

  # `flux get kustomizations`, `flux resume kustomization longhorn`, ...
  cli = pkgs: [ pkgs.fluxcd ];

  # Its metrics (monitoring.nix passes its helpers): the controllers' pods,
  # and its readiness through kube-state-metrics.
  monitoring =
    { namespace, ... }:
    let
      # Flux's readiness (the FluxNotReady alert): kube-state-metrics reads its
      # Kustomizations and GitRepository, as Flux's monitoring guide does (the
      # controllers themselves don't export it).
      stateMetrics = {
        rbac.extraRules = [
          {
            apiGroups = [
              "kustomize.toolkit.fluxcd.io"
              "source.toolkit.fluxcd.io"
            ];
            resources = [
              "kustomizations"
              "gitrepositories"
            ];
            verbs = [
              "list"
              "watch"
            ];
          }
        ];
        customResourceState = {
          enabled = true;
          config.spec.resources =
            map
              (gvk: {
                groupVersionKind = gvk // {
                  version = "v1";
                };
                metricNamePrefix = "gotk";
                metrics = [
                  {
                    name = "resource_info";
                    help = "The current state of a Flux ${gvk.kind}.";
                    each = {
                      type = "Info";
                      info.labelsFromPath.name = [
                        "metadata"
                        "name"
                      ];
                    };
                    labelsFromPath = {
                      exported_namespace = [
                        "metadata"
                        "namespace"
                      ];
                      ready = [
                        "status"
                        "conditions"
                        "[type=Ready]"
                        "status"
                      ];
                      suspended = [
                        "spec"
                        "suspend"
                      ];
                    };
                  }
                ];
              })
              [
                {
                  group = "kustomize.toolkit.fluxcd.io";
                  kind = "Kustomization";
                }
                {
                  group = "source.toolkit.fluxcd.io";
                  kind = "GitRepository";
                }
              ];
        };
      };

      # Flux's controllers have no metrics Service: their pods are scraped.
      fluxControllers = [
        "source-controller"
        "kustomize-controller"
      ];
      fluxPodMonitor = {
        apiVersion = "monitoring.coreos.com/v1";
        kind = "PodMonitor";
        metadata = {
          name = "flux";
          inherit namespace;
        };
        spec = {
          namespaceSelector.matchNames = [ "flux-system" ];
          selector.matchExpressions = [
            {
              key = "app";
              operator = "In";
              values = fluxControllers;
            }
          ];
          podMetricsEndpoints = [
            {
              port = "http-prom";
              interval = "60s";
            }
          ];
        };
      };
      fluxScrape = {
        job_name = "flux";
        scrape_interval = "60s";
        kubernetes_sd_configs = [
          {
            role = "pod";
            namespaces.names = [ "flux-system" ];
          }
        ];
        relabel_configs = [
          {
            source_labels = [
              "__meta_kubernetes_pod_label_app"
              "__meta_kubernetes_pod_container_port_name"
            ];
            regex = "(${lib.concatStringsSep "|" fluxControllers});http-prom";
            action = "keep";
          }
        ];
      };
    in
    {
      objects = [ fluxPodMonitor ];
      scrapeConfigs = [ fluxScrape ];
      kubeStateMetrics = stateMetrics;
    };
  # Where the master puts the SOPS age key for decrypting Secrets
  # (platform/core/secrets.nix): the Secret sops-age, this namespace and
  # entry; its kustomize-controller takes the *.agekey entries of the Secret a Kustomization names.
  sopsKey = {
    namespace = "flux-system";
    entry = "age.agekey";
  };

  # Nothing besides the files: the Kustomization decrypts them (app.nix,
  # apps with sopsDecrypt).
  secretsFiles = _: { };

  # Its alerts in core/monitoring/rules.nix start with this.
  alertPrefix = "Flux";
}
