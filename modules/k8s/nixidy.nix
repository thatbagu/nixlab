# Special arguments (from mkNixlab, lib/build/mk-nixlab.nix): vars (what
# nixlab derives from vars.nix: modules/vars/derived.nix), nixlab (lib/, with
# the catalog's apps: catalogApps, and the platform services `nix run .#new`
# left to fill in: unfinished), appsDir (apps/), extraAppModules (more app
# modules, e.g. tests).
{
  lib,
  vars,
  nixlab,
  config,
  appsDir,
  extraAppModules ? [ ],
  ...
}:

let
  gitops = import ./backends/gitops { inherit lib; };
  engine = gitops.selected vars;
  inherit (nixlab) network;
  inherit (nixlab) leftovers;

  # Every Namespace an app declares as an object (nixlab-secrets those its
  # Secrets go in, a chart its own, ...). Each namespace has one writer:
  # Argo CD's managed namespace metadata (below) is a second one, applied
  # with server-side apply over the object's labels and annotations at
  # every sync of the app (replacing its argocd.argoproj.io/sync-options,
  # Prune=false), so the declaring app went OutOfSync for good.
  declaredNamespaces = lib.unique (
    lib.concatMap (app: map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") app.objects)) (
      lib.attrValues (
        removeAttrs config.applications [
          "apps"
          "__bootstrap"
        ]
      )
    )
  );

  # What Argo CD keeps (Prune=false) stays out of its app's sync status
  # once the render no longer has it: else the app shows OutOfSync, and
  # ArgoAppOutOfSync fires, for as long as the object lives. (Only while
  # it's extraneous: a kept object that differs from the render still
  # counts.) Appends to existing compare-options.
  ignoreExtraneous =
    obj:
    let
      key = "argocd.argoproj.io/compare-options";
      existing = obj.metadata.annotations.${key} or "";
    in
    {
      ${key} = lib.concatStringsSep "," (
        lib.unique (lib.filter (o: o != "") (lib.splitString "," existing) ++ [ "IgnoreExtraneous" ])
      );
    };

  # Every app in apps/ is picked up automatically: apps/<name>.nix or
  # apps/<name>/default.nix. Names starting with "_" are skipped (examples,
  # disabled apps).
  appModules = lib.optionals (appsDir != null && builtins.pathExists appsDir) (
    lib.mapAttrsToList (name: _: appsDir + "/${name}") (
      lib.filterAttrs (
        name: type:
        !lib.hasPrefix "_" name
        && (
          (type == "regular" && lib.hasSuffix ".nix" name)
          || (type == "directory" && builtins.pathExists (appsDir + "/${name}/default.nix"))
        )
      ) (builtins.readDir appsDir)
    )
  );
  # The catalog's apps turned on in vars.nix (apps.<name>.enable): mkNixlab
  # evaluates them once for the lab (a special argument, so imports can use
  # it).
  catalog = nixlab.catalogApps;
  # A platform service `nix run .#new` wrote, and its switch, are refused
  # until they're filled in, naming what's left: mkNixlab finds them
  # (lib/build/unfinished.nix).
  inherit (nixlab) unfinished;

  # Every DNS provider (../core/dns/providers/<p>/) that has a kubernetes.nix:
  # lexically sorted (builtins.readDir's own order), so providers/ is the
  # one place a new provider needs its Kubernetes deployment added.
  dnsProvidersDir = ../core/dns/providers;
  kubernetesDnsImports =
    lib.concatMap
      (
        p:
        lib.optional (builtins.pathExists (dnsProvidersDir + "/${p}/kubernetes.nix")) (
          dnsProvidersDir + "/${p}/kubernetes.nix"
        )
      )
      (lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir dnsProvidersDir)));

  # Every GitOps engine (./backends/gitops/<engine>/) that has an app.nix
  # controller module (each self-gated: backends/gitops/default.nix):
  # lexically sorted, so backends/gitops/ is the one place a new engine
  # needs its controller added.
  gitopsEnginesDir = ./backends/gitops;
  gitopsAppImports =
    lib.concatMap
      (
        e:
        lib.optional (builtins.pathExists (gitopsEnginesDir + "/${e}/app.nix")) (
          gitopsEnginesDir + "/${e}/app.nix"
        )
      )
      (
        lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir gitopsEnginesDir))
      );

  # Every network stack (./backends/network/stacks/<stack>/, the same
  # folders as network/default.nix's own `stacks`) that has its own
  # nixidy app (stacks/<stack>/<stack>-app.nix, e.g. cilium-app.nix: not
  # every stack needs one).
  networkStacksDir = ./backends/network/stacks;
  networkStackNames = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir networkStacksDir)
  );
  networkAppImports = lib.concatMap (
    s:
    lib.optional (builtins.pathExists (networkStacksDir + "/${s}/${s}-app.nix")) (
      networkStacksDir + "/${s}/${s}-app.nix"
    )
  ) networkStackNames;
in

