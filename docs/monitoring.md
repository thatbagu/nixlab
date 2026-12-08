# Monitoring & Alerts

With `monitoring.enable = true`, nixlab runs Prometheus (metrics), Alertmanager (notifications), node-exporter (every node's CPU, memory, disks, network) and kube-state-metrics (Kubernetes objects), tuned for k3s. Prometheus keeps `monitoring.retention` (15 days) of data on a volume (Longhorn's, when it's on) of `monitoring.storage` (20Gi). Without Kubernetes, Prometheus and Alertmanager run natively on the master instead: see [Without Kubernetes](./without-kubernetes.md#monitoring).

There are two flavors (`monitoring.flavor`):

| | `"light"` (default) | `"full"` |
|---|---|---|
| Chart | [prometheus](https://github.com/prometheus-community/helm-charts/tree/main/charts/prometheus): a plain Prometheus server | [kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack): the Prometheus operator |
| **Grafana** (dashboards) | **no** | yes, at `https://grafana.<domain>` |
| Alerts and notification channels | nixlab's alerts and the essential standard ones | nixlab's alerts and the chart's full standard set |
| RAM across the cluster | about 0.75 GB (Prometheus may use up to 1.5 GB) | about 1.5 GB |

```nix
# vars.nix
monitoring = {
  enable = true;
  flavor = "full"; # Grafana and the operator
};
```

> **Set up a dead man's switch** (`monitoring.alerts.deadMansSwitch`, [below](#notifications)). Every other alert needs the cluster, Prometheus, Alertmanager and your internet connection to be up: when one of them is down, nothing tells you. The dead man's switch is the only alert that reaches you then. It's off by default because it needs an account with an outside service (healthchecks.io's free tier is enough).

## What you get alerted about

On top of the chart's standard alerts (node down, disk or memory filling up, pods crash-looping, jobs failing, Prometheus itself unhealthy, ...), nixlab adds:

| Alert | Fires when |
|---|---|
| `NodeDiskFlushSlow` | a disk's average cache flush takes over 500 ms for 15 minutes. Slow flushes stall everything that fsyncs (k3s included) long before a disk "fails" |
| `DiskSmartFailing` / `DiskCriticalWarning` | a disk's own SMART self-assessment fails / an NVMe disk raises a critical warning (spare space, temperature, read-only) |
| `DiskSectorsGrowing` | a disk gained bad sectors or media errors in the last day |
| `DiskWornOut` | an SSD has used 90% of its rated write endurance |
| `DiskHot` | a disk is over 60°C for 30 minutes |
| `DiskHealthUnknown` | a node's disk-health exporter can't be reached for 30 minutes |
| `ZfsPoolUnhealthy` | the [NAS](./nas.md) pool lost or is losing a disk |
| `BackupNotRecent` | the Longhorn backup job or the off-site copy hasn't succeeded for 26 hours |
| `BackupNeverSucceeded` | one of those jobs has existed for a day without ever succeeding |
| `LonghornBackupFailed` | a Longhorn backup ended in Error |
| `AppBackupOutOfSync` | a [per-app backup](./backups.md#per-app-backups) failed or didn't finish before the next one was due, for an hour |
| `LonghornVolumeDegraded` / `LonghornVolumeFaulted` | a volume lost replicas / has no healthy replica left |
| `LonghornDiskAlmostFull` | a node's Longhorn disk is over 85% full |
| `LonghornUpdateHeld` / `LonghornUpdateFailed` | a new Longhorn render has waited a day for a safe moment (the label `reason`: `minor-skip`, more than one minor version up, bump the chart one minor at a time; `major`; `downgrade`; `volumes-degraded`, `rebuilding` or `engine-upgrade`, it applies once they're done) / applying one failed, and isn't retried for the same render ([Longhorn upgrades](./services.md#longhorn-upgrades)) |
| `CertificateExpiringSoon` / `CertificateNotReady` | a certificate expires within 14 days (cert-manager renews at 30, so renewal is failing) / isn't issued |
| `ArgoAppDegraded` / `ArgoAppOutOfSync` | a deployed app is unhealthy for 15 minutes / a push hasn't been applied for 30 minutes (Longhorn, which waits for a safe moment, is left out: `LonghornUpdateHeld`) |
| `ArgoAppSyncUnknown` | Argo CD can't compare an app with git for 30 minutes (a comparison error: a manifest that doesn't render, a repo it can't read) |
| `ArgoAppProgressingTooLong` | an app has been Progressing for an hour (a rollout that never becomes ready, a volume that never binds) |
| `ArgoAppSyncFailed` / `ArgoAppSyncRunningTooLong` | Argo CD gave up syncing an app (an hour of retries, or a sync stopped after 2 hours: the next commit syncs again) / a sync has been running for 30 minutes ([Troubleshooting](./troubleshooting.md#apps)) |
| `FluxNotReady` | with Flux: an app's Kustomization (or the GitRepository) hasn't been Ready for 15 minutes (the suspended Longhorn is left out) |
| `NixlabUpgradeFailed` / `NixlabUpgradeNotRunning` | a node's upgrade failed (`journalctl -u nixos-upgrade` on it; with continuous deploys, a commit that doesn't build counts too: `journalctl -u comin`) / its nightly upgrade hasn't run for 3 days |
| `NixlabUpgradeHeld` / `NixlabUpgradeSkipped` | a node didn't upgrade because a node before it failed (the rollout stops there) / a node skipped its nightly upgrade 3 times in a row: the nodes before it weren't done in time, or its pods couldn't leave before a reboot ([Updates](./updates.md#one-node-at-a-time-for-real)) |
| `NixlabImageSwitchFailing` | a node's switch for a missing catalog image failed 3 times in a row (it names the node and the image; it goes on trying, every hour at most: [Troubleshooting](./troubleshooting.md#a-node)) |
| `NixlabCatalogImageMissing` | a catalog app's NixOS image isn't on its node yet (the pod in `ErrImageNeverPull` for 15 minutes): the nodes build it when they switch, and the node switches by itself within minutes ([autoUpgrade.imageSwitch](./updates.md#a-missing-catalog-image-switches-the-node)), so this means that switch failed (`journalctl -u nixlab-image-upgrade -u nixos-upgrade` on the node) or is off: run `nix run .#upgrade` |
| `NixlabNativeAppDown` | a [native app](./without-kubernetes.md) stopped, for 5 minutes |
| `OrphanedVolume` / `OrphanedVolumeFinalBackupFailed` | a removed app's volume has been left for a day (it names the namespace, volume and size) / its final backup before the master deletes it (`cleanup.volumes.delete`) failed ([After removing an app](./troubleshooting.md#after-removing-an-app)) |
| `RemovedAppBackups` / `RemovedAppLonghornBackups` | info: a removed app's per-app repository / Longhorn's backups of a deleted volume, newest backup `cleanup.backups.afterDays` old, kept (`cleanup.backups.delete` is off, Object Lock forbids deleting, or deleting failed) |
| `NixlabHandoverWaiting` / `NixlabHandoverStuck` / `NixlabHandoverConflict` | an app switched between Kubernetes and native has waited 30 minutes for its data and doesn't start (with the reason) / a handover step keeps failing / it has data of its own where a handover waits ([Troubleshooting](./troubleshooting.md#apps)) |

The light flavor's essential standard alerts (the full flavor has the chart's equivalents) include:

| Alert | Fires when |
|---|---|
| `TargetDown` | something Prometheus scrapes doesn't answer for 10 minutes |
| `ScrapeJobMissing` | one of nixlab's scrape jobs (Longhorn, cert-manager, Argo CD or Flux, VolSync, the disks, Alertmanager) finds nothing to scrape for 15 minutes, e.g. after a chart renamed a port: that job's alerts couldn't fire |
| `AlertmanagerFailedToSendAlerts` | over 1% of a channel's notifications fail for 15 minutes (a revoked token, a dead webhook) |
| `PrometheusRuleFailures` / `PrometheusConfigReloadFailed` / `AlertmanagerConfigReloadFailed` | rules fail to evaluate / a new configuration doesn't load |
| `NodeSystemdUnitFailed` | a systemd unit on a node failed for 15 minutes (the full flavor's `NodeSystemdServiceFailed`; without Kubernetes too) |

The rules are in `modules/core/monitoring/rules.nix` (the light flavor's essentials in `rules-essential.nix` next to it), the same on Kubernetes and natively: which groups each runtime loads is the table `runtimesOf` in `modules/core/monitoring/default.nix` (the disks', the upgrades' and the native apps' on both; the rest need Kubernetes), and without Kubernetes the nodes' own (`NodeDown`, ...) are in `native.nix` there. `nix flake check` validates them and runs their unit tests (`tests/promtool/monitoring-rules-test.nix`: synthetic metrics in, expected alerts out). Add your own there, with a test.

Disk health comes from the disks themselves (SMART): with monitoring on, every node runs [smartctl_exporter](https://github.com/prometheus-community/smartctl_exporter) and Prometheus reads it at each node's address. The node firewall lets node-exporter (9100) and the SMART exporter (9633) answer only the nodes' own addresses (or `lan.subnet` when a node has no fixed address). Check a disk by hand with `sudo smartctl -a /dev/sda` on its node.

## Notifications

Turn on any number of channels under `monitoring.alerts` in `vars.nix`. Each needs one secret, from the service you're sending to: `nixlab secrets sync` asks for it (hidden, so it never shows up in your shell history), or set it on its own:

```bash
nixlab secrets set <secret name>
```

| Channel | `vars.nix` | Secret | Value |
|---|---|---|---|
| Telegram | `telegram = { enable = true; chatId = 123456789; };` | `monitoring_telegram_bot_token` | token from [@BotFather](https://t.me/BotFather). For the chat ID, message your bot, then open `https://api.telegram.org/bot<token>/getUpdates` |
| Discord | `discord.enable = true;` | `monitoring_discord_webhook_url` | channel settings → Integrations → Webhooks |
| Email | `email = { enable = true; to = ...; from = ...; smarthost = "smtp.example.com:587"; username = ...; };` | `monitoring_smtp_password` | your SMTP password (TLS required) |
| ntfy (push to your phone) | `ntfy.enable = true;` | `monitoring_ntfy_url` | `https://ntfy.sh/<your topic>?template=alertmanager`, see below |
| Webhook | `webhook.enable = true;` | `monitoring_webhook_url` | any URL accepting [Alertmanager's webhook JSON](https://prometheus.io/docs/alerting/latest/configuration/#webhook_config) |
| Dead man's switch | `deadMansSwitch.enable = true;` | `monitoring_deadmans_switch_url` | e.g. a [healthchecks.io](https://healthchecks.io) ping URL, with a 1-minute period and a few minutes' grace |

Alerts are grouped by name and namespace and repeated every 12 hours while firing. Critical alerts silence the matching warnings.

**ntfy** is the easiest way to get alerts on your phone: no account, no bot, no phone number. Make up a long random topic (it works like a password: anyone who knows it can read your alerts) and store the URL:

```bash
printf 'https://ntfy.sh/nixlab-%s?template=alertmanager' "$(openssl rand -hex 16)" \
  | nixlab secrets set monitoring_ntfy_url
nixlab secrets get monitoring_ntfy_url   # the topic to subscribe to
```

Then install the ntfy app ([Android](https://play.google.com/store/apps/details?id=io.heckel.ntfy), [iOS](https://apps.apple.com/app/ntfy/id1625396347)) and subscribe to that topic. `?template=alertmanager` makes ntfy turn the alert into a readable title and message. A self-hosted ntfy server works the same: use its URL instead (`?auth=` for a protected topic, see [ntfy's docs](https://docs.ntfy.sh/publish/)).

**The dead man's switch** catches what alerts can't: the whole cluster (or monitoring itself) being down. Alertmanager pings the URL every minute (the always-firing `Watchdog` alert); when the pings stop, the external service notifies you. **Set one up**: it's free, and the only alert that still works when your power or internet is out.

Then commit and push (the secrets come with it):

```bash
git commit -am "monitoring" && git push
```

Without any channel, alerts are only visible in Alertmanager (and Grafana, with the full flavor).

## Looking at it

- **Grafana** (full flavor only): `https://grafana.<domain>` from the LAN (and admin VPN peers). User `admin`, password: `nixlab secrets get grafana_admin_password` (generated by `nixlab secrets sync`). The bundled dashboards cover nodes, pods, workloads and Kubernetes resources.
- **Alertmanager** (silence an alert during maintenance): `https://alertmanager.<domain>`.
- **Prometheus** (queries, targets, rules): `https://prometheus.<domain>`.

Neither has a login of its own, so with single sign-on (`sso.enable`) both are behind nixlab's login, for the `admin` group's VPN users; without it, only those users reach them, over the VPN. Never public without the login. Settings: `monitoring.prometheus.ui` and `monitoring.alertmanager.ui` ([Services: the platform's web UIs](./services.md#the-platforms-web-uis)). Without Kubernetes, Prometheus and Alertmanager run on `monitoring.node` with no route: `ssh -L 9090:localhost:9090 -L 9093:localhost:9093 <node>`, then http://localhost:9090 and :9093.

## Monitoring your own apps

With the full flavor, Prometheus picks up every `ServiceMonitor`, `PodMonitor` and `PrometheusRule` in the cluster (the light flavor has no operator, so it doesn't read them). If your app exposes metrics, add a ServiceMonitor to its `extraResources` (see [Adding Apps](./adding-charts.md)):

```nix
# apps/myapp.nix, in nixlab.webApp { ... } (or chartApp)
extraResources = [
  {
    apiVersion = "monitoring.coreos.com/v1";
    kind = "ServiceMonitor";
    metadata = {
      name = "myapp";
      namespace = "myapp";
    };
    spec = {
      selector.matchLabels."app.kubernetes.io/name" = "myapp";
      endpoints = [
        {
          port = "http";
          path = "/metrics";
        }
      ];
    };
  }
];
```
