# Backups and monitoring

Backups of your volumes, alerts when something goes wrong, and what a removed app leaves behind. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


<a id="backups"></a>
## `backups`

Backups of the volumes (docs: Backups). More in the [guide](../backups.md).

<a id="backups.appendOnly"></a>
- **`backups.appendOnly`**: The cluster's S3 keys can't delete backups: create backup_s3_* without delete rights (docs: Backups), and old backups are pruned from the master, with a second key (backup_prune_s3_*) the cluster never gets. Needs an nfs:// target if Longhorn backs up (it prunes its own backups).
  <br>*boolean*, default `false`
<a id="backups.apps"></a>
- **`backups.apps`**: Per-app backups: each app's volumes on their own, with restic, to the S3 target (or the off-site one). Independent of Longhorn's (backups.enable), so they work on one machine too.
<a id="backups.apps.enable"></a>
- **`backups.apps.enable`**: Back up each app's volumes.
  <br>*boolean*, default `false`
<a id="backups.apps.retain"></a>
- **`backups.apps.retain`**: Which backups are kept.
<a id="backups.apps.retain.daily"></a>
- **`backups.apps.retain.daily`**: The newest of each of this many days.
  <br>*unsigned integer, meaning &gt;=0*, default `7`
<a id="backups.apps.retain.monthly"></a>
- **`backups.apps.retain.monthly`**: Of months.
  <br>*unsigned integer, meaning &gt;=0*, default `6`
<a id="backups.apps.retain.weekly"></a>
- **`backups.apps.retain.weekly`**: Of weeks.
  <br>*unsigned integer, meaning &gt;=0*, default `4`
<a id="backups.apps.retain.within"></a>
- **`backups.apps.retain.within`**: Every backup of this last stretch (a restore as of an earlier one the same day needs it).
  <br>*string*, default `"7d"`