# nixidy environment for the homelab cluster. Each module defines its own
# `applications.<name>`: the platform (networking, storage, DNS, TLS, VPN) in
# ./platform, your apps in apps/ at the repo root.
#
# On every push to main, .github/workflows/k8s-render.yml renders this env and
# commits the YAML to the rendered branch (vars.renderedBranch), which Argo CD
# (or Flux: backends/gitops/flux/) syncs from.
# Preview locally with: nixlab render
{
  imports = [
    (lib.throwIf (unfinished != [ ]) (lib.concatStringsSep "\n" unfinished) { })
    # The shared nixlab.* options (healthchecks).
    ./interface.nix
  ]
  # The GitOps engines' controllers (each self-gated: backends/gitops/default.nix).
  ++ gitopsAppImports
  ++ [
    ./platform/core/longhorn.nix
  ]
  ++ networkAppImports
  ++ [
    ./native-apps.nix
    ./handover.nix
    # Isolation completed with the whole render (allowFrom by app, calls,
    # the automatic allows) and its report.
    ./isolation.nix
    ./platform/core/metallb.nix
    ./platform/core/gateway.nix
    ./platform/core/secrets.nix
    ./platform/core/edge.nix
    ./platform/core/backups.nix
    ./platform/core/app-backups.nix
    ./platform/core/monitoring.nix
    # Argo CD's, Longhorn's, Prometheus' and Alertmanager's UIs on routes.
    ./platform/core/web-uis.nix
    # Single sign-on's standalone providers (not the VPN pod's own, Dex's
    # niche: ./platform/vpn below).
    ./platform/core/sso.nix
  ]
  ++ kubernetesDnsImports
  ++ [
    ../core/dns/records/externaldns.nix
    ../core/tls/cert-manager.nix
    # The internal CA's certificate to download (https://ca.<domain>).
    ../core/tls/ca-page.nix
    ../core/dns/records/ddns.nix
    ./platform/vpn
    # Built-in optional apps.
    ./apps/status-page.nix
    ./apps/auth.nix
    # Your changes to them (vars.nix overrides).
    ./overrides.nix
  ]
  ++ catalog.modules
  ++ appModules
  ++ extraAppModules;

  # Extend every application with a sync wave and homelab defaults.
  nixidy.applicationImports = [
    # Every app (the app-of-apps too) retries a failed sync every minute at
    # most, not after Argo CD's 5 minutes: on a fresh cluster the waves wait
    # for images, certificates and each other for a while. The app-of-apps
    # creates the next wave's Applications only once the previous wave is
    # healthy, so its wait between attempts adds straight to how long a new
    # cluster takes (with 5 minutes, often half an hour; the bootstrap VM
    # tests timed out on it). But not forever: after an hour of attempts
    # (60) the sync ends as Failed (ArgoAppSyncFailed), so a sync that can't
    # work doesn't hold the app; the next commit starts a fresh one (Argo
    # CD's automated sync tries each new revision once more).
    (
      { lib, ... }:
      {
        syncPolicy.retry = lib.mkDefault {
          limit = 60;
          backoff = {
            duration = "15s";
            factor = 2;
            maxDuration = "1m";
          };
        };
      }
    )
    (
      { config, lib, ... }:
      {
        options.syncWave = lib.mkOption {
          type = lib.types.int;
          default = 0;
          description = "Argo CD sync wave of the Application within the app-of-apps.";
        };
        options.sopsDecrypt = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "The app carries SOPS-encrypted Secrets (platform/core/secrets.nix): Flux decrypts them.";
        };
        options.deployPath = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            The directory of the render the GitOps controller deploys, when it
            isn't the app's own (output.path): e.g. the app's objects plus extra
            files next to them (platform/core/secrets.nix).
          '';
        };
        options.handoverFor = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            This app is that app's takeover (its data restored before its
            workload exists: modules/k8s/handover.nix). Flux: that app's
            Kustomization depends on this one, and nothing else waits for it.
          '';
        };
        options.syncAlone = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Flux: nothing waits for this app and it waits for nothing; it retries
            until what it needs exists (e.g. namespaces other apps create).
          '';
        };
        config = {
          annotations."argocd.argoproj.io/sync-wave" = toString config.syncWave;
          syncPolicy.syncOptions = {
            createNamespace = lib.mkDefault true;
            pruneLast = lib.mkDefault true;
          };
        };
      }
    )
    # What nixlab made carries its mark, for the master to tidy up after a
    # removed app (modules/nixos/cluster/leftovers.nix): the namespaces
    # (those Argo CD creates for an app too; never Kubernetes' own) and each
    # volume, with its app. A namespace an app declares as an object gets it
    # on the object only (one writer: declaredNamespaces); Argo CD then only
    # creates it if it's missing, unlabelled, until its owner syncs.
    (
      { name, config, ... }:
      {
        syncPolicy.managedNamespaceMetadata =
          lib.mkIf (!lib.elem config.namespace (leftovers.systemNamespaces ++ declaredNamespaces))
            {
              labels = leftovers.namespaceLabels;
            };
        objectTransforms.nixlab-owner = {
          match.kind = [
            "PersistentVolumeClaim"
            "Namespace"
          ];
          update =
            obj:
            if obj.kind == "Namespace" then
              lib.optionalAttrs (!lib.elem obj.metadata.name leftovers.systemNamespaces) {
                metadata.labels = leftovers.namespaceLabels;
              }
            else
              # (An app's takeover's claims are the app's.)
              {
                metadata.labels.${leftovers.appLabel} =
                  if config.handoverFor != null then config.handoverFor else name;
              };
        };
      }
    )
  ];

  nixidy.target = {
    repository = vars.gitRepository;
    branch = vars.renderedBranch;
    rootPath = "./";
  };

  # Every app auto-syncs, self-heals and prunes unless it opts out.
  nixidy.defaults.syncPolicy.autoSync = {
    enable = true;
    selfHeal = true;
    prune = true;
  };

  # An app no longer rendered (turned off in vars.nix, a removed app file)
  # goes with what it deployed, not only its Application: Argo CD deletes
  # its objects in the background. Volumes, CRDs, namespaces and the Gateway
  # stay (protect-stateful, below). Longhorn opts out (platform/core/
  # longhorn.nix): storage isn't removed from under volumes.
  nixidy.defaults.finalizer = "background";

  # Never let the GitOps controller delete storage, CRDs (would cascade to
  # every CR), namespaces or the Gateway, whether by pruning or by deleting
  # its app: each engine says how (gitops/<engine>). The Gateway lives in its
  # implementation's app (traefik or cilium-gateway): switching
  # implementations (ingress.implementation) hands it over in place, with
  # its certificates, instead of deleting it with the old app. The Gateway
  # API's admission policy and its binding (its install, fetched by its
  # pinned hash: pins/default.nix's releases.gateway-api) stay with the
  # CRDs they guard. Argo CD's annotation is always there (it
  # predates the engines and does nothing without Argo CD).
  nixidy.objectTransforms.protect-stateful = {
    match =
      obj:
      lib.elem obj.kind [
        "PersistentVolumeClaim"
        "CustomResourceDefinition"
        "Namespace"
        "Gateway"
      ]
      || (
        lib.elem obj.kind [
          "ValidatingAdmissionPolicy"
          "ValidatingAdmissionPolicyBinding"
        ]
        && obj.metadata.annotations or { } ? "gateway.networking.k8s.io/bundle-version"
      );
    # (Not the lan apps' Gateway, Cilium's only: it goes with its app.)
    update =
      obj:
      lib.optionalAttrs (obj.kind != "Gateway" || obj.metadata.name == vars.gateway.name) {
        metadata.annotations =
          gitops.engines.argocd.protect obj
          // ignoreExtraneous obj
          // lib.optionalAttrs (engine != null && vars.gitopsEngine != "argocd") (engine.protect obj);
      };
  };

  # CRDs first, in every app: Argo CD syncs an app's objects wave by wave
  # and waits for a CRD to be Established before the next wave, so the
  # objects of its kinds (a GatewayClass, an HTTPRoute) never meet a CRD
  # that isn't served yet. In one wave, on a slow cluster, some of them
  # fail with "no matches for kind", and when another object of the wave
  # applied, Argo CD waits for that one's health instead of failing and
  # retrying: the app, and every wave after it, stalls for good. (Flux
  # applies CRDs before the rest by itself.) A CRD with a wave of its own
  # keeps it. (-2: an app's takeover and claims come next, -1:
  # modules/apps/handover/app.nix.)
  nixidy.objectTransforms.crds-first = {
    match =
      obj:
      obj.kind == "CustomResourceDefinition"
      && !(obj.metadata.annotations or { } ? "argocd.argoproj.io/sync-wave");
    update = _: { metadata.annotations."argocd.argoproj.io/sync-wave" = "-2"; };
  };

  # The Helm charts' own images by digest, not only by tag: each one
  # pins/default.nix pins gets its digest (lib/images.nix
  # pinChartImages), so a moved tag can't change what runs. Every app's
  # objects, after their charts' own transformers: nixlab's charts and yours
  # (an image that file doesn't have stays as it is).
  nixidy.objectTransforms.pin-chart-images = {
    match = nixlab.hasImages;
    replace = nixlab.pinChartImages;
  };

  # nixlab's LoadBalancer Services (at nginxIp, piholeIp, wireguardIp, Helm
  # charts' included) get no NodePorts when the load balancer doesn't need
  # them (network/default.nix lbNodePorts): a NodePort answers on every
  # node, from anywhere, around the firewall's input rules.
  nixidy.objectTransforms.lb-no-node-ports = lib.mkIf (!network.lbNodePorts vars.layers) {
    match =
      obj:
      obj.kind == "Service"
      && (obj.spec.type or "") == "LoadBalancer"
      && lib.elem (obj.spec.loadBalancerIP or null) (
        lib.filter (ip: ip != null) [
          vars.ipPools.nginxExternal
          vars.ipPools.pihole
          vars.ipPools.wireguard
        ]
      );
    update.spec.allocateLoadBalancerNodePorts = false;
  };
}
