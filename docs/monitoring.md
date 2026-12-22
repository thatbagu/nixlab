# Monitoring & Alerts

With `monitoring.enable = true`, nixlab runs Prometheus (metrics), Alertmanager (notifications), node-exporter (every [node's](./glossary.md#node) CPU, memory, disks, network) and kube-state-metrics (Kubernetes objects), tuned for k3s; with Cilium as the pod network, it also scrapes Cilium's agents (the connections isolation refuses: `NetworkPolicyDrops`). Prometheus keeps `monitoring.retention` (15 days) of data on a volume (Longhorn's, when it's on) of `monitoring.storage` (20Gi). Without Kubernetes, Prometheus and Alertmanager run [natively](./glossary.md#native) on the master instead: see [Without Kubernetes](./without-kubernetes.md#monitoring).

There are two flavors (`monitoring.flavor`):

| | `"light"` (default) | `"full"` |
|---|---|---|
| Chart | [prometheus](https://github.com/prometheus-community/helm-charts/tree/main/charts/prometheus): a plain Prometheus server | [kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack): the Prometheus operator |
| **Grafana** (dashboards) | **no** | yes, at `https://grafana.<domain>` |
| Alerts and notification channels | nixlab's alerts and the essential standard ones | nixlab's alerts and the [chart's](./glossary.md#chart) full standard set |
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

On top of the chart's standard alerts (the full flavor) or a set of essential ones (the light flavor: node down, disk or memory filling up, pods crash-looping, jobs failing, Prometheus itself unhealthy, ...), nixlab adds its own: failing or worn-out disks, backups that stopped working, Longhorn volumes and updates, certificates, [GitOps](./glossary.md#gitops) syncs, the nodes' nightly upgrades, native [apps](./glossary.md#app), apps switching [runtime](./glossary.md#runtime), and what removed apps left behind.

**[Alerts Reference](./alerts.md)** lists every one of them: its severity, when it fires, what it means and what to do, and which setting gives it data. It's generated from the rules themselves, so it's always the set your nixlab version has.

The rules are in `modules/core/monitoring/rules.nix` (removed apps' in `rules-leftovers.nix`, the light flavor's essentials in `rules-essential.nix` next to it), the same on Kubernetes and natively: which groups each runtime loads is the table `runtimesOf` in `modules/core/monitoring/default.nix`, and without Kubernetes the nodes' own (`NodeDown`, ...) are in `native.nix` there. `nix flake check` validates them and runs their unit tests (`tests/promtool/`: synthetic metrics in, expected alerts out). Add your own there, with a test and the annotations the reference is made of (`summary`, `description` with what to do, `when` in words), then `nix run .#fix`.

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

Neither has a login of its own, so with [single sign-on](./glossary.md#sso) (`sso.enable`) both are behind nixlab's login, for the `admin` group's VPN users; without it, only those users reach them, over the VPN. Never public without the login. Settings: `monitoring.prometheus.ui` and `monitoring.alertmanager.ui` ([Services: the platform's web UIs](./services.md#the-platforms-web-uis)). Without Kubernetes, Prometheus and Alertmanager run on `monitoring.node` with no route: `ssh -L 9090:localhost:9090 -L 9093:localhost:9093 <node>`, then http://localhost:9090 and :9093.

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
