# What each layer and feature switch turns on and off, and your overrides.
{
  apps,
  baseVars,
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
        && lib.elem "nixlab-nextcloud" (manifests labs.no-gitops)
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
  features = expect "features" [
    (is (lib.hasInfix "10.8.0.1/24" (builtins.toJSON labs.custom-network.nixidyEnv.config.applications.wireguard.resources)) "the VPN server takes .1 of vpn.subnet")
    (is (
      labs.custom-network.nixosConfigurations.tworker.config.nixpkgs.hostPlatform.system
      == "aarch64-linux"
    ) "a node with system = aarch64-linux is built for ARM")
    (is (
      labs.default.nixosConfigurations.tmaster.config.time.timeZone == "UTC"
    ) "the default timezone is UTC")
    (is (hasApp labs.default.nixidyEnv "externaldns-cloudflare") "Cloudflare on: ExternalDNS for Cloudflare deployed")
    (is (
      !hasApp labs.no-cloudflare.nixidyEnv "externaldns-cloudflare"
    ) "Cloudflare off: no ExternalDNS for Cloudflare")
    (is (!hasApp labs.no-cloudflare.nixidyEnv "cloudflare-ddns") "Cloudflare off: no DDNS")
    (is (!hasApp labs.no-cloudflare.nixidyEnv "signal-proxy") "Cloudflare off: no Signal proxy")
    (is (
      !lib.hasInfix "cloudflare-api-token" (secretsScript labs.no-cloudflare)
    ) "Cloudflare off: the token isn't pushed")
    (is (!hasApp labs.default.nixidyEnv "backups") "backups are off by default")
    (is (hasApp labs.default.nixidyEnv "nextcloud") "Nextcloud is on by default")
    (is (!hasApp labs.core-only.nixidyEnv "nextcloud") "nextcloud.enable = false: no Nextcloud")
    (is (
      !hasApp labs.default.nixidyEnv "signal-proxy"
      && hasApp (mkTestLab { overrides.apps.signal-proxy.enable = true; }).nixidyEnv "signal-proxy"
    ) "the Signal proxy is a catalog app: off by default, on with apps.signal-proxy.enable")
    (is (
      !hasApp labs.core-only.nixidyEnv "nextcloud-db-dump"
    ) "no Nextcloud: backups without the DB dump")
    (is (hasApp labs.core-only.nixidyEnv "backups") "no Nextcloud: volume backups still work")
    (is (
      !lib.hasInfix "nextcloud" (secretsScript labs.core-only)
    ) "no Nextcloud: none of its secrets are pushed")
    (is (
      !lib.hasInfix "caddy" (
        builtins.toJSON labs.core-only.nixidyEnv.config.applications.wireguard.resources
      )
    ) "no Nextcloud: the VPN pod runs without the Caddy proxy")
    (is (
      !lib.hasInfix "nextcloud" (
        builtins.toJSON labs.core-only.nixidyEnv.config.applications.pihole.resources
      )
    ) "no Nextcloud: no Nextcloud DNS record in Pi-hole")
    (is (
      hasApp labs.backups-s3.nixidyEnv "backups" && hasApp labs.backups-s3.nixidyEnv "nextcloud-db-dump"
    ) "backups on: backups and DB dump apps")
    (is (lib.hasInfix "backup-s3" (secretsScript labs.backups-s3)) "S3 backups: the S3 keys are pushed")
    (is (
      lib.hasInfix "AWS_ENDPOINTS: \\\"https://s3.example.com\\\"" (secretsScript labs.backups-s3)
      || lib.hasInfix "AWS_ENDPOINTS: \"https://s3.example.com\"" (secretsScript labs.backups-s3)
    ) "S3 backups: the endpoint is pushed")
    (is (lib.hasInfix "allow-recurring-job-while-volume-detached: true"
      (object labs.backups-s3 "longhorn" "ConfigMap" "longhorn-default-setting")
      .data."default-setting.yaml"
    ) "backups: detached volumes (Nextcloud's dumps) are backed up too")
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
        apps.apps.syncPolicy.retry.limit == -1
        && apps.pihole.syncPolicy.retry.limit == -1
        && apps.pihole.syncPolicy.retry.backoff.maxDuration == "1m"
      )
      "every app (and the app-of-apps) keeps retrying a failed sync instead of giving up after 5 attempts"
    )
    (is (
      labs.default.nixidyEnv.config.applications.argocd.helm.releases.argocd.values.configs.cm
      ? "resource.customizations.health.gateway.networking.k8s.io_Gateway"
    ) "argocd: a Gateway is healthy once accepted, while its certificates are still being issued")
    (is
      (
        let
          names = lab: map (p: p.name or "") (master lab).environment.systemPackages;
        in
        lib.elem "nixlab-restore-all" (names labs.app-backups)
        && lib.elem "nixlab-restore-nextcloud-db" (names labs.app-backups)
        && lib.elem "nixlab-restore-db" (names labs.app-backups)
        && !(lib.elem "nixlab-restore-all" (names labs.default))
      )
      "per-app backups: masters can restore everything as of a time, and Nextcloud's database and nixlab.database ones from a dump"
    )
    (is (
      let
        lab = mkTestLab {
          overrides = {
            monitoring.enable = true;
            backups = {
              target = "s3://homelab-backup@auto/longhorn";
              s3Endpoint = "https://r2.example.com";
              apps.enable = true;
            };
          };
        };
        scrape =
          lab.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs;
      in
      lib.hasInfix "\"job_name\":\"volsync\"" scrape
      && lib.hasInfix "insecure_skip_verify" scrape
      && !(lib.hasInfix "volsync" labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs)
    ) "monitoring: VolSync's metrics are scraped (AppBackupOutOfSync) when per-app backups are on")
    (is
      (
        let
          lightApp = labs.monitoring.nixidyEnv.config.applications.monitoring;
          light = lightApp.helm.releases.prometheus.values;
          full = labs.monitoring-full.nixidyEnv.config.applications.monitoring.objects;
          # A rendered Service's port names, and the light flavor scraping one.
          ports = app: name: map (p: p.name) (object labs.monitoring app "Service" name).spec.ports;
          scraped =
            job: service: port:
            lib.hasInfix ''"job_name":"${job}"'' light.extraScrapeConfigs
            && lib.hasInfix ''"regex":"${service};${port}"'' light.extraScrapeConfigs
            && lib.elem port (ports (if job == "alertmanager" then "monitoring" else job) service);
          monitorPort =
            name:
            (lib.head
              (lib.findFirst (o: o.kind == "ServiceMonitor" && o.metadata.name == name) null full).spec.endpoints
            ).port;
        in
        scraped "cert-manager" "cert-manager" (monitorPort "cert-manager")
        && scraped "longhorn" "longhorn-backend" (monitorPort "longhorn")
        && scraped "alertmanager" "prometheus-alertmanager" "http"
      )
      "monitoring: cert-manager, Longhorn and Alertmanager are scraped at ports their Services have (both flavors)"
    )
    (is
      (
        let
          rules =
            lib.concatMap (g: g.rules)
              labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.serverFiles."alerting_rules.yml".groups;
          missing = (lib.findFirst (r: (r.alert or "") == "ScrapeJobMissing") { expr = ""; } rules).expr;
        in
        lib.all (job: lib.hasInfix ''absent(up{job="${job}"})'' missing) [
          "longhorn"
          "cert-manager"
          "smartctl"
          "alertmanager"
          "argocd"
        ]
        && lib.any (r: (r.alert or "") == "AlertmanagerFailedToSendAlerts") rules
        && lib.any (r: (r.alert or "") == "NodeSystemdUnitFailed") rules
      )
      "monitoring (light): an alert for each of nixlab's scrape jobs that finds nothing, and for the pipeline's own failures"
    )
    (is
      (
        let
          np = lab: object lab "longhorn-monitoring" "NetworkPolicy" "longhorn-manager-metrics";
          chartNp = lab: object lab "longhorn" "NetworkPolicy" "longhorn-manager";
          prometheusLabels =
            (object labs.monitoring "monitoring" "Deployment" "prometheus-server")
            .spec.template.metadata.labels;
          allowsPrometheus =
            lab:
            let
              p = np lab;
            in
            p.metadata.namespace == "longhorn-system"
            # The pods the chart's own policy selects: longhorn-manager's.
            && p.spec.podSelector == (chartNp lab).spec.podSelector
            &&
              p.spec.ingress == [
                {
                  from = [
                    {
                      namespaceSelector.matchLabels."kubernetes.io/metadata.name" = "monitoring";
                      podSelector.matchLabels."app.kubernetes.io/name" = "prometheus";
                    }
                  ];
                  ports = [
                    {
                      protocol = "TCP";
                      port = 9500;
                    }
                  ];
                }
              ];
          app = labs.monitoring.nixidyEnv.config.applications.longhorn-monitoring;
          kustomization =
            name:
            (builtins.fromJSON
              labs.flux-monitoring.nixidyEnv.config.nixidy.extraFiles."flux-apps/Kustomization-${name}.yaml".text
            ).spec;
        in
        allowsPrometheus labs.monitoring
        && allowsPrometheus labs.monitoring-full
        && allowsPrometheus labs.flux-monitoring
        && (chartNp labs.monitoring).spec.podSelector.matchLabels == { app = "longhorn-manager"; }
        && prometheusLabels."app.kubernetes.io/name" == "prometheus"
        # Synced by itself, after Longhorn, unlike Longhorn's own app.
        && app.syncPolicy.autoSync.enable
        && app.syncWave > labs.monitoring.nixidyEnv.config.applications.longhorn.syncWave
        && !labs.monitoring.nixidyEnv.config.applications.longhorn.syncPolicy.autoSync.enable
        # One source of truth: the chart's policy no longer lists Prometheus.
        &&
          lib.all (r: !(lib.any (p: p.port == 9500) (r.ports or [ ])))
            (chartNp labs.monitoring).spec.ingress
        # Flux: its own Kustomization, not Longhorn's suspended one.
        && !((kustomization "longhorn-monitoring").suspend or false)
        && (kustomization "longhorn-monitoring").path == "./longhorn-monitoring"
        && (kustomization "longhorn").suspend
        && !hasApp labs.default.nixidyEnv "longhorn-monitoring"
        && !hasApp
          (mkTestLab {
            overrides = {
              monitoring.enable = true;
              longhorn.enable = false;
            };
          }).nixidyEnv
          "longhorn-monitoring"
      )
      "monitoring: Prometheus may reach longhorn-manager's metrics through nixlab's own NetworkPolicy, in an app that syncs by itself (Longhorn's waits for a manual sync), only with monitoring and Longhorn on"
    )
    (is (!hasApp labs.default.nixidyEnv "monitoring") "monitoring is off by default")
    (is (hasApp labs.monitoring.nixidyEnv "monitoring") "monitoring on: monitoring app")
    (is (lib.all (o: !(o.spec ? minReadySeconds)) (
      lib.filter (
        o: o.kind == "StatefulSet"
      ) labs.monitoring.nixidyEnv.config.applications.monitoring.objects
    )) "monitoring: no minReadySeconds: 0 (the API server drops it, so Argo CD would never be in sync)")
    (is (
      labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.server.resources.limits.memory
      == "1536Mi"
    ) "monitoring: Prometheus has room above a 3-node cluster's ~660Mi")
    (is (lib.elem "/spec/volumeClaimTemplates" labs.monitoring.nixidyEnv.config.applications.monitoring.ignoreDifferences.statefulset-claim-templates.jsonPointers) "monitoring: Argo CD ignores the StatefulSets' claim templates (filled in by the API server)")
    (is (
      labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases ? prometheus
    ) "the light flavor (default) is plain Prometheus")
    (is (
      labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases ? kube-prometheus-stack
    ) "the full flavor is kube-prometheus-stack")
    (is (lib.hasInfix "alertmanager-notifications" (secretsScript labs.monitoring)) "monitoring on: notification secrets are pushed")
    (is (lib.hasInfix "grafana-admin" (secretsScript labs.monitoring)) "monitoring on: Grafana's admin secret is pushed")
    (is (
      lib.hasInfix "monitoring_ntfy_url" (secretsScript labs.monitoring)
      && !lib.hasInfix "monitoring_ntfy_url" (secretsScript labs.default)
    ) "ntfy on: its URL is delivered (and only then)")
    (is (
      let
        am =
          labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.alertmanager.config;
        notify = lib.findFirst (r: r.name == "notify") { } am.receivers;
      in
      map (w: w.url_file) notify.webhook_configs == [
        "/etc/alertmanager/secrets/alertmanager-notifications/webhook-url"
        "/etc/alertmanager/secrets/alertmanager-notifications/ntfy-url"
      ]
    ) "the webhook and ntfy channels are both kept")
    (is (
      lib.hasInfix ''"job_name":"smartctl"'' labs.monitoring.nixidyEnv.config.applications.monitoring.helm.releases.prometheus.values.extraScrapeConfigs
      &&
        lib.any (c: c.job_name == "smartctl")
          labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases.kube-prometheus-stack.values.prometheus.prometheusSpec.additionalScrapeConfigs
    ) "both flavors scrape disk health")
    (is (
      (master labs.monitoring).services.prometheus.exporters.smartctl.enable
      && !(master labs.monitoring).services.prometheus.exporters.smartctl.openFirewall
      && !(master labs.default).services.prometheus.exporters.smartctl.enable
    ) "monitoring on: nodes run the SMART exporter, not open to the LAN")
    (is (hasApp labs.example-app.nixidyEnv "uptime-kuma") "apps/: extra app modules are deployed")
    (is (
      !hasApp labs.default.nixidyEnv "volsync" && !hasApp labs.backups-s3.nixidyEnv "volsync"
    ) "per-app backups are opt-in")
    (is
      (
        hasApp labs.app-backups.nixidyEnv "snapshot-controller"
        &&
          labs.app-backups.nixidyEnv.config.applications.snapshot-controller.syncWave
          < labs.app-backups.nixidyEnv.config.applications.volsync.syncWave
      )
      "per-app backups: the volume snapshot API (VolSync needs it; k3s doesn't ship it), before VolSync"
    )
    (is (
      let
        sources = lib.filter (
          o: o.kind == "ReplicationSource"
        ) labs.app-backups.nixidyEnv.config.applications.app-backups.objects;
        names = map (o: "${o.metadata.namespace}/${o.metadata.name}") sources;
      in
      hasApp labs.app-backups.nixidyEnv "volsync"
      && lib.all (n: lib.elem n names) [
        "nextcloud/nextcloud-nextcloud"
        "nextcloud/nextcloud-db-dumps"
        "pihole-system/pihole"
        "wireguard-system/wireguard-data"
        "uptime-kuma/uptime-kuma-app-data"
        "custom/my-data"
      ]
      && lib.all (
        o: o.spec.restic.copyMethod == "Clone" && o.spec.restic.repository == "volsync-${o.metadata.name}"
      ) sources
    ) "per-app backups: the platform's volumes, webApp's and listed ones; clones on Longhorn")
    (is (lib.all (o: o.spec.restic.copyMethod == "Direct") (
      lib.filter (
        o: o.kind == "ReplicationSource"
      ) labs.app-backups-local.nixidyEnv.config.applications.app-backups.objects
    )) "per-app backups on local storage: the volume itself")
    (is
      (
        let
          objs = labs.app-backups.nixidyEnv.config.applications.app-backups.objects;
          class = lib.findFirst (o: o.kind == "StorageClass") null objs;
          localObjs = labs.app-backups-local.nixidyEnv.config.applications.app-backups.objects;
        in
        class.metadata.name == "longhorn-nobackup"
        && class.provisioner == "driver.longhorn.io"
        &&
          builtins.fromJSON class.parameters.recurringJobSelector == [
            {
              name = "nobackup";
              isGroup = true;
            }
          ]
        && lib.all (o: o.spec.restic.cacheStorageClassName == "longhorn-nobackup") (
          lib.filter (o: o.kind == "ReplicationSource") objs
        )
        && !(lib.any (o: o.kind == "StorageClass") localObjs)
        && lib.all (o: o.spec.restic.cacheStorageClassName == "local-path") (
          lib.filter (o: o.kind == "ReplicationSource") localObjs
        )
      )
      "per-app backups: VolSync's restic caches are kept out of Longhorn's nightly backups (a class whose volumes join no backup group)"
    )
    (is (hasApp labs.app-backups.nixidyEnv "nextcloud-db-dump") "per-app backups: Nextcloud's database is dumped (its dumps are backed up, not its live files)")
    (is (
      let
        s = secretsScript labs.app-backups;
      in
      lib.hasInfix "volsync-nextcloud-nextcloud" s
      && lib.hasInfix "backup_restic_password" s
      && lib.hasInfix "s3:https://r2.example.com/homelab-backup/longhorn/volsync/nextcloud-nextcloud-nextcloud" s
    ) "per-app backups: each volume's repository, password and S3 keys")
    (is (
      (object labs.app-backups "nixlab-secrets" "Namespace" "nextcloud")
      .metadata.annotations."volsync.backube/privileged-movers" == "true"
    ) "per-app backups: VolSync may read the apps' files")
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
    (is (!(master labs.default).services.samba.enable) "no NAS by default")
    (is (
      let
        c = master labs.nas;
      in
      c.boot.supportedFilesystems.zfs
      && builtins.match "[0-9a-f]{8}" c.networking.hostId != null
      && c.boot.zfs.extraPools == [ "tank" ]
      && lib.hasInfix "raidz1 /dev/sdb /dev/sdc /dev/sdd" c.systemd.services.nixlab-nas-pool.script
    ) "NAS: a ZFS raidz1 pool on its node, imported at boot, with a stable hostId")
    (is (lib.hasInfix "isn't empty" (master labs.nas).systemd.services.nixlab-nas-pool.script) "NAS: disks with data on them are refused")
    (is (
      let
        m = (master labs.nas).services.samba.settings.media;
      in
      m."valid users" == "alice bob"
      && m."write list" == "alice"
      && m."read only" == "yes"
      && m."vfs objects" == "shadow_copy2"
    ) "NAS: per-share users (read/write and read-only), snapshots as previous versions")
    (is (
      let
        c = master labs.nas;
      in
      lib.hasInfix "/tank/media 192.168.1.0/24(rw" c.services.nfs.server.exports
      && !lib.hasInfix "/tank/private" c.services.nfs.server.exports
    ) "NAS: only the shares marked nfs are exported, to the LAN")
    (is (
      let
        c = master labs.nas;
      in
      c.services.samba.settings.global."hosts allow" == "192.168.1.0/24 127.0.0.1"
      && lib.hasInfix "-s 192.168.1.0/24 -m multiport --dports 139,445,2049,5357" c.networking.firewall.extraCommands
      && !c.services.samba.openFirewall
    ) "NAS: shares answer the LAN only")
    (is (
      (master labs.nas).sops.secrets ? nas_password_alice
      && (master labs.nas).services.sanoid.datasets.tank.daily == 30
    ) "NAS: passwords from SOPS, daily snapshots kept 30 days")
    (is (!labs.nas.nixosConfigurations.tworker.config.services.samba.enable) "NAS: only on its node")
    (is (
      (master labs.default).disko.devices.disk.main.content.partitions.root.content.type == "lvm_pv"
    ) "disks aren't encrypted by default")
    (is (
      let
        root = (master labs.encrypted).disko.devices.disk.main.content.partitions.root.content;
      in
      root.type == "luks" && root.passwordFile == "/tmp/disk.key" && root.content.type == "lvm_pv"
    ) "encrypted: LUKS under the LVM volume, formatted with the install-time passphrase")
    (is (lib.elem "tpm2-device=auto" (master labs.encrypted).boot.initrd.luks.devices.crypted.crypttabExtraOpts) "encrypted: the TPM unlocks it at boot")
    (is (
      let
        inherit ((master labs.encrypted).boot.initrd.network) ssh;
      in
      ssh.enable
      && ssh.port == 2222
      && ssh.authorizedKeys == [ baseVars.clusterSshKey ]
      && ssh.hostKeys == [ "/persist/etc/secrets/initrd/ssh_host_ed25519_key" ]
      &&
        (master labs.encrypted).boot.initrd.systemd.users.root.shell
        == "/bin/systemd-tty-ask-password-agent"
    ) "encrypted: remote unlock over SSH (port 2222, your cluster key) asks for the passphrase")
    (is
      (
        ((master labs.encrypted).boot.initrd.systemd.network.networks."10-lan".dhcpV4Config.ClientIdentifier
          or null
        ) == "mac"
      )
      "encrypted: the boot stage asks DHCP by MAC, so it gets the node's usual address (for remote unlock)"
    )
    (is (
      labs.encrypted.nixosConfigurations.tworker.config.disko.devices.disk.main.content.partitions.root.content.type
      == "lvm_pv"
    ) "encrypted: only the nodes that ask for it")
    (is (
      let
        c = master labs.encrypted-no-tpm;
      in
      c.boot.initrd.luks.devices.crypted.crypttabExtraOpts == [ ] && !c.boot.initrd.network.ssh.enable
    ) "encryption without TPM or remote unlock: asks at the console")
    (is (!(master labs.default).power.ups.enable) "no UPS by default")
    (is (
      let
        u = (master labs.power).power.ups;
      in
      u.mode == "netserver"
      && u.upsmon.monitor.ups.type == "primary"
      && u.users.nixlab.upsmon == "primary"
    ) "UPS: its node is the primary")
    (is (
      let
        u = labs.power.nixosConfigurations.tworker.config.power.ups;
      in
      u.mode == "netclient"
      &&
        u.upsmon.monitor.ups == u.upsmon.monitor.ups
        // {
          system = "ups@192.168.1.10";
          type = "secondary";
        }
    ) "UPS: the other nodes watch it as secondaries, at its address")
    (is (
      lib.hasInfix "-s 192.168.1.0/24 --dport 3493" (master labs.power).networking.firewall.extraCommands
      && !lib.hasInfix "3493" labs.power.nixosConfigurations.tworker.config.networking.firewall.extraCommands
    ) "UPS: only its node opens NUT's port, to the LAN")
    (is (
      labs.power.nixosConfigurations.tworker.config.networking.interfaces.enp1s0.wakeOnLan.enable
      && lib.hasInfix "wakeonlan aa:bb:cc:dd:ee:ff" (master labs.power)
      .systemd.services.nixlab-wake-nodes.script
    ) "Wake-on-LAN: the card wakes, and the master wakes the node when it boots")
    (is (
      lib.any (r: lib.hasInfix "kubelet.conf.d/50-nixlab-graceful-shutdown.conf" r)
        (master labs.default).systemd.tmpfiles.rules
      && !lib.hasInfix "shutdown-grace" (master labs.default).services.k3s.extraFlags
      && (master labs.default).services.logind.settings.Login.InhibitDelayMaxSec == 90
    ) "every shutdown stops pods gracefully")
    (is (!(master labs.default).services.tailscale.enable) "Tailscale is off by default")
    (is (
      let
        ts = (master labs.tailscale).services.tailscale;
      in
      ts.enable
      && ts.useRoutingFeatures == "server"
      && ts.authKeyFile == (master labs.tailscale).sops.secrets.tailscale_auth_key.path
      && lib.elem "--advertise-routes=192.168.1.0/24" ts.extraUpFlags
      && lib.elem "--login-server=https://headscale.example.org" ts.extraUpFlags
    ) "Tailscale on: the master routes the LAN, with the SOPS auth key and your login server")
    (is (
      !labs.tailscale.nixosConfigurations.tworker.config.services.tailscale.enable
    ) "Tailscale on: workers aren't routers by default")
    (is
      (
        let
          c = labs.renamed-node.nixosConfigurations.tmaster.config;
        in
        c.services.tailscale.enable
        && c.power.ups.mode == "netserver"
        && c.systemd.services ? nixlab-nas-pool
      )
      "a node named by its key (tmaster), not its hostname (mybox): Tailscale, the NAS and the UPS still land on it"
    )
    (is (lib.elem "/var/lib/tailscale" (
      map (d: d.directory or d) (master labs.tailscale).environment.persistence."/persist".directories
    )) "Tailscale on: the node's identity survives reboots")
    (is (hasApp labs.scaffolded-app.nixidyEnv "scaffolded") "a new-app scaffold renders as an app")
    (is ((master labs.default).systemd.services ? argocd-bootstrap) "the master bootstraps Argo CD")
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
    (is (
      !(labs.default.nixosConfigurations.tworker.config.systemd.services ? argocd-bootstrap)
    ) "workers don't")
  ];

  # Your changes to nixlab's own apps and nodes (vars.nix overrides).
  overrides =
    let
      lab = mkTestLab {
        overrides.overrides = {
          traefik.values.deployment.replicas = 2;
          nextcloud.values.nextcloud = {
            username = "boss";
            mail.enabled = true;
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
        (values lab "nextcloud" "nextcloud").nextcloud.username == "boss"
        && (values lab "nextcloud" "nextcloud").nextcloud.mail.enabled
        && (values lab "nextcloud" "nextcloud").nextcloud.host == "nextcloud.yourdomain.example.com"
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