<a id="backups.apps.schedule"></a>
- **`backups.apps.schedule`**: When (cron, UTC: unlike the others, not the nodes' time zone).
  <br>*string*, default `"15 2 * * *"`
<a id="backups.apps.volumes"></a>
- **`backups.apps.volumes`**: More volumes than the apps' own: &lt;namespace&gt;/&lt;claim&gt;.
  <br>*list of &lt;namespace&gt;/&lt;claim&gt;*, default `[ ]`
<a id="backups.dumpSchedule"></a>
- **`backups.dumpSchedule`**: When databases are dumped (pg_dump) for the backup (cron, in the nodes' time zone).
  <br>*string*, default `"30 1 * * *"`
<a id="backups.enable"></a>
- **`backups.enable`**: Back up every Longhorn volume.
  <br>*boolean*, default `false`
<a id="backups.etcd"></a>
- **`backups.etcd`**: The control plane's snapshots (k3s' etcd) to the S3 target (or the off-site one), under &lt;path&gt;/etcd. Masters with etcd only (not profile = "single": SQLite).
<a id="backups.etcd.enable"></a>
- **`backups.etcd.enable`**: Take them when backups (or per-app backups) go to S3.
  <br>*boolean*, default `true`
<a id="backups.etcd.retain"></a>
- **`backups.etcd.retain`**: How many snapshots of each master the bucket keeps.
  <br>*unsigned integer, meaning &gt;=0*, default `28`
<a id="backups.etcd.schedule"></a>
- **`backups.etcd.schedule`**: When (cron, in the nodes' time zone).
  <br>*string*, default `"0 */6 * * *"`
<a id="backups.immutable"></a>
- **`backups.immutable`**: Object Lock on the bucket (docs: Backups): you turn it on when you create the bucket.
<a id="backups.immutable.days"></a>
- **`backups.immutable.days`**: How long each object version is locked (0: no Object Lock). The off-site copy sets it on what it uploads; for the rest it's the bucket's default retention.
  <br>*unsigned integer, meaning &gt;=0*, default `0`
<a id="backups.maintenance"></a>
- **`backups.maintenance`**: The master's backup maintenance: checks the repositories (restic check), counts what's off-site, and with appendOnly prunes.
<a id="backups.maintenance.schedule"></a>
- **`backups.maintenance.schedule`**: When (systemd calendar, in the nodes' time zone): after the nightly backups and upgrades.
  <br>*string*, default `"*-*-* 07:00:00"`
<a id="backups.offsite"></a>
- **`backups.offsite`**: A copy of an nfs:// target's backups in S3.
<a id="backups.offsite.enable"></a>
- **`backups.offsite.enable`**: Copy the backups off-site.
  <br>*boolean*, default `false`
<a id="backups.offsite.s3Endpoint"></a>
- **`backups.offsite.s3Endpoint`**: An S3-compatible service's endpoint for it (empty: AWS).
  <br>*string*, default `""`
<a id="backups.offsite.schedule"></a>
- **`backups.offsite.schedule`**: When (cron, in the nodes' time zone).
  <br>*string*, default `"0 5 * * *"`
<a id="backups.offsite.target"></a>
- **`backups.offsite.target`**: Where to: s3://&lt;bucket&gt;@&lt;region&gt;/&lt;path&gt;.
  <br>*string*, default `""`
<a id="backups.retain"></a>
- **`backups.retain`**: How many backups of each volume Longhorn keeps.
  <br>*unsigned integer, meaning &gt;=0*, default `14`
<a id="backups.s3Endpoint"></a>
- **`backups.s3Endpoint`**: An S3-compatible service's endpoint for the target (empty: AWS).
  <br>*string*, default `""`
<a id="backups.schedule"></a>
- **`backups.schedule`**: When Longhorn backs up (cron, in the nodes' time zone).
  <br>*string*, default `"0 2 * * *"`
<a id="backups.target"></a>
- **`backups.target`**: Where Longhorn backs up to: s3://&lt;bucket&gt;@&lt;region&gt;/&lt;path&gt; or nfs://&lt;host&gt;:/&lt;path&gt;.
  <br>*string*, default `""`


<a id="monitoring"></a>
## `monitoring`

Prometheus, Alertmanager and (full flavor) Grafana (docs: Monitoring). More in the [guide](../monitoring.md).

<a id="monitoring.alertmanager.ui"></a>
- **`monitoring.alertmanager.ui`**: Alertmanager's web UI (alerts and silences: it can silence them) at https://alertmanager.&lt;domain&gt; (on Kubernetes; docs: Services, "The platform's web UIs").
<a id="monitoring.alertmanager.ui.enable"></a>
- **`monitoring.alertmanager.ui.enable`**: Route it.
  <br>*boolean*, default `true`
<a id="monitoring.alertmanager.ui.exposure"></a>
- **`monitoring.alertmanager.ui.exposure`**: Who can reach it: "lan" (your LAN and the VPN), "vpn" (only VPN users), "public" (anyone) or "none" (no route). Default: "lan" behind the login with single sign-on (sso.enable, with Traefik), otherwise "vpn" for the admin group ("none" without the VPN). Never "public" without the login: it has no login of its own.
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
<a id="monitoring.alertmanager.ui.login"></a>
- **`monitoring.alertmanager.ui.login`**: Behind nixlab's login (with exposure "lan" or "public"): single sign-on through Dex, letting in the admin group's VPN users (they log in over the VPN once; the session then works on your LAN too). Needs sso.enable and Traefik. Default: on when those are.
  <br>*null or boolean*, default `null`
<a id="monitoring.alertmanager.ui.vpnGroups"></a>
- **`monitoring.alertmanager.ui.vpnGroups`**: With exposure = "vpn": only these VPN groups' users get in. Default: [ "admin" ].
  <br>*null or (list of string)*, default `null`
<a id="monitoring.alerts"></a>
- **`monitoring.alerts`**: Where alerts go (docs: Monitoring).
<a id="monitoring.alerts.deadMansSwitch"></a>
- **`monitoring.alerts.deadMansSwitch`**: A dead man's switch: an always-firing alert to a service that warns when it stops.
<a id="monitoring.alerts.deadMansSwitch.enable"></a>
- **`monitoring.alerts.deadMansSwitch.enable`**: Send it.
  <br>*boolean*, default `false`
<a id="monitoring.alerts.discord"></a>
- **`monitoring.alerts.discord`**: A Discord channel (its webhook in the secrets).
<a id="monitoring.alerts.discord.enable"></a>
- **`monitoring.alerts.discord.enable`**: Send alerts there.
  <br>*boolean*, default `false`
<a id="monitoring.alerts.email"></a>
- **`monitoring.alerts.email`**: Email.
<a id="monitoring.alerts.email.enable"></a>
- **`monitoring.alerts.email.enable`**: Send alerts there.
  <br>*boolean*, default `false`
<a id="monitoring.alerts.email.from"></a>
- **`monitoring.alerts.email.from`**: From this address.
  <br>*string*, default `""`
<a id="monitoring.alerts.email.smarthost"></a>
- **`monitoring.alerts.email.smarthost`**: Through this SMTP server, host:port.
  <br>*string*, default `""`
<a id="monitoring.alerts.email.to"></a>
- **`monitoring.alerts.email.to`**: To this address.
  <br>*string*, default `""`
<a id="monitoring.alerts.email.username"></a>
- **`monitoring.alerts.email.username`**: Its login.
  <br>*string*, default `""`
<a id="monitoring.alerts.ntfy"></a>
- **`monitoring.alerts.ntfy`**: An ntfy topic (its URL in the secrets).
<a id="monitoring.alerts.ntfy.enable"></a>
- **`monitoring.alerts.ntfy.enable`**: Send alerts there.
  <br>*boolean*, default `false`
<a id="monitoring.alerts.telegram"></a>
- **`monitoring.alerts.telegram`**: A Telegram chat.
<a id="monitoring.alerts.telegram.chatId"></a>
- **`monitoring.alerts.telegram.chatId`**: The chat's ID, a number (a group's is negative). Needed with enable.
  <br>*signed integer*, default `0`
<a id="monitoring.alerts.telegram.enable"></a>
- **`monitoring.alerts.telegram.enable`**: Send alerts there.
  <br>*boolean*, default `false`
<a id="monitoring.alerts.webhook"></a>
- **`monitoring.alerts.webhook`**: A webhook (its URL in the secrets).
<a id="monitoring.alerts.webhook.enable"></a>
- **`monitoring.alerts.webhook.enable`**: Send alerts there.
  <br>*boolean*, default `false`
<a id="monitoring.enable"></a>
- **`monitoring.enable`**: Run monitoring.
  <br>*boolean*, default `false`
<a id="monitoring.flavor"></a>
- **`monitoring.flavor`**: "light" (Prometheus and Alertmanager, ~0.5 GB RAM) or "full" (adds the operator and Grafana, ~1.5 GB).
  <br>*one of "light", "full"*, default `"light"`
<a id="monitoring.node"></a>
- **`monitoring.node`**: Without Kubernetes: the node that runs Prometheus and Alertmanager, by its key in nodes or its hostname (default: the first master). It scrapes every node's exporters, which accept its address only. Ignored with Kubernetes (k3s schedules it), with a warning.
  <br>*null or string*, default `the first master (by hostname)`
<a id="monitoring.prometheus.ui"></a>
- **`monitoring.prometheus.ui`**: Prometheus' web UI (queries, targets, rules) at https://prometheus.&lt;domain&gt; (on Kubernetes; docs: Services, "The platform's web UIs").
<a id="monitoring.prometheus.ui.enable"></a>
- **`monitoring.prometheus.ui.enable`**: Route it.
  <br>*boolean*, default `true`
<a id="monitoring.prometheus.ui.exposure"></a>
- **`monitoring.prometheus.ui.exposure`**: Who can reach it: "lan" (your LAN and the VPN), "vpn" (only VPN users), "public" (anyone) or "none" (no route). Default: "lan" behind the login with single sign-on (sso.enable, with Traefik), otherwise "vpn" for the admin group ("none" without the VPN). Never "public" without the login: it has no login of its own.
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
<a id="monitoring.prometheus.ui.login"></a>
- **`monitoring.prometheus.ui.login`**: Behind nixlab's login (with exposure "lan" or "public"): single sign-on through Dex, letting in the admin group's VPN users (they log in over the VPN once; the session then works on your LAN too). Needs sso.enable and Traefik. Default: on when those are.
  <br>*null or boolean*, default `null`
<a id="monitoring.prometheus.ui.vpnGroups"></a>
- **`monitoring.prometheus.ui.vpnGroups`**: With exposure = "vpn": only these VPN groups' users get in. Default: [ "admin" ].
  <br>*null or (list of string)*, default `null`
<a id="monitoring.retention"></a>
- **`monitoring.retention`**: How long Prometheus keeps metrics.
  <br>*string*, default `"15d"`
<a id="monitoring.storage"></a>
- **`monitoring.storage`**: Prometheus' volume size.
  <br>*string*, default `"20Gi"`


<a id="cleanup"></a>
## `cleanup`

What a removed app leaves behind: its volumes and backups. Unused namespaces nixlab made, and Pi-hole records of names no route has, go by themselves. More in the [guide](../troubleshooting.md#after-removing-an-app).

<a id="cleanup.backups"></a>
- **`cleanup.backups`**: A removed app's backups: its per-app restic repositories (backups.apps), Longhorn's backups of its deleted volumes (backups.enable). The RemovedAppBackups alert lists them.
<a id="cleanup.backups.afterDays"></a>
- **`cleanup.backups.afterDays`**: How old a removed app's newest backup is before its backups may be deleted.
  <br>*positive integer, meaning &gt;0*, default `30`
<a id="cleanup.backups.delete"></a>
- **`cleanup.backups.delete`**: Delete them once their newest backup is afterDays old (never with backups.immutable: Object Lock forbids it). Off: you delete them.
  <br>*boolean*, default `false`
<a id="cleanup.volumes"></a>
- **`cleanup.volumes`**: A removed app's volumes (Kubernetes): the OrphanedVolume alert names each one a day after its app went.
<a id="cleanup.volumes.afterDays"></a>
- **`cleanup.volumes.afterDays`**: How long a removed app's volume stays before it may be deleted.
  <br>*positive integer, meaning &gt;0*, default `14`
<a id="cleanup.volumes.delete"></a>
- **`cleanup.volumes.delete`**: Delete them afterDays after their app went, each once a final per-app backup of it succeeded (backups.apps; without per-app backups, never). Off: you delete them (or keep one: kubectl annotate pvc &lt;name&gt; nixlab.dev/keep=true).
  <br>*boolean*, default `false`


