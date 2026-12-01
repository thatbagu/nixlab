# What each layer and feature switch turns on and off, and your overrides.
{
  apps,
  expect,
  hasApp,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  secretsScript,
}:

{
  # No variant renders an Ingress (nginx is gone) or a Bitnami image (no
  # longer maintained).
  no-legacy = pkgs.runCommand "no-legacy" { } ''
    for r in ${
      lib.concatMapStringsSep " " (lab: "${lab.nixidyEnv.environmentPackage}") (lib.attrValues labs)
    }; do
      if grep -rlE '^kind: Ingress$' "$r" >/dev/null; then echo "Ingress in $r:"; grep -rlE '^kind: Ingress$' "$r"; exit 1; fi
      if grep -rl 'bitnami' "$r" >/dev/null; then echo "Bitnami in $r:"; grep -rl 'bitnami' "$r"; exit 1; fi
    done
    touch $out
  '';

  # What each layer switch turns on and off.
  layers =
    let
      k3sFlags = lab: (master lab).services.k3s.extraFlags;
      manifests = lab: lib.attrNames (master lab).services.k3s.manifests;
    in
    expect "layers" [
      (is (apps labs.minimal.nixidyEnv == [ ]) "minimal: nothing is deployed on k3s")
      (is (!((master labs.minimal).systemd.services ? argocd-bootstrap)) "minimal: no Argo CD bootstrap")
      (is (manifests labs.minimal == [ ]) "minimal: nothing in k3s' auto-deploy directory")
      (is (
        secretsScript labs.minimal == "" && !hasApp labs.minimal.nixidyEnv "nixlab-secrets"
      ) "minimal: no secrets pushed")
      (is (
        !lib.hasInfix "--disable=servicelb" (k3sFlags labs.minimal)
        && !lib.hasInfix "--disable=local-storage" (k3sFlags labs.minimal)
      ) "minimal: k3s keeps its own load balancer and local storage")
      (is (apps labs.argocd-only.nixidyEnv == [ "argocd" ]) "argocd-only: just Argo CD")
      (is (
        (master labs.argocd-only).systemd.services ? argocd-bootstrap
      ) "argocd-only: Argo CD bootstraps")
      (is (!hasApp labs.no-gitops.nixidyEnv "argocd") "no-gitops: no Argo CD")
      (is (!((master labs.no-gitops).systemd.services ? argocd-bootstrap)) "no-gitops: no bootstrap")
      (is (
        lib.elem "nixlab-pihole" (manifests labs.no-gitops)
        && lib.elem "nixlab-wireguard" (manifests labs.no-gitops)
      ) "no-gitops: k3s gets every app from its auto-deploy directory")
      (is (manifests labs.default == [ ]) "with Argo CD, k3s' auto-deploy directory stays empty")
      (is (apps labs.flux-only.nixidyEnv == [ "flux" ]) "flux-only: just Flux")
      (is (
        (master labs.flux-only).systemd.services ? flux-bootstrap
        && !((master labs.flux-only).systemd.services ? argocd-bootstrap)
      ) "flux-only: Flux bootstraps, Argo CD doesn't")
      (is (
        !hasApp labs.flux.nixidyEnv "argocd" && manifests labs.flux == [ ]
      ) "flux: no Argo CD, nothing in k3s' auto-deploy directory")
      (is (
        !((master labs.default).systemd.services ? flux-bootstrap)
      ) "Argo CD (the default): no Flux bootstrap")
      (is (!hasApp labs.local-storage.nixidyEnv "longhorn") "local-storage: no Longhorn")
      (is (lib.hasInfix "local-path" (builtins.toJSON labs.local-storage.nixidyEnv.config.applications.wireguard.resources)) "local-storage: volumes use local-path")
      (is (
        !lib.hasInfix "--disable=local-storage" (k3sFlags labs.local-storage)
      ) "local-storage: k3s' local-path provisioner runs")
      (is (
        lib.hasInfix "--disable=servicelb" (k3sFlags labs.default)
        && lib.hasInfix "--disable=local-storage" (k3sFlags labs.default)
      ) "default: MetalLB and Longhorn replace k3s' load balancer and storage")
    ];

  # What each switch turns on and off.
  features =
    let
      example = (object labs.example-app "uptime-kuma" "Deployment" "uptime-kuma").spec.template.spec;
    in
    expect "features" [
      (is (
        labs.custom-network.nixosConfigurations.tworker.config.nixpkgs.hostPlatform.system
        == "aarch64-linux"
      ) "a node with system = aarch64-linux is built for ARM")
      (is (
        labs.default.nixosConfigurations.tmaster.config.time.timeZone == "UTC"
      ) "the default timezone is UTC")
      (is (
        !hasApp labs.default.nixidyEnv "nextcloud"
        &&
          hasApp
            (mkTestLab {
              overrides.apps.nextcloud = {
                enable = true;
                nixosImage = true;
              };
            }).nixidyEnv
            "nextcloud"
      ) "Nextcloud is a catalog app: off by default, on with apps.nextcloud.enable")
      (is (
        !hasApp labs.default.nixidyEnv "signal-proxy"
        && hasApp (mkTestLab { overrides.apps.signal-proxy.enable = true; }).nixidyEnv "signal-proxy"
      ) "the Signal proxy is a catalog app: off by default, on with apps.signal-proxy.enable")
      (is (hasApp labs.example-app.nixidyEnv "uptime-kuma") "apps/: extra app modules are deployed")
      (is (hasApp labs.scaffolded-app.nixidyEnv "scaffolded") "a new-app scaffold renders as an app")
      (is (
        example.affinity.nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution != [ ]
      ) "webApp prefers workers")
    ];

  # One machine (profile = "single"): what the platform leaves out, and k3s' own
  # load balancer and storage.
  single = expect "single" [
    (is (
      let
        apps' = apps labs.single.nixidyEnv;
      in
      !(lib.elem "longhorn" apps')
      && !(lib.elem "metallb" apps')
      && !(lib.elem "argocd" apps')
      && lib.elem "traefik" apps'
      && lib.elem "pihole" apps'
    ) "single: no Longhorn, MetalLB or Argo CD; the rest of the platform")
    (is (
      let
        c = master labs.single;
        f = c.services.k3s.extraFlags;
      in
      !lib.hasInfix "--cluster-init" f
      && !lib.hasInfix "--disable=servicelb" f
      && !lib.hasInfix "--disable=local-storage" f
    ) "single: k3s on SQLite (no etcd), with its own load balancer and local storage")
    (is (
      let
        svc = object labs.single "pihole" "Service" "pihole-web";
      in
      svc != null
      && svc.spec.type == "ClusterIP"
      && (object labs.default "pihole" "Service" "pihole-web").spec.type == "LoadBalancer"
    ) "single: Pi-hole's web UI only through the gateway (its port 80 would clash)")
    (is (lib.hasInfix "192.168.1.50 pihole.home" (builtins.toJSON labs.single.nixidyEnv.config.applications.pihole.helm.releases.pihole.values)) "single: Pi-hole points names at the node's address")
  ];

  # Longhorn's settings for a homelab.
  longhorn = expect "longhorn" [
    (is (lib.hasInfix "node-down-pod-deletion-policy: \"delete-both-statefulset-and-deployment-pod\""
      (object labs.default "longhorn" "ConfigMap" "longhorn-default-setting").data."default-setting.yaml"
    ) "longhorn: apps on a dead node start elsewhere by themselves")
    (is
      (
        !(lib.any (
          o: o.kind == "Job" && o.metadata.name == "longhorn-pre-upgrade"
        ) labs.default.nixidyEnv.config.applications.longhorn.objects)
      )
      "longhorn: no pre-upgrade hook (on a fresh cluster it waits forever for a service account the sync itself creates)"
    )
  ];

  # Your changes to nixlab's own apps and nodes (vars.nix overrides).
  overrides =
    let
      lab = mkTestLab {
        overrides.overrides = {
          traefik.values.deployment.replicas = 2;
          pihole.values.admin = {
            passwordKey = "pw";
            extra.enabled = true;
          };
          nixos.time.timeZone = "Asia/Almaty";
        };
      };
      full = mkTestLab {
        overrides = {
          monitoring = {
            enable = true;
            flavor = "full";
          };
          overrides.monitoring.releases.kube-prometheus-stack.prometheus.prometheusSpec.retention = "90d";
        };
      };
      values =
        lab: app: rel:
        lab.nixidyEnv.config.applications.${app}.helm.releases.${rel}.values;
      refused =
        o:
        !(builtins.tryEval (mkTestLab { overrides.overrides = o; }).nixidyEnv.environmentPackage.drvPath)
        .success;
      messages =
        o:
        map (a: a.message) (
          lib.filter (a: !a.assertion)
            (mkTestLab { overrides.overrides = o; }).nixidyEnv.config.nixidy.assertions
        );
    in
    expect "overrides" [
      (is (lib.any (lib.hasPrefix "vars.nix overrides.traefk: there's no app traefk (the apps: ")
        (messages {
          traefk.values.x = 1;
        })
      ) "a misspelled app gets nixlab's message, with the app names")
      (is (
        (values lab "traefik" "traefik").deployment.replicas == 2
        && (values labs.default "traefik" "traefik").deployment.replicas == 1
      ) "an app's Helm value, over nixlab's")
      (is (
        (values lab "pihole" "pihole").admin.passwordKey == "pw"
        && (values lab "pihole" "pihole").admin.extra.enabled
        && (values lab "pihole" "pihole").admin.existingSecret == "pihole-admin"
      ) "a value nixlab sets is replaced, a new one added, the rest stay")
      (is (
        (values full "monitoring" "kube-prometheus-stack").prometheus.prometheusSpec.retention == "90d"
      ) "a release not named like its app (releases.<release>)")
      (is (
        (master lab).time.timeZone == "Asia/Almaty"
      ) "overrides.nixos reaches the nodes, over nixlab's")
      (is (refused { traefk.values.x = 1; }) "a misspelled app is refused, not made")
      (is (refused { monitoring.values.x = 1; }) "a release the app doesn't have is refused")
    ];

}
