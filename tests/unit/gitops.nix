# GitOps and upgrades: Argo CD's bootstrap, Flux, continuous deploys (comin),
# a binary cache, and the nodes' nightly upgrades.
{
  apps,
  baseVars,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  pkgs,
  testLib,
}:

{
  # modules/k8s/backends/gitops/default.nix derives `engines` from
  # <engine>/ folders (builtins.readDir), the same pattern core/dns/
  # derives its `providers` from; gitops.engine's enum (modules/vars/
  # options.nix) is those same engines. Read independently here (not the
  # module's own derivation) so a folder added without an engine wired up
  # (or the reverse) fails this, not just silently working.
  engines =
    let
      gitops = import ../../modules/k8s/backends/gitops { inherit lib; };
      engineFolders = lib.attrNames (
        lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../../modules/k8s/backends/gitops)
      );
    in
    expect "engines" [
      (is (
        lib.attrNames gitops.engines == lib.sort lib.lessThan engineFolders
      ) "gitops.engines' keys are exactly backends/gitops/'s engine folders, lexically sorted")
      (is
        (lib.all (e: builtins.pathExists (../../modules/k8s/backends/gitops + "/${e}/app.nix")) (
          lib.attrNames gitops.engines
        ))
        "every engine has its own app.nix controller module, in gitops.kubernetesModules (modules/k8s/nixidy.nix imports it in one line)"
      )
    ];

  # Flux (gitops.engine = "flux"): flux-apps/ in the render.
  flux =
    let
      lab = labs.flux;
      fluxObjects =
        lab:
        map (f: builtins.fromJSON f.text) (
          lib.attrValues (
            lib.filterAttrs (path: _: lib.hasPrefix "flux-apps/" path) lab.nixidyEnv.config.nixidy.extraFiles
          )
        );
      fluxApp =
        lab: name:
        lib.findFirst (o: o.kind == "Kustomization" && o.metadata.name == name) null (fluxObjects lab);
      dependsOn = lab: name: map (d: d.name) ((fluxApp lab name).spec.dependsOn or [ ]);
    in
    expect "flux" [
      (is (lib.all (name: fluxApp lab name != null) (apps lab.nixidyEnv)) "every app has a Kustomization")
      (is (
        (fluxApp lab "apps").spec.path == "./flux-apps" && (fluxApp lab "apps").spec.prune
      ) "the root Kustomization keeps flux-apps/ in sync")
      (is (lib.any (
        o:
        o.kind == "GitRepository"
        && o.spec.url == lab.nixidyEnv.config.nixidy.target.repository
        && o.spec.ref.branch == "k8s-rendered"
      ) (fluxObjects lab)) "the GitRepository is the rendered branch")
      (is (fluxApp lab "longhorn").spec.suspend "Longhorn is suspended (manual, like its Argo CD sync)")
      (is (lib.all (name: !(lib.elem "longhorn" (dependsOn lab name))) (
        apps lab.nixidyEnv
      )) "nothing waits for the suspended Longhorn")
      (is (
        dependsOn lab "metallb-config" == [ "metallb" ]
      ) "sync waves become dependsOn: MetalLB's config after MetalLB")
      (is (
        lib.elem "traefik" (dependsOn lab "pihole") && lib.elem "metallb-config" (dependsOn lab "pihole")
      ) "an app waits for the whole wave before it")
      (is (
        dependsOn lab "flux" == [ ] && dependsOn lab "nixlab-secrets" == [ ]
      ) "the first wave waits for nothing")
      (is (
        let
          created = map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") (fluxObjects lab));
          declared = lib.concatMap (
            app: map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") app.objects)
          ) (lib.attrValues lab.nixidyEnv.config.applications);
        in
        lib.all (name: lib.elem lab.nixidyEnv.config.applications.${name}.namespace (created ++ declared)) (
          apps lab.nixidyEnv
        )
      ) "every app's namespace is created (Flux doesn't, unlike Argo CD)")
      (is (lib.all (
        o: o.kind != "Namespace" || o.metadata.annotations."kustomize.toolkit.fluxcd.io/prune" == "disabled"
      ) (fluxObjects lab)) "Flux never deletes the namespaces it creates")
      # An app no longer rendered goes with what it deployed (Argo CD deletes
      # its objects; volumes, CRDs, namespaces and the Gateway stay), but
      # Longhorn: storage stays under volumes.
      (is (lib.hasInfix "resources-finalizer.argocd.argoproj.io/background" (builtins.readFile "${labs.default.nixidyEnv.environmentPackage}/apps/Application-traefik.yaml")) "a removed app's objects go with it (Argo CD's finalizer)")
      (is (
        !(lib.hasInfix "finalizers" (
          builtins.readFile "${labs.default.nixidyEnv.environmentPackage}/apps/Application-longhorn.yaml"
        ))
      ) "but not Longhorn's: turning it off leaves storage in place")
      # Cilium's gateway has its GatewayClass (the chart's "auto" can't see
      # the cluster from a render).
      (is
        (
          builtins.pathExists "${labs.cilium-gateway.nixidyEnv.environmentPackage}/cilium-gateway/GatewayClass-cilium.yaml"
          && !(builtins.pathExists "${labs.cilium-gateway.nixidyEnv.environmentPackage}/cilium/GatewayClass-cilium.yaml")
        )
        "Cilium's gateway: the GatewayClass cilium exists, with the Gateway API's CRDs (not in Cilium's app, which goes first)"
      )
      # Cilium's settings reach its running pods (they read them at start).
      (is (
        let
          r = labs.cilium-gateway.nixidyEnv.environmentPackage;
        in
        lib.hasInfix "cilium.io/cilium-configmap-checksum" (
          builtins.readFile "${r}/cilium/Deployment-cilium-operator.yaml"
        )
        && lib.hasInfix "cilium.io/cilium-configmap-checksum" (
          builtins.readFile "${r}/cilium/DaemonSet-cilium.yaml"
        )
      ) "a change to Cilium's settings restarts its operator and agents")
      # Switching gateways (gateway.implementation): the old app's removal
      # leaves the Gateway (and its certificates) for the new one to adopt.
      (is (lib.hasInfix "Delete=false" (builtins.readFile "${labs.default.nixidyEnv.environmentPackage}/traefik/Gateway-nixlab.yaml")) "the Gateway is never deleted by Argo CD (it moves between implementations' apps)")
      (is (lib.hasInfix "kustomize.toolkit.fluxcd.io/prune: disabled" (builtins.readFile "${labs.flux.nixidyEnv.environmentPackage}/traefik/Gateway-nixlab.yaml")) "nor by Flux")
      (is (fluxObjects labs.default == [ ]) "Argo CD (the default): no flux-apps/")
      (is (
        let
          g = import ../../modules/k8s/backends/gitops { inherit lib; };
        in
        lib.all (e: lib.all (f: e ? ${f}) g.interface) (lib.attrValues g.engines)
      ) "every GitOps engine provides the whole interface (gitops/default.nix)")
      (is (
        let
          g = import ../../modules/k8s/backends/gitops { inherit lib; };
        in
        lib.all (
          e:
          lib.elem e.tier [
            "core"
            "standard"
          ]
        ) (lib.attrValues g.engines)
        && lib.count (e: e.tier == "core") (lib.attrValues g.engines) == 1
        && g.engines.argocd.tier == "core"
      ) "Core provider tiers: exactly one GitOps engine is core, Argo CD (gitops.engine's default)")
      # Cilium's gateway: NixOS' reverse-path filter drops its proxy's traffic
      # to the pods (off with Cilium, loose with flannel), and switching back to
      # Traefik frees the address Cilium's Service holds.
      (is (
        !(master labs.cilium).networking.firewall.checkReversePath
        && (master labs.default).networking.firewall.checkReversePath == "loose"
      ) "the reverse-path filter: off with Cilium (its proxy's traffic), loose with flannel")
      (is (
        (master labs.cilium).systemd.services ? nixlab-gateway-handover
        && !((master labs.cilium-gateway).systemd.services ? nixlab-gateway-handover)
        && !((master labs.default).systemd.services ? nixlab-gateway-handover)
      ) "with Cilium and Traefik, the master frees the gateway's address from Cilium's leftover Service")
      # A lab without Secrets has no age key: Argo CD's repo server (and its
      # KSOPS sidecar) starts anyway.
      (is (lib.hasInfix "optional: true" (builtins.readFile "${labs.argocd-only.nixidyEnv.environmentPackage}/argocd/Deployment-argocd-repo-server.yaml")) "Argo CD's repo server doesn't need the age key (labs without Secrets have none)")
      # Switching engines on a running cluster: the master removes the others
      # first (keeping what they deployed), before the new one's bootstrap.
      (is (
        let
          h = (master labs.default).systemd.services.nixlab-gitops-handover;
        in
        lib.hasInfix "Removing Flux" h.script
        && !(lib.hasInfix "Removing Argo CD" h.script)
        && lib.elem "argocd-bootstrap.service" h.before
      ) "Argo CD in use: the master removes Flux, if it's there, before Argo CD's bootstrap")
      (is (
        let
          h = (master labs.flux).systemd.services.nixlab-gitops-handover;
        in
        lib.hasInfix "Removing Argo CD" h.script
        && !(lib.hasInfix "Removing Flux" h.script)
        && lib.elem "flux-bootstrap.service" h.before
      ) "Flux in use: the master removes Argo CD, if it's there, before Flux's bootstrap")
      (is (
        let
          s = (master labs.no-gitops).systemd.services.nixlab-gitops-handover.script;
        in
        lib.hasInfix "Removing Argo CD" s && lib.hasInfix "Removing Flux" s
      ) "GitOps off: the master removes either engine (k3s' auto-deploy takes over)")
      (is (
        let
          s = (master labs.flux).systemd.services.nixlab-gitops-handover.script;
        in
        lib.hasInfix ''{"metadata":{"finalizers":null}}'' s
      ) "the handover strips Argo CD's finalizers first: deleting an Application leaves its resources")
      (is (
        let
          n = import ../../modules/k8s/backends/network { inherit lib; };
        in
        lib.all (st: lib.all (f: st ? ${f}) n.interface) (lib.attrValues n.stacks)
      ) "every network stack provides the whole interface (network/default.nix)")
      (is (
        let
          n = import ../../modules/k8s/backends/network { inherit lib; };
        in
        lib.all (
          st:
          lib.elem st.tier [
            "core"
            "standard"
          ]
        ) (lib.attrValues n.stacks)
        && lib.count (st: st.tier == "core") (lib.attrValues n.stacks) == 1
        && n.stacks.flannel.tier == "core"
      ) "Core provider tiers: exactly one network stack is core, flannel (network.stack's default)")
      (is (
        let
          light =
            labs.flux-monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values;
          full = labs.flux-monitoring-full.nixidyEnv.config.applications.monitoring;
        in
        light.kube-state-metrics.customResourceState.enabled
        && lib.hasInfix ''"job_name":"flux"'' light.extraScrapeConfigs
        && full.helm.releases.kube-prometheus-stack.values.kube-state-metrics.customResourceState.enabled
        && lib.any (o: o.kind == "PodMonitor" && o.metadata.name == "flux") full.objects
      ) "monitoring: Flux's readiness (kube-state-metrics) and its controllers' metrics, both flavors")
    ];

  # Continuous deploys: comin instead of the nightly upgrade.
  continuous =
    let
      m = master labs.continuous;
      remote = lib.head m.services.comin.remotes;
      dirs = map (d: d.directory or d) m.environment.persistence."/persist".directories;
    in
    expect "continuous" [
      (is (m.services.comin.enable && !m.system.autoUpgrade.enable) "comin replaces the nightly upgrade")
      (is (
        remote.url == baseVars.gitRepository
        && remote.branches.main.name == "main"
        && remote.poller.period == 30
      ) "it follows main of gitRepository, every pollSeconds")
      (is (m.services.comin.hostname == "tmaster") "each node deploys its own configuration")
      (is (lib.all (d: lib.elem d dirs) [
        "/var/lib/comin"
        "/var/lib/nixlab"
        "/var/lib/nixlab-metrics"
      ]) "what it deployed is kept across reboots")
      (is (lib.hasInfix "nixlab_upgrade_success" (builtins.readFile m.services.comin.postDeploymentCommand)) "each deploy's result feeds NixlabUpgradeFailed")
      (is (
        let
          built = builtins.readFile m.services.comin.postBuildCommand;
        in
        lib.hasInfix ''[ "$COMIN_STATUS" = failed ] || exit 0'' built
        && lib.hasInfix "nixlab_upgrade_success" built
        && (master labs.default).services.comin.postBuildCommand == null
      ) "a commit that fails to build feeds NixlabUpgradeFailed too")
      (is (
        m.services.comin.deployConfirmer.mode == "without"
        && (
          labs.continuous.nixosConfigurations.tworker.config.services.comin.deployConfirmer == {
            mode = "auto";
            autoconfirm_duration = 60;
          }
        )
      ) "staggered: the master deploys at once, the worker a minute later")
      (is (
        !(master labs.default).services.comin.enable && (master labs.default).system.autoUpgrade.enable
      ) "nightly stays the default")
    ];

  # A binary cache for the nodes' upgrades.
  binary-cache =
    let
      m = master (mkTestLab {
        overrides.binaryCache = {
          url = "https://mylab.cachix.org";
          publicKey = "mylab.cachix.org-1:testkey=";
        };
      });
      d = master labs.default;
    in
    expect "binary-cache" [
      (is (lib.elem "https://mylab.cachix.org" m.nix.settings.substituters) "nodes download from it")
      (is (lib.elem "mylab.cachix.org-1:testkey=" m.nix.settings.trusted-public-keys) "and trust only what it signed")
      (is (!(lib.elem "https://mylab.cachix.org" d.nix.settings.substituters)) "unset: nothing changes")
    ];

  # Argo CD (the default engine): the master's bootstrap, and syncs that retry.
  argocd = expect "argocd" [
    (is
      (lib.all
        (
          lab:
          lib.all (
            objects:
            let
              waveOf = o: lib.toInt (o.metadata.annotations."argocd.argoproj.io/sync-wave" or "0");
              crds = lib.filter (o: o.kind == "CustomResourceDefinition") objects;
              rest = lib.filter (o: o.kind != "CustomResourceDefinition") objects;
            in
            crds == [ ]
            || rest == [ ]
            || lib.foldl' lib.max (-1000) (map waveOf crds) < lib.foldl' lib.min 1000 (map waveOf rest)
          ) (lib.attrValues lab.nixidyEnv.config.build._transformedObjects)
        )
        [
          labs.default
          labs.cilium-gateway
        ]
      )
      "every app syncs its CRDs in a wave before its other objects (the Gateway API's in traefik and cilium-gateway: a GatewayClass never meets an unserved CRD)"
    )
    (is ((master labs.default).systemd.services ? argocd-bootstrap) "the master bootstraps Argo CD")
    (is (
      !(labs.default.nixosConfigurations.tworker.config.systemd.services ? argocd-bootstrap)
    ) "workers don't")
    (is (
      let
        inherit ((master labs.default).systemd.services.argocd-bootstrap) script;
        after = lib.last (lib.splitString "Syncing Longhorn for the first time" script);
      in
      lib.hasInfix "Syncing Longhorn for the first time" script
      && lib.hasInfix "appprojects.argoproj.io default" (lib.head (lib.splitString "operation" after))
    ) "bootstrap: a fresh cluster syncs Longhorn once (manual-sync; the apps after it wait for it)")
    (is
      (
        let
          inherit ((master labs.default).systemd.services.argocd-bootstrap) script;
          parts = lib.splitString "already bootstrapped" script;
        in
        lib.length parts == 2
        && lib.hasInfix "Application-apps.yaml" (
          lib.head (lib.reverseList (lib.splitString "get applications.argoproj.io apps" (lib.head parts)))
        )
      )
      "bootstrap: on an existing cluster, the parent Application follows this nixlab version (nothing else manages it)"
    )
    (is
      (
        let
          apps = labs.default.nixidyEnv.config.applications;
        in
        apps.apps.syncPolicy.retry.limit == 60
        && apps.pihole.syncPolicy.retry.limit == 60
        && apps.pihole.syncPolicy.retry.backoff.maxDuration == "1m"
      )
      "every app (and the app-of-apps) retries a failed sync every minute, for an hour (60 attempts), not Argo CD's 5"
    )
    (is (
      labs.default.nixidyEnv.config.applications.argocd.helm.releases.argocd.values.configs.cm
        ? "resource.customizations.health.gateway.networking.k8s.io_Gateway"
    ) "argocd: a Gateway is healthy once accepted, while its certificates are still being issued")
  ];

  # The nodes' nightly upgrades (autoUpgrade).
  upgrades = expect "upgrades" [
    (is (
      (master labs.default).system.autoUpgrade.flake
      == "git+https://github.com/youruser/nixlab.git?ref=main#tmaster"
    ) "nodes self-upgrade from main of gitRepository")
    (is (
      (master labs.default).system.autoUpgrade.dates == "03:30"
      && labs.default.nixosConfigurations.tworker.config.system.autoUpgrade.dates == "03:45"
    ) "the master upgrades first, the worker spacingMinutes later")
    (is (
      !(master (mkTestLab {
        overrides.autoUpgrade.enable = false;
      })).system.autoUpgrade.enable
    ) "autoUpgrade can be turned off")
    (is (lib.hasInfix "sync -f /boot/" labs.default.nixosConfigurations.tworker.config.boot.loader.grub.extraInstallCommands) "the boot menu is flushed to disk right after an upgrade writes it (a power cut then boots the new system)")
  ];

  # The bootstrap's first Longhorn sync, its jq program run on the rendered
  # Application: the operation must carry the app's sync options (the
  # namespace gets created) and its retry (a failure isn't final).
  bootstrap-longhorn-sync =
    let
      inherit ((master labs.default).systemd.services.argocd-bootstrap) script;
      program = lib.head (lib.splitString "' \\" (lib.last (lib.splitString "jq -c '" script)));
    in
    testLib.mkSandboxTest {
      name = "bootstrap-longhorn-sync";
      runtimeInputs = with pkgs; [
        jq
        yq-go
      ];
      setup = ''
        yq -o json ${labs.default.nixidyEnv.environmentPackage}/apps/Application-longhorn.yaml > app.json
        jq -c ${lib.escapeShellArg program} app.json > op.json
      '';
      steps = [
        {
          desc = "it creates the namespace";
          succeed = "jq -e '.operation.sync.syncOptions | index(\"CreateNamespace=true\")' op.json";
        }
        {
          desc = "it retries as the app does (60 times; the loop starts it again after that)";
          succeed = "jq -e '.operation.retry.limit == 60' op.json";
        }
        {
          desc = "it syncs the rendered branch";
          succeed = "jq -e '.operation.sync.revision == \"k8s-rendered\"' op.json";
        }
      ];
    };
}
